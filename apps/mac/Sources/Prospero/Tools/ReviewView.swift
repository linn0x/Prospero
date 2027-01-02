import AppKit
import ProsperoKit

/// What a tab of the tools shows: a file, or the changes of all of them.
protocol DocumentView: NSView {
  var document: FileDocument { get }
  var wide: Bool { get set }
  var focusTarget: NSView? { get }
  var finder: NSTextView? { get }
  func close()
}
extension FileView: DocumentView {}

/// Every change of the project below each other: a file, its hunks, the next
/// file. A file or one hunk of it is staged, unstaged or undone where it is
/// read, and lines are quoted in the conversation.
final class ReviewView: NSView, DocumentView {
  let document: FileDocument
  private let tools: ProjectTools
  var wide = false
  private enum Mark { case file(Int), hunk(Int, Int), line(Int, Patch.Line), note }
  private var code: CodeView?, marks: [Mark] = [], heads: [Int: ReviewHead] = [:]
  private var shown: (files: [FilePatch], folded: [Bool], scope: Review.Scope, truncated: Bool)?
  private let line = Surface(Theme.border), sum = NSTextField(labelWithString: ""), note = NSTextField(wrappingLabelWithString: "")
  private lazy var scopes = Review.Scope.allCases.map { scope in PillButton(scope.title, .quiet, radius: 7) { [tools] in tools.review.scope = scope } }
  private lazy var quote = IconButton("message-square", L("Quote in the conversation", "引用到对话"), size: 14) { [weak self] in self?.quoteLines() }
  private lazy var fold = IconButton("chevrons-down-up", "", size: 14) { [weak self] in self?.foldAll() }
  private lazy var reload = IconButton("refresh-cw", L("Refresh changes", "刷新改动"), size: 14) { [tools] in tools.refreshGit(); Task { await tools.review.load() } }
  private lazy var all = IconButton("plus", "", size: 14) { [weak self] in self?.takeAll() }
  private var watcher: Watcher?
  private var controller: WindowController? { window?.windowController as? WindowController }

  init(_ document: FileDocument, _ tools: ProjectTools) {
    self.document = document; self.tools = tools
    super.init(frame: .zero)
    sum.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    sum.alignment = .right
    sum.lineBreakMode = .byTruncatingHead
    note.font = .ui(ofSize: 13)
    note.alignment = .center
    ([line, sum, note, quote, fold, reload, all] + scopes).forEach(addSubview)
    watcher = Watcher { [weak self] in self?.update() }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }

