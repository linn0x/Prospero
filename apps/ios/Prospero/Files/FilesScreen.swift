import ProsperoKit
import SwiftUI
import UniformTypeIdentifiers

/// A folder of the session's project, on the computer.
struct FilesScreen: View {
  var computer: Computer
  var sid: String
  var path: String
  @Environment(AppModel.self) private var model
  @State private var entries: [FsEntry]?
  @State private var problem: String?
  @State private var prompt: Prompt?
  @State private var failure: Failure?
  @State private var removing: FsEntry?
  @State private var importing = false
  @State private var shared: Shared?
  /// What is being sent or fetched, and how far it is.
  @State private var moving: (name: String, done: Double)?

  var body: some View {
    List {
      if let problem { Text(problem).foregroundStyle(.red) }
      ForEach(entries ?? []) { entry in row(entry) }
      if entries?.isEmpty == true { ContentUnavailableView("空文件夹", systemImage: "folder").listRowBackground(Color.clear) }
      if entries == nil, problem == nil { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
    }
    .navigationTitle(path.isEmpty ? "文件" : ProjectPath.name(path)).navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu("更多", systemImage: "ellipsis") {
          Button("新建文件夹", systemImage: "folder.badge.plus") { makeFolder() }
          Button("上传", systemImage: "square.and.arrow.up") { importing = true }
        }
      }
    }
    .safeAreaInset(edge: .bottom) {
      if let moving { ProgressView(moving.name, value: moving.done).font(.footnote).padding(.horizontal, 16).padding(.vertical, 10).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16)).padding(12) }
    }
    .refreshable { await load() }
    .task(id: path) { await load() }
    .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    .sheet(item: $shared) { ShareSheet(url: $0.url) }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in if case .success(let urls) = result { upload(urls) } }
    .confirmationDialog("删除“\(removing?.name ?? "")”？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
      Button("删除", role: .destructive) { if let removing { act { try await computer.remove(sid, ProjectPath.join(path, removing.name)) } } }
    } message: { Text(removing?.isFolder == true ? "只能删除空文件夹。" : "文件会从电脑上删除，无法撤销。") }
    .failure($failure)
  }

  private func row(_ entry: FsEntry) -> some View {
    let full = ProjectPath.join(path, entry.name)
    return Button { model.push(entry.isFolder ? .files(host: computer.id, sid: sid, path: full) : .preview(host: computer.id, sid: sid, path: full, line: nil)) } label: {
      HStack(spacing: 12) {
        Image(systemName: entry.isFolder ? "folder.fill" : "doc").foregroundStyle(entry.isFolder ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)).frame(width: 24)
        Text(entry.name).lineLimit(1).truncationMode(.middle)
        Spacer()
        if !entry.isFolder { Text(Words.bytes(entry.size)).font(.footnote).foregroundStyle(.tertiary) }
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .swipeActions(edge: .trailing) {
      Button("删除", systemImage: "trash", role: .destructive) { Haptics.warning(); removing = entry }.tint(.red)
      Button("重命名", systemImage: "pencil") { rename(entry) }
      if !entry.isFolder { Button("下载", systemImage: "square.and.arrow.down") { download(entry) }.tint(.blue) }
    }
  }

  private func load() async {
    problem = nil
    do { entries = try await computer.files(sid, path).sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) } } catch { problem = Words.error(error) }
  }
  private func act(_ work: @escaping @MainActor () async throws -> Void) {
    Task { do { try await work(); Haptics.success() } catch { failure = Failure(text: Words.error(error)) }; await load() }
  }

  private func makeFolder() {
    prompt = Prompt(title: "新建文件夹", placeholder: "名称", action: "创建") { name in
      guard ProjectPath.accepts(name: name) else { return "这个名称不能用。" }
      do { try await computer.makeFolder(sid, ProjectPath.join(path, name)); await load(); return nil } catch { return Words.error(error) }
    }
  }
  private func rename(_ entry: FsEntry) {
    prompt = Prompt(title: "重命名", placeholder: "名称", text: entry.name, action: "重命名") { name in
      guard ProjectPath.accepts(name: name) else { return "这个名称不能用。" }
      if name == entry.name { return nil }
      do { try await computer.rename(sid, ProjectPath.join(path, entry.name), to: ProjectPath.join(path, name)); await load(); return nil } catch { return Words.error(error) }
    }
  }
  private func download(_ entry: FsEntry) {
    Task {
      moving = (entry.name, 0)
      defer { moving = nil }
      do {
        let data = try await computer.download(sid, ProjectPath.join(path, entry.name)) { moving = (entry.name, $0) }
        shared = try Shared(name: entry.name, data: data)
      } catch { failure = Failure(text: Words.error(error)) }
    }
  }
  private func upload(_ urls: [URL]) {
    Task {
      defer { moving = nil }
      for url in urls {
        let name = url.lastPathComponent
        moving = (name, 0)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
          let data = try Data(contentsOf: url)
          try await computer.upload(sid, ProjectPath.join(path, name), data) { moving = (name, $0) }
        } catch { failure = Failure(text: "\(name)：\(Words.error(error))"); break }
      }
      Haptics.success()
      await load()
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
