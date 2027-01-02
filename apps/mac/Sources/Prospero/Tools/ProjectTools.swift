import AppKit
import Observation
import ProsperoKit

/// A file or a diff that is open in the tools panel.
@MainActor @Observable
final class FileDocument: Identifiable {
  enum Body { case loading, text, image(NSImage), binary, foreign, diff(Patch), failed(String) }
  let path: String
  /// nil for the file itself, else which of its two diffs.
  let staged: Bool?
  /// Not a file: the changes of the whole project on one page.
  let isReview: Bool
  nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
  private(set) var body = Body.loading
  private(set) var dirty = false
  private(set) var saving = false
  private(set) var truncated = false
  private(set) var size = 0
  /// Changed on disk while there are edits here.
  private(set) var changedOnDisk = false
  private(set) var error: String?
  var notice: String?
  var preview: Bool
  var wraps = false
  var beside = true
  var cursor = (line: 1, column: 1)
  /// A line to show, and a count so that the same line can be asked for again.
  private(set) var target: (line: Int, turn: Int)?
  @ObservationIgnored let storage = NSTextStorage()
  @ObservationIgnored let undo = UndoManager()
  @ObservationIgnored private(set) var coding = TextCoding()
  @ObservationIgnored private var saved = "" as NSString
  @ObservationIgnored private var version = ""
  @ObservationIgnored private var turn = 0
  @ObservationIgnored private var loads = 0
  @ObservationIgnored private var observer: NSObjectProtocol?
  @ObservationIgnored fileprivate var stale = false
  @ObservationIgnored private unowned let tools: ProjectTools

  init(_ path: String, staged: Bool?, in tools: ProjectTools, review: Bool = false) {
    self.path = path; self.staged = staged; self.tools = tools; isReview = review
    preview = staged == nil && ProjectPath.language(path) == "markdown"
    observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { [weak self] note in
      let edited = (note.object as? NSTextStorage)?.editedMask.contains(.editedCharacters) == true
      MainActor.assumeIsolated { if edited { self?.compare() } }
    }
  }
  fileprivate func end() { if let observer { NotificationCenter.default.removeObserver(observer) }; observer = nil; loads += 1 }

  var isText: Bool { if case .text = body { true } else { false } }
  var editable: Bool { isText && !truncated }
  var isMarkdown: Bool { staged == nil && ProjectPath.language(path) == "markdown" }
  var text: String { storage.string }

  private func compare() {
    let same = storage.length == saved.length && saved.isEqual(to: storage.string)
    if dirty == same { dirty = !same }
    if notice != nil { notice = nil }
  }
  func show(line: Int) { turn += 1; preview = false; target = (line, turn) }

  func load(force: Bool = false) async {
    loads += 1
    let ticket = loads
    stale = false
    if isReview { return await tools.review.load() }
    do {
      let access = try await tools.access()
      if let staged {
        let patch = try await access.patch(path, staged: staged)
        guard ticket == loads else { return }
        if case .diff(let old) = body, old == patch {} else { body = .diff(patch) }
      } else {
        let content = try await access.read(path)
        guard ticket == loads else { return }
        take(content, force: force)
      }
      if error != nil { error = nil }
    } catch {
      guard ticket == loads else { return }
      // What was read stays; it may hold edits.
      if case .loading = body { body = .failed(error.localizedDescription) } else { self.error = error.localizedDescription }
    }
  }

  private func take(_ content: FileContent, force: Bool) {
    let next = content.version
    if next == version, !force { return }
    if dirty, !force { changedOnDisk = true; return }
    changedOnDisk = false
    size = content.size
    version = next
    if !content.truncated, ["png", "jpg", "jpeg", "gif", "webp", "ico", "avif", "svg"].contains((path as NSString).pathExtension.lowercased()), let image = NSImage(data: content.data) { body = .image(image); return }
    if content.binary { body = .binary; return }
    var text = ""
    if let (plain, found) = TextCoding.decode(content.data) { text = plain; coding = found; truncated = content.truncated }
    // The first megabyte may end inside a character.
    else if content.truncated { text = String(decoding: content.data, as: UTF8.self); truncated = true }
    else { body = .foreign; return }
    saved = text as NSString
    undo.removeAllActions()
    storage.setAttributedString(NSAttributedString(string: text, attributes: CodeView.attributes))
    dirty = false
    if !isText { body = .text }
  }