  func close() { watcher?.stop(); code?.close(); removeFromSuperview() }
  /// Which conversation is in front is known only in a window.
  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { update() } }
  var focusTarget: NSView? { code?.text }
  var finder: NSTextView? { code?.text }

  private func update() {
    let review = tools.review, status = tools.status, scope = review.scope, files = review.found?.files ?? []
    for (button, kind) in zip(scopes, Review.Scope.allCases) {
      let count = kind == .worktree ? status?.changes.count : kind == .staged ? status?.staged.count : nil
      button.title = kind.title + (count.map { $0 > 0 ? "  \($0)" : "" } ?? "")
      button.name = kind.hint
      button.toolTip = kind.hint
      button.chosen = kind == scope
    }
    let folded = files.map(review.folded)
    if shown == nil || shown!.files != files || shown!.folded != folded || shown!.scope != scope || shown!.truncated != (review.found?.truncated ?? false) {
      shown = (files, folded, scope, review.found?.truncated ?? false)
      build()
    }
    let added = files.reduce(0) { $0 + $1.patch.added }, removed = files.reduce(0) { $0 + $1.patch.removed }
    let words = NSMutableAttributedString(string: scope == .branch ? (review.found?.base).map { $0 + "   " } ?? "" : "", attributes: [.foregroundColor: Theme.muted])
    if !files.isEmpty {
      words.append(NSAttributedString(string: "+\(added)", attributes: [.foregroundColor: Theme.added]))
      words.append(NSAttributedString(string: "  −\(removed)", attributes: [.foregroundColor: Theme.removed]))
    }
    sum.attributedStringValue = words
    sum.toolTip = scope == .branch ? review.found?.base.map { L("Compared with \($0)", "与 \($0) 比较") } : nil
    let problem = review.error
    let nothing = switch scope {
    case .worktree: L("Nothing is changed", "没有未暂存的改动")
    case .staged: L("Nothing is staged", "没有已暂存的改动")
    case .branch: review.found?.base == nil ? L("There is no branch to compare with", "没有可比较的分支") : L("The branch has no changes", "这个分支没有改动")
    }
    let folder = status != nil && status?.branch == nil
    note.stringValue = folder ? L("No Git repository", "不是 Git 仓库") : problem ?? (review.found == nil ? L("Reading the changes…", "正在读取改动…") : files.isEmpty ? nothing : "")
    note.textColor = problem == nil || folder ? Theme.muted : Theme.red
    note.isHidden = note.stringValue.isEmpty
    code?.isHidden = !note.isHidden
    let free = !tools.gitBusy, allFolded = !folded.isEmpty && folded.allSatisfy { $0 }
    fold.icon = Icon.image(allFolded ? "chevrons-up-down" : "chevrons-down-up", 14)
    fold.toolTip = allFolded ? L("Unfold all files", "展开全部文件") : L("Fold all files", "折叠全部文件")
    fold.setAccessibilityLabel(fold.toolTip)
    fold.isEnabled = !files.isEmpty
    all.isHidden = scope == .branch
    all.icon = Icon.image(scope == .staged ? "minus" : "plus", 14)
    all.toolTip = scope == .staged ? L("Unstage all", "取消全部暂存") : L("Stage all", "暂存全部")
    all.setAccessibilityLabel(all.toolTip)
    all.isEnabled = free && !files.isEmpty
    quote.isEnabled = !files.isEmpty && chat != nil
    heads.values.forEach { $0.free = free }
    needsLayout = true
  }

  // MARK: Lines

  private func build() {
    guard let shown else { return }
    let top = code?.scroll.contentView.bounds.origin
    code?.close(); code?.removeFromSuperview(); code = nil
    heads.values.forEach { $0.removeFromSuperview() }
    heads = [:]; marks = []
    guard !shown.files.isEmpty else { return }
    var text = "", looks: [LineLook] = [], numbers: [[Int?]] = [], heights: [Int: CGFloat] = [:], notes: [NSRange] = [], names: [NSRange] = [], segments: [(range: NSRange, language: String)] = [], length = 0
    func add(_ line: String, _ look: LineLook, _ number: [Int?], _ mark: Mark) {
      if !looks.isEmpty { text += "\n"; length += 1 }
      if case .note = mark { notes.append(NSRange(location: length, length: line.utf16.count)) }
      if case .file = mark { names.append(NSRange(location: length, length: line.utf16.count)) }
      text += line; length += line.utf16.count
      looks.append(look); numbers.append(number); marks.append(mark)
    }
    for (index, file) in shown.files.enumerated() {
      heights[looks.count] = ReviewHead.high
      add(file.path, .plain, [nil, nil], .file(index))
      if shown.folded[index] { continue }
      if file.patch.binary { add(L("Binary file. Its changes cannot be shown as text.", "二进制文件，无法显示文本差异。"), .plain, [nil, nil], .note) }
      else if file.patch.hunks.isEmpty {
        // A new name or other rights: what git says of it, without its first line.
        for line in file.head.split(separator: "\n").dropFirst() where !line.hasPrefix("index ") { add(String(line), .plain, [nil, nil], .note) }
      }
      // What is said of a file is not in its language; its lines are.
      let start = length + 1
      for (part, hunk) in file.patch.hunks.enumerated() {
        add(hunk.title, .hunk, [nil, nil], .hunk(index, part))
        for line in hunk.lines { add(line.text, line.kind == .same ? .plain : line.kind == .added ? .added : .removed, [line.old, line.new], .line(index, line)) }
      }
      if length >= start { segments.append((NSRange(location: start, length: length - start), ProjectPath.language(file.path))) }
    }
    if shown.truncated { add(L("There are more changes than are shown here.", "改动太多，这里没有全部显示。"), .plain, [nil, nil], .note) }
    let storage = NSTextStorage(string: text, attributes: CodeView.attributes)
    for note in notes { storage.addAttribute(.foregroundColor, value: Theme.muted, range: note) }
    // A name is found and copied as text; what is seen of it is the row over it.
    for name in names { storage.addAttribute(.foregroundColor, value: NSColor.clear, range: name) }
    let view = CodeView(storage, undo: nil)
    view.looks = looks
    view.numbers = numbers
    view.heights = heights
    view.segments = segments
    view.wraps = true
    // The first name lies against the line under the buttons.
    view.text.textContainerInset = .zero
    view.text.setAccessibilityLabel(L("Changes", "改动"))
    view.text.extras = { [weak self] menu in
      guard let self, chat != nil else { return }
      menu.insertItem(ActionItem(L("Quote in the Conversation", "引用到对话"), icon: "message-square") { [weak self] in self?.quoteLines() }, at: 0)
      menu.insertItem(.separator(), at: 1)
    }
    view.onScroll = { [weak self] in self?.place() }
    code = view
    addSubview(view, positioned: .below, relativeTo: line)
    needsLayout = true
    layoutSubtreeIfNeeded()
    if let top { view.scroll.contentView.scroll(to: NSPoint(x: 0, y: min(top.y, max(0, view.text.frame.height - view.scroll.contentSize.height)))); view.scroll.reflectScrolledClipView(view.scroll.contentView) }
    place()
  }

  /// The name of a file is a row of its own over the line that holds its place
  /// in the text, and a hunk has its buttons at the end of its title. Only
  /// those in view exist. The name of the file that is being read stays at the top.
  private func place() {
    guard let code, let shown else { return }
    var wanted: Set<Int> = [], first: Int?, next: CGFloat?
    // Where the text is in this view, also when a bar to find in it lies over its top.
    let clip = code.scroll.contentView, top = code.convert(clip.bounds.origin, from: clip).y
    let shift = code.convert(NSPoint(x: 0, y: code.text.textContainerOrigin.y), from: code.text).y, width = code.bounds.width
    func head(_ index: Int) -> ReviewHead? {
      if let head = heads[index] { return head }
      let new: ReviewHead
      switch marks[index] {
      case .file(let file): new = ReviewHead(self, shown.files[file], nil, shown.scope, folded: shown.folded[file], first: index == 0)
      case .hunk(let file, let part): new = ReviewHead(self, shown.files[file], part, shown.scope, folded: false)
      default: return nil
      }
      heads[index] = new
      new.free = !tools.gitBusy
      code.addSubview(new)
      return new
    }
    func put(_ head: ReviewHead, _ frame: NSRect) { if head.frame != frame { head.frame = frame } }
    code.eachLine(in: code.visibleRange) { index, rect in
      guard marks.indices.contains(index) else { return }
      if first == nil { first = index }
      guard let head = head(index) else { return }
      wanted.insert(index)
      if case .file = marks[index] {
        if next == nil { next = rect.minY + shift }
        head.pinned = false
        put(head, NSRect(x: 0, y: rect.minY + shift, width: width, height: rect.height))
      } else { let wide = head.wantedWidth; put(head, NSRect(x: width - wide - 6, y: rect.minY + shift + 1, width: wide, height: rect.height - 2)) }
    }
    // The file whose lines are at the top has left its name above them.
    if let first, let line = marks[..<min(first, marks.count)].lastIndex(where: { if case .file = $0 { true } else { false } }), let head = head(line) {
      wanted.insert(line)
      head.pinned = true
      put(head, NSRect(x: 0, y: min(top, (next ?? .infinity) - ReviewHead.high), width: width, height: ReviewHead.high))
      if code.subviews.last !== head { code.addSubview(head, positioned: .above, relativeTo: nil) }
    }
    for (index, head) in heads where !wanted.contains(index) { head.removeFromSuperview(); heads[index] = nil }
  }
  fileprivate func scrolled(_ event: NSEvent) { code?.scroll.scrollWheel(with: event) }

  // MARK: What is done with them

  fileprivate func toggle(_ file: FilePatch) { tools.review.folds[file.path] = !tools.review.folded(file) }
  private func foldAll() {
    guard let shown else { return }
    let fold = !shown.folded.allSatisfy { $0 }
    for file in shown.files { tools.review.folds[file.path] = fold }
  }
  fileprivate func open(_ file: FilePatch) { controller?.openFile(file.path) }
  /// A whole file goes by its name, which also works for what has no lines.
  fileprivate func take(_ file: FilePatch, undo: Bool) {
    if let known = tools.status?.files.first(where: { $0.path == file.path }) { tools.stage([known], undo: undo) } else { tools.apply(file.whole, to: undo ? "unstage" : "stage") }
  }
  fileprivate func take(_ file: FilePatch, _ part: Int, undo: Bool) { tools.apply(file.only(part), to: undo ? "unstage" : "stage") }
  fileprivate func discard(_ file: FilePatch, _ part: Int?) {
    let name = ProjectPath.name(file.path)
    let title = part.map { L("Discard hunk \($0 + 1) of \(name)?", "还原 \(name) 的第 \($0 + 1) 块改动？") } ?? L("Discard the changes of \(name)?", "还原 \(name) 的改动？")
    tools.confirm(title, L("Discard", "还原"), in: window) { [tools] in if let part { tools.apply(file.only(part), to: "discard") } else { tools.discard(file.path) } }
  }
  private func takeAll() {
    guard let shown, let status = tools.status else { return }
    let staged = shown.scope == .staged
    tools.stage(staged ? status.staged : status.changes, undo: staged)
  }

  /// The conversation in front, if it is one.
  private var chat: ChatView? { controller.flatMap { window in window.model.current.flatMap { window.chat($0) } } }
  /// The chosen lines of one file, with where they are: for the agent to read.
  private func quoteLines() {
    guard let code, let shown, let chat else { return }
    let range = code.text.selectedRange()
    let first = code.line(at: range.location), last = code.line(at: max(range.location, NSMaxRange(range) - (range.length > 0 ? 1 : 0)))
    var path: Int?, lines: [Patch.Line] = []
    for index in first...last where marks.indices.contains(index) {
      guard case .line(let file, let line) = marks[index] else { continue }
      if path == nil { path = file }
      if file == path { lines.append(line) }
    }
    guard let path, !lines.isEmpty else { return NSSound.beep() }
    let numbers = lines.compactMap(\.new).isEmpty ? lines.compactMap(\.old) : lines.compactMap(\.new)
    let place = numbers.first.map { ":\($0)" + (numbers.last != $0 ? "-\(numbers.last!)" : "") } ?? ""
    let body = lines.map { ($0.kind == .added ? "+" : $0.kind == .removed ? "-" : " ") + $0.text }.joined(separator: "\n")
    chat.composer.quote("`\(shown.files[path].path)\(place)`\n```diff\n\(body)\n```\n")
  }

  override func layout() {
    super.layout()
    var x: CGFloat = 8
    for button in scopes { let width = button.wantedWidth; button.frame = NSRect(x: x, y: 7, width: width, height: 26); x += width + 2 }
    var end = bounds.width - 8
    for button in [all, reload, fold, quote] where !button.isHidden { end -= 26; button.frame = NSRect(x: end, y: 7, width: 26, height: 26); end -= 2 }
    sum.frame = NSRect(x: x + 8, y: 12, width: max(0, end - x - 16), height: 16)
    line.frame = NSRect(x: 0, y: 39, width: bounds.width, height: 1)
    code?.frame = NSRect(x: 0, y: 40, width: bounds.width, height: max(0, bounds.height - 40))
    let size = note.sizeThatFits(NSSize(width: max(60, bounds.width - 60), height: 300))
    note.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: max(56, ((bounds.height - size.height) / 2).rounded()), width: size.width, height: size.height)
    place()
  }
}

