import ProsperoKit
import SwiftUI
import UniformTypeIdentifiers

/// The files of the session's project, on the computer: one page that walks the folders in place,
/// with the way up and the path in a bar above the rows.
struct FilesScreen: View {
  var computer: Computer
  var sid: String
  var path: String
  @Environment(AppModel.self) private var model
  @State private var folder: String?
  @State private var entries: [FsEntry]?
  @State private var listing = 0
  @State private var problem: String?
  @State private var prompt: Prompt?
  @State private var failure: Failure?
  @State private var removing: FsEntry?
  @State private var importing = false
  @State private var shared: Shared?
  /// The file being fetched or sent.
  @State private var moving: String?
  @State private var editing: String?
  @State private var binary = false

  private var dir: String { folder ?? path }

  var body: some View {
    // A file opens in the list's own place, as it did in the old list.
    if let editing {
      PreviewScreen(computer: computer, sid: sid, path: editing, line: nil) { binary in
        self.editing = nil
        if binary { self.binary = true }
      }.id(editing)
    } else { list }
  }

  private var list: some View {
    VStack(spacing: 0) {
      HStack(spacing: Theme.Space.md) {
        Button { up() } label: { Text("← 上级").font(.system(size: 15.5)).foregroundStyle(dir.isEmpty ? Theme.textFaint : Theme.accent) }
          .buttonStyle(PressFade(to: 0.5)).disabled(dir.isEmpty)
        Text("/" + dir).font(.system(size: 14.5)).foregroundStyle(Theme.textDim).lineLimit(1).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, Theme.Space.lg).padding(.vertical, 10)
      .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
      if let problem { Text(problem).font(.system(size: 14.5)).foregroundStyle(Theme.danger).padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading) }
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(entries ?? []) { entry in row(entry) }
          if entries?.isEmpty == true { Text("这个目录是空的").font(.system(size: 15.5)).foregroundStyle(Theme.textDim).padding(.top, 12).frame(maxWidth: .infinity) }
          if entries == nil, problem == nil { ProgressView().tint(Theme.accent).padding(28).frame(maxWidth: .infinity) }
        }
      }
      .refreshable { await load() }
    }
    .background(Theme.bg)
    .navigationTitle("文件").navigationBarTitleDisplayMode(.inline)
    // Inside a folder the old page put the way up where the back button is.
    .navigationBarBackButtonHidden(!dir.isEmpty)
    .toolbar {
      if !dir.isEmpty {
        ToolbarItem(placement: .topBarLeading) { Button("上一级") { up() }.font(.system(size: 17.5)).foregroundStyle(Theme.accent) }
      }
      ToolbarItemGroup(placement: .topBarTrailing) {
        Button("新建夹") { makeFolder() }.font(.system(size: 17.5)).foregroundStyle(Theme.accent).accessibilityLabel("新建文件夹")
        Button("上传") { importing = true }.font(.system(size: 17.5)).foregroundStyle(Theme.accent).disabled(moving != nil).accessibilityLabel("上传文件")
      }
    }
    .task(id: dir) { await load() }
    .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    .sheet(item: $shared) { ShareSheet(url: $0.url) }
    .sheet(item: $removing) { entry in
      DangerSheet(title: "删除「\(entry.name)」?", message: entry.isFolder ? "只能删空目录。此操作不可撤销,也没有回收站。" : "此操作不可撤销,也没有回收站。", action: "删除") {
        let full = ProjectPath.join(dir, entry.name)
        removing = nil
        act("删除失败") { try await computer.remove(sid, full) }
      }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in if case .success(let urls) = result { upload(urls) } }
    .alert("二进制文件", isPresented: $binary) { Button("OK", role: .cancel) {} } message: { Text("无法作为文本编辑,可以用「下载」保存到手机。") }
    .failure($failure)
  }

  private func row(_ entry: FsEntry) -> some View {
    let full = ProjectPath.join(dir, entry.name)
    var actions: [SwipeAction] = []
    if !entry.isFolder, moving == nil { actions.append(SwipeAction(id: "get", label: "下载", symbol: "arrow.up", color: Theme.accent) { download(entry) }) }
    actions.append(SwipeAction(id: "name", label: "重命名", symbol: "doc.on.doc", color: Theme.surfaceRaised, foreground: Theme.text) { rename(entry) })
    actions.append(SwipeAction(id: "drop", label: "删除", symbol: "trash", color: Theme.danger) { removing = entry })
    return SwipeRow(actions: actions) {
      Button {
        if entry.isFolder { entries = nil; folder = full } else { editing = full }
      } label: {
        HStack(spacing: Theme.Space.md) {
          Sym(Self.symbol(entry), 17).foregroundStyle(entry.isFolder ? Theme.accent : Theme.textDim)
          Text(entry.isFolder ? entry.name + "/" : entry.name).font(.system(size: 16.5)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
          if moving == full { ProgressView().controlSize(.small).tint(Theme.accent) }
          else if !entry.isFolder { Text(Self.size(entry.size)).font(.system(size: 13.5)).foregroundStyle(Theme.textFaint) }
        }
        .frame(minHeight: 18.4).padding(.horizontal, Theme.Space.lg).padding(.vertical, 13)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
      }
      .buttonStyle(PressRow(fill: Theme.bg))
    }
  }

  private static func symbol(_ entry: FsEntry) -> String {
    if entry.isFolder { return "desktopcomputer" }
    return entry.name.hasSuffix(".sh") || entry.name.hasSuffix(".zsh") ? "terminal" : "doc.on.doc"
  }
  static func size(_ bytes: Int64) -> String {
    bytes < 1024 ? "\(bytes) B" : bytes < 1024 * 1024 ? String(format: "%.1f KB", Double(bytes) / 1024) : String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
  }

  private func up() {
    guard !dir.isEmpty else { return }
    entries = nil
    folder = ProjectPath.parent(dir)
  }
  private func load() async {
    // A late result must never supply the names for actions in a different folder.
    listing += 1
    let ticket = listing, target = dir
    problem = nil
    do {
      let files = try await computer.files(sid, target)
      guard !Task.isCancelled, ticket == listing, dir == target else { return }
      entries = files.sorted { ($0.isFolder ? 0 : 1, $0.name) < ($1.isFolder ? 0 : 1, $1.name) }
    } catch {
      if !Task.isCancelled, ticket == listing, dir == target { problem = Words.error(error) }
    }
  }
  private func act(_ failed: String, _ work: @escaping @MainActor () async throws -> Void) {
    Task { do { try await work(); Haptics.success() } catch { failure = Failure(text: "\(failed)：\(Words.error(error))") }; await load() }
  }

  private func makeFolder() {
    prompt = Prompt(title: "新建文件夹", message: "在当前目录中创建文件夹", placeholder: "文件夹名称", action: "创建") { name in
      guard ProjectPath.accepts(name: name) else { return "这个名称不能用。" }
      do { try await computer.makeFolder(sid, ProjectPath.join(dir, name)); await load(); return nil } catch { return Words.error(error) }
    }
  }
  private func rename(_ entry: FsEntry) {
    prompt = Prompt(title: "重命名", message: "「\(entry.name)」的新名字", placeholder: "名称", text: entry.name, action: "重命名") { name in
      guard ProjectPath.accepts(name: name) else { return "这个名称不能用。" }
      if name == entry.name { return nil }
      do { try await computer.rename(sid, ProjectPath.join(dir, entry.name), to: ProjectPath.join(dir, name)); await load(); return nil } catch { return Words.error(error) }
    }
  }
  private func download(_ entry: FsEntry) {
    guard moving == nil else { return }
    let full = ProjectPath.join(dir, entry.name)
    moving = full
    Task {
      defer { moving = nil }
      do {
        let data = try await computer.download(sid, full) { _ in }
        shared = try Shared(name: entry.name, data: data)
      } catch { failure = Failure(text: "下载失败：\(Words.error(error))") }
    }
  }
  private func upload(_ urls: [URL]) {
    let destination = dir
    Task {
      defer { moving = nil }
      for url in urls {
        let name = url.lastPathComponent
        let full = ProjectPath.join(destination, name)
        moving = full
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
          let data = try await Task.detached { try Data(contentsOf: url) }.value
          try await computer.upload(sid, full, data) { _ in }
          model.say("已上传 \(name)")
          Haptics.success()
        } catch { failure = Failure(text: "上传失败：\(Words.error(error))"); break }
      }
      if dir == destination { await load() }
    }
  }
}

/// Asks before something that cannot be taken back: a note, and one red action.
struct DangerSheet: View {
  var title, message, action: String
  var run: () -> Void
  var body: some View {
    SheetScaffold(title: title) {
      SheetNote(text: message)
      ActionRow(label: action, detail: "此操作无法自动撤销", symbol: "trash", destructive: true) { Haptics.warning(); run() }
    }
  }
}

/// A file fetched from the computer, kept just long enough to hand on.
struct Shared: Identifiable {
  var url: URL
  var id: URL { url }
  init(name: String, data: Data) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shared-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    url = folder.appendingPathComponent(name)
    try data.write(to: url)
  }
}

struct ShareSheet: UIViewControllerRepresentable {
  var url: URL
  func makeUIViewController(context: Context) -> UIActivityViewController {
    let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    let folder = url.deletingLastPathComponent()
    sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: folder) }
    return sheet
  }
  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