  func reload() { Task { await load(force: true); if error == nil { notice = L("Reloaded from disk", "已从磁盘重新加载") } } }
  /// The next save replaces what is on disk now.
  func keepMine() {
    Task {
      guard let latest = try? await tools.access().read(path) else { return }
      version = latest.version
      changedOnDisk = false
      error = nil
    }
  }

  @discardableResult
  func save() async -> Bool {
    guard editable, dirty, !saving else { return !dirty }
    saving = true
    defer { saving = false }
    let text = storage.string as NSString, copy = NSString(string: text), data = coding.encode(copy as String)
    do {
      guard data.count <= 1 << 20 else { throw DaemonError(status: 413, code: "large", message: L("Files over 1 MB cannot be saved here.", "超过 1 MB 的文件不能在这里保存。"), retryable: false) }
      try await tools.access().save(path, data, over: version)
      // A reading that is under way may be older than this.
      loads += 1
      saved = copy
      version = FileContent(data: data, size: data.count, truncated: false, binary: false).version
      size = data.count
      changedOnDisk = false
      error = nil
      compare()
      notice = L("Saved", "已保存")
      tools.refreshGit()
      // Typed meanwhile: not everything is saved.
      return !dirty
    } catch let problem as DaemonError where problem.status == 409 {
      changedOnDisk = true
      error = nil
    } catch { self.error = error.localizedDescription }
    return false
  }
}

/// The files, search and git of one project. Every window and session of the
/// project shares it, so edits survive switching between them.
@MainActor @Observable
final class ProjectTools {
  let root: String
  @ObservationIgnored private unowned let app: AppModel
  init(root: String, app: AppModel) { self.root = root; self.app = app }

  func access() async throws -> ProjectAccess {
    guard let client = app.store.client else { throw DaemonError(status: 0, code: "offline", message: L("The Prospero daemon is not running.", "Prospero 后台服务没有运行。"), retryable: true) }
    return ProjectAccess(client, folder: root)
  }

  // MARK: Open files

  private(set) var documents: [FileDocument] = []
  private(set) var selected: FileDocument?
  /// In a narrow panel the open file replaces the list.
  var showsFile = false
  var showsList = true

  func open(_ path: String, staged: Bool? = nil, line: Int? = nil) {
    let document = documents.first { $0.path == path && $0.staged == staged && !$0.isReview } ?? {
      let new = FileDocument(path, staged: staged, in: self)
      documents.append(new)
      Task { await new.load() }
      return new
    }()
    if let line, line > 0 { document.show(line: line) }
    select(document)
  }
  func select(_ document: FileDocument) {
    selected = document
    showsFile = true
    if document.stale { Task { await document.load() } }
  }
  func close(_ document: FileDocument) {
    guard let index = documents.firstIndex(where: { $0 === document }) else { return }
    documents.remove(at: index)
    document.end()
    if selected === document { selected = documents.isEmpty ? nil : documents[max(0, index - 1)] }
    if documents.isEmpty { showsFile = false }
  }
  func move(_ document: FileDocument, to index: Int) {
    guard let from = documents.firstIndex(where: { $0 === document }) else { return }
    documents.remove(at: from)
    documents.insert(document, at: min(index, documents.count))
  }
  var unsaved: [FileDocument] { documents.filter(\.dirty) }
  func documents(under path: String) -> [FileDocument] { documents.filter { ProjectPath.holds(path, $0.path) } }