/// The name of a file over its changes, or the title of one hunk, with what can be done to it.
private final class ReviewHead: NSView {
  static let high: CGFloat = 34
  private weak var review: ReviewView?
  private let file: FilePatch, part: Int?, folded: Bool, first: Bool
  private var buttons: [IconButton] = []
  private var hovering = false { didSet { needsDisplay = true } }
  var free = true { didSet { buttons.forEach { $0.isEnabled = free || $0.tag == 1 } } }
  /// Over lines of code, not over its own place in the text.
  var pinned = false { didSet { if pinned != oldValue { needsDisplay = true } } }
  var wantedWidth: CGFloat { CGFloat(buttons.count) * 20 + 4 }

  init(_ review: ReviewView, _ file: FilePatch, _ part: Int?, _ scope: Review.Scope, folded: Bool, first: Bool = false) {
    self.review = review; self.file = file; self.part = part; self.folded = folded; self.first = first
    super.init(frame: .zero)
    let path = file.path, size: CGFloat = part == nil ? 14 : 12
    func button(_ icon: String, _ label: String, _ run: @escaping (ReviewView) -> Void) -> IconButton { IconButton(icon, label, size: size, radius: 5) { [weak review] in if let review { run(review) } } }
    if let part {
      let count = part + 1
      // What git does not know yet has nothing to go back to.
      if scope == .worktree, !file.isNew { buttons.append(button("undo-2", L("Discard hunk \(count) of \(path)", "还原 \(path) 第 \(count) 块")) { $0.discard(file, part) }) }
      if scope == .worktree { buttons.append(button("plus", L("Stage hunk \(count) of \(path)", "暂存 \(path) 第 \(count) 块")) { $0.take(file, part, undo: false) }) }
      if scope == .staged { buttons.append(button("minus", L("Unstage hunk \(count) of \(path)", "取消暂存 \(path) 第 \(count) 块")) { $0.take(file, part, undo: true) }) }
    } else {
      if !file.isDeleted {
        let open = button("external-link", L("Open file ", "打开文件 ") + path) { $0.open(file) }
        open.tag = 1
        buttons.append(open)
      }
      if scope == .worktree, !file.isNew { buttons.append(button("undo-2", L("Discard changes of ", "还原文件 ") + path) { $0.discard(file, nil) }) }
      if scope == .worktree { buttons.append(button("plus", L("Stage file ", "暂存文件 ") + path) { $0.take(file, undo: false) }) }
      if scope == .staged { buttons.append(button("minus", L("Unstage file ", "取消暂存文件 ") + path) { $0.take(file, undo: true) }) }
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel(L("Changes of ", "改动 ") + path)
      setAccessibilityValue(folded ? L("folded", "已折叠") : L("shown", "已展开"))
    }
    buttons.forEach(addSubview)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override func accessibilityChildren() -> [Any]? { buttons }
  override func accessibilityPerformPress() -> Bool { guard part == nil else { return false }; review?.toggle(file); return true }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }
  override func mouseUp(with event: NSEvent) { if part == nil, bounds.contains(convert(event.locationInWindow, from: nil)) { review?.toggle(file) } }
  override func mouseDown(with event: NSEvent) {}
  override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
  override func scrollWheel(with event: NSEvent) { review?.scrolled(event) }

  override func layout() {
    super.layout()
    guard part == nil else {
      for (index, button) in buttons.enumerated() { button.frame = NSRect(x: 2 + CGFloat(index) * 20, y: 0, width: 18, height: bounds.height) }
      return
    }
    var x = bounds.width - 8
    for button in buttons.reversed() { x -= 24; button.frame = NSRect(x: x, y: ((bounds.height - 24) / 2).rounded(), width: 24, height: 24); x -= 2 }
  }

  override func draw(_ rect: NSRect) {
    let end = (buttons.first?.frame.minX ?? bounds.width) - 8, middle = bounds.height / 2
    // The title of a hunk is text; only what may run under the buttons is covered.
    guard part == nil else { if !buttons.isEmpty { Theme.popover.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill() }; return }
    if pinned { Theme.popover.setFill(); bounds.fill() }
    (hovering ? Theme.hover : Theme.field).setFill(); bounds.fill(using: .sourceOver)
    Theme.border.setFill()
    if pinned { NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill() } else if !first { NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
    Icon.image(folded ? "chevron-right" : "chevron-down", 13).drawTemplate(in: NSRect(x: 8, y: middle - 6.5, width: 13, height: 13), Theme.muted, 1)
    let look = ProjectPath.look(file.path)
    Icon.image(look.icon, 14).drawTemplate(in: NSRect(x: 27, y: middle - 7, width: 14, height: 14), look.tint, 1)
    let tail = NSMutableAttributedString(string: file.isNew ? "A" : file.isDeleted ? "D" : file.from != nil ? "R" : "M", attributes: [.foregroundColor: Theme.muted])
    if file.patch.added > 0 { tail.append(NSAttributedString(string: "  +\(file.patch.added)", attributes: [.foregroundColor: Theme.added])) }
    if file.patch.removed > 0 { tail.append(NSAttributedString(string: "  −\(file.patch.removed)", attributes: [.foregroundColor: Theme.removed])) }
    tail.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), range: NSRange(location: 0, length: tail.length))
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingHead
    let parent = ProjectPath.parent(file.path)
    let name = NSMutableAttributedString(string: ProjectPath.name(file.path), attributes: [.font: NSFont.ui(ofSize: 13, weight: .medium), .foregroundColor: Theme.text])
    if !parent.isEmpty { name.append(NSAttributedString(string: "  " + parent, attributes: [.font: NSFont.ui(ofSize: 12), .foregroundColor: Theme.muted])) }
    name.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: name.length))
    let room = max(0, end - 48 - tail.size().width - 12), wide = min(room, ceil(name.size().width) + 2), high = ceil(name.size().height)
    name.draw(with: NSRect(x: 48, y: (middle - high / 2).rounded(), width: wide, height: high), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    tail.draw(at: NSPoint(x: 48 + wide + 10, y: (middle - tail.size().height / 2).rounded()))
  }
}