  /// There is no watcher; this runs when the panel or the window comes to the front.
  func refresh() {
    refreshTree()
    refreshGit()
    for document in documents where document !== selected { document.stale = true }
    if let selected { Task { await selected.load() } }
  }

  // MARK: Files

  private(set) var tree = FileTree()
  var filter = ""
  @ObservationIgnored private var reading: [String: Int] = [:]

  func refreshTree() { tree.shown.forEach(read) }
  func read(_ folder: String) {
    let ticket = (reading[folder] ?? 0) + 1
    reading[folder] = ticket
    Task {
      let result: FileTree.Folder
      do { result = .loaded(try await access().list(folder)) } catch { result = .failed(error.localizedDescription) }
      if reading[folder] == ticket, tree.folders[folder] != result { tree.folders[folder] = result }
    }
  }
  func setFolder(_ path: String, open: Bool) {
    tree.set(path, open: open)
    if open { tree.shown.filter { ProjectPath.holds(path, $0) }.forEach(read) }
  }

  func create(_ path: String, folder: Bool) async throws {
    if folder { try await access().makeFolder(path) } else { try await access().create(path) }
    tree.reveal(path)
    refreshTree()
    refreshGit()
    if !folder { open(path) }
  }
  func rename(_ path: String, to: String) async throws { try await access().rename(path, to: to); gone(path) }
  func trash(_ path: String) async throws {
    let root = root, folder = ProcessInfo.processInfo.environment["PROSPERO_TRASH"].map { URL(fileURLWithPath: $0) }
    try await Task.detached { try ProjectPath.trash(path, in: root, to: folder) }.value
    gone(path)
  }
  private func gone(_ path: String) {
    documents(under: path).forEach(close)
    tree.forget(path)
    refreshTree()
    refreshGit()
  }

  // MARK: Search

  struct Query: Equatable { var text = "", filter = "", matchCase = false, wholeWord = false }
  var query = Query() { didSet { if query != oldValue { search(after: .milliseconds(300)) } } }
  private(set) var found: SearchResult?
  private(set) var searching = false
  private(set) var searchError: String?
  @ObservationIgnored private var searchTask: Task<Void, Never>?

  func search(after delay: Duration = .zero) {
    searchTask?.cancel()
    searchError = nil
    guard !query.text.trimmingCharacters(in: .whitespaces).isEmpty else { found = nil; searching = false; return }
    searching = true
    let query = query
    searchTask = Task {
      try? await Task.sleep(for: delay)
      do {
        guard !Task.isCancelled else { return }
        let result = try await access().search(query.text, matchCase: query.matchCase, wholeWord: query.wholeWord, in: query.filter)
        if Task.isCancelled { return }
        found = result
      } catch {
        if Task.isCancelled { return }
        found = nil
        searchError = error.localizedDescription
      }
      searching = false
    }
  }

  // MARK: Git

  private(set) var status: GitStatus?
  private(set) var branches: GitBranches?
  private(set) var history: [GitCommit] = []
  private(set) var gitError: String?
  private(set) var gitBusy = false
  private(set) var gitNotice: String?
  var message = "" { didSet { if gitNotice != nil, !message.isEmpty { gitNotice = nil } } }
  @ObservationIgnored private var gitTurn = 0
  /// Read only once somebody looks at it.
  @ObservationIgnored var gitWanted = false { didSet { if gitWanted, !oldValue { refreshGit() } } }

  func refreshGit() {
    guard gitWanted else { return }
    gitTurn += 1
    let ticket = gitTurn
    Task {
      do {
        let access = try await access()
        async let status = access.status(), history = access.history()
        let (now, commits) = try await (status, history)
        // A daemon of before knows no branches; the rest is shown without them.
        let named = try? await access.branches()
        guard ticket == gitTurn else { return }
        if self.status != now { self.status = now }
        if self.history != commits { self.history = commits }
        if branches != named { branches = named }
        if gitError != nil { gitError = nil }
      } catch { if ticket == gitTurn { gitError = error.localizedDescription } }
    }
  }
  func stage(_ files: [GitFile], undo: Bool) { change { try await $0.stage(files, undo: undo) } }
  /// Part of a change, as a patch of its own: "stage", "unstage" or "discard".
  func apply(_ patch: String, to target: String) { change { try await $0.apply(patch, to: target) } }
  func discard(_ path: String) { change { try await $0.discard(path) } }
  func sync(_ op: String) {
    change {
      let said = try await $0.sync(op)
      self.gitNotice = said.split(separator: "\n").last.map(String.init) ?? (op == "push" ? L("Pushed", "已推送") : L("Up to date", "已是最新"))
    }
  }
  func switchTo(_ branch: String, create: Bool) { change { try await $0.switchTo(branch, create: create) } }
  /// Asks before something that cannot be undone.
  func confirm(_ title: String, _ action: String, in window: NSWindow?, _ done: @escaping @MainActor () -> Void) {
    app.confirm(title, L("This cannot be undone.", "此操作无法撤销。"), action, in: window, done)
  }
  func ask(_ title: String, in window: NSWindow?, _ done: @escaping (String) -> Void) { app.ask(title, value: "", limit: 200, in: window, done) }

  // MARK: Review

  @ObservationIgnored private(set) lazy var review = Review(self)
  /// Opens the page with every change, at one kind of them if it is named.
  func showReview(_ scope: Review.Scope? = nil) {
    gitWanted = true
    if let scope, review.scope != scope { review.scope = scope }
    let document = documents.first(where: \.isReview) ?? {
      let new = FileDocument("", staged: nil, in: self, review: true)
      documents.append(new)
      return new
    }()
    select(document)
    Task { await review.load() }
  }
  func commit() {
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    change { try await $0.commit(text); self.message = ""; self.gitNotice = L("Commit created", "提交成功") }
  }
  private func change(_ work: @escaping (ProjectAccess) async throws -> Void) {
    guard !gitBusy else { return }
    gitBusy = true
    gitNotice = nil
    Task {
      var problem: String?
      do { try await work(access()) } catch { problem = error.localizedDescription }
      gitBusy = false
      // Also after a failure: a slow hook may have finished since.
      refreshGit()
      changeError = problem
      for document in documents where document.staged != nil || document.isReview { if document === selected { await document.load() } else { document.stale = true } }
    }
  }
  /// Why the last change failed. Reading again does not clear it.
  var changeError: String?
}

/// Every change of the project on one page: what is not staged, what is, or
/// what the branch did since it left the main one.
@MainActor @Observable
final class Review {
  enum Scope: String, CaseIterable { case worktree, staged, branch
    var title: String { switch self { case .worktree: L("Unstaged", "未暂存"); case .staged: L("Staged", "已暂存"); case .branch: L("Branch", "分支") } }
    var hint: String { switch self { case .worktree: L("Changes that are not staged", "未暂存的改动"); case .staged: L("Changes that are staged", "已暂存的改动"); case .branch: L("Changes since the branch began", "分支开始以来的改动") } }
  }
  var scope = Scope.worktree { didSet { if scope != oldValue { found = nil; Task { await load() } } } }
  /// nil until it was read once.
  private(set) var found: GitReview?
  private(set) var error: String?
  /// What was chosen for a file; the others show their lines unless they are many.
  var folds: [String: Bool] = [:]
  @ObservationIgnored private var turn = 0
  @ObservationIgnored private unowned let tools: ProjectTools
  init(_ tools: ProjectTools) { self.tools = tools }

  func folded(_ file: FilePatch) -> Bool { folds[file.path] ?? (file.patch.hunks.reduce(0) { $0 + $1.lines.count } > 800) }
  func load() async {
    turn += 1
    let ticket = turn
    do {
      let next = try await tools.access().review(scope.rawValue)
      guard ticket == turn else { return }
      if found != next { found = next }
      if error != nil { error = nil }
    } catch {
      guard ticket == turn else { return }
      self.error = error.localizedDescription
    }
  }
}
