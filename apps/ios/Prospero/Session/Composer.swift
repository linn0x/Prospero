import PhotosUI
import ProsperoKit
import SwiftUI

/// Where a message is written: text, pictures, quick replies, and what waits to be sent.
struct Composer: View {
  var computer: Computer
  var sid: String
  var session: WireSession?
  /// For a subagent: text only.
  var plain: Bool
  var send: (String, [Computer.Picture], String?) -> Void
  var settings: () -> Void = {}
  @Environment(AppModel.self) private var model
  @State private var text = ""
  @State private var pictures: [Computer.Picture] = []
  @State private var picked: [PhotosPickerItem] = []
  @State private var picking = false
  @State private var camera = false
  @State private var browsing = false
  @State private var expanded = false
  /// The files that the path being typed after an @ may mean.
  @State private var found: [String] = []
  @FocusState private var focused: Bool

  private var busy: Bool { session?.isBusy == true }
  private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(spacing: 8) {
      if !plain, let queue = session?.messageQueue, !queue.isEmpty { queued(queue) }
      if !plain, text.isEmpty, pictures.isEmpty { replies }
      if !pictures.isEmpty { strip }
      if !plain, !found.isEmpty { files }
      HStack(alignment: .bottom, spacing: 8) {
        if !plain {
          Menu {
            Button("照片图库", systemImage: "photo.on.rectangle") { picking = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) { Button("拍照", systemImage: "camera") { camera = true } }
            Button("引用文件", systemImage: "at") { browsing = true }
            Button("展开编辑", systemImage: "arrow.up.left.and.arrow.down.right") { expanded = true }
            Divider()
            Button("模型与模式", systemImage: "slider.horizontal.3", action: settings)
          } label: { Image(systemName: "plus").font(.system(size: 17, weight: .medium)).frame(width: 36, height: 36) }
          .glassEffect(.regular.interactive(), in: .circle).accessibilityLabel("添加")
        }
        TextField(busy ? "补充说明，或排队下一条" : "给 agent 发消息", text: $text, axis: .vertical)
          .lineLimit(1...8).focused($focused).font(.system(size: 16))
          .padding(.horizontal, 14).padding(.vertical, 8)
          .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
          .accessibilityLabel("消息")
        if trimmed.isEmpty, pictures.isEmpty {
          if busy { round("stop.fill", "停止", .red) { Haptics.medium(); computer.interrupt(sid) } }
          else if !plain { VoiceButton { spoken in text = Speech.append(spoken, to: text) } }
        } else {
          round("arrow.up", busy ? "排队发送" : "发送", .accent) { deliver(busy ? "queue" : nil) }
            .contextMenu { if busy { Button("立即引导当前这一轮", systemImage: "arrow.turn.down.right") { deliver("steer") } } }
        }
      }
    }
    .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
    .frame(maxWidth: 880).frame(maxWidth: .infinity)
    .photosPicker(isPresented: $picking, selection: $picked, maxSelectionCount: 6, matching: .images)
    .onChange(of: picked) { _, items in
      guard !items.isEmpty else { return }
      picked = []
      Task {
        for item in items where pictures.count < 6 {
          if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data), let small = Self.jpeg(image) { pictures.append(.init(mimeType: "image/jpeg", data: small)) }
          else { model.say("有图片无法使用") }
        }
      }
    }
    .fullScreenCover(isPresented: $camera) { Camera { image in if let image, pictures.count < 6, let small = Self.jpeg(image) { pictures.append(.init(mimeType: "image/jpeg", data: small)) } }.ignoresSafeArea() }
    .sheet(isPresented: $browsing) { FilePicker(computer: computer, sid: sid) { path in text += (text.isEmpty || text.hasSuffix(" ") ? "" : " ") + "@" + path + " "; focused = true } }
    .sheet(isPresented: $expanded) {
      NavigationStack {
        TextEditor(text: $text).font(.system(size: 16)).padding(.horizontal, 12)
          .navigationTitle("编辑消息").navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("收起") { expanded = false } }
            ToolbarItem(placement: .confirmationAction) { Button(busy ? "排队发送" : "发送") { expanded = false; deliver(busy ? "queue" : nil) }.disabled(trimmed.isEmpty && pictures.isEmpty) }
          }
      }
    }
    .task(id: plain ? nil : Self.partial(text)?.query) {
      guard !plain, let query = Self.partial(text)?.query, computer.isOnline else { found = []; return }
      try? await Task.sleep(for: .milliseconds(120))
      guard !Task.isCancelled else { return }
      let files = (try? await computer.complete(sid, file: query)) ?? []
      if !Task.isCancelled { found = files }
    }
    .onAppear { text = model.draft(sid) }
    .onChange(of: text) { _, now in model.setDraft(sid, now) }
    .onChange(of: sid) { _, now in text = model.draft(now); pictures = [] }
  }

  private func round(_ symbol: String, _ label: String, _ color: Color, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: symbol).font(.system(size: 16, weight: .bold)).foregroundStyle(.white).frame(width: 36, height: 36).background(color, in: Circle()) }
      .buttonStyle(.plain).accessibilityLabel(label)
  }

  private func deliver(_ delivery: String?) {
    guard !trimmed.isEmpty || !pictures.isEmpty else { return }
    Haptics.light()
    send(String(trimmed.prefix(100_000)), pictures, delivery)
    text = ""; pictures = []
  }

  /// One tap sends them. Other ones while the agent works.
  private var replies: some View {
    let list = busy ? model.settings.busyReplies : model.settings.idleReplies
    return ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        ForEach(list, id: \.self) { reply in
          Button(reply) { Haptics.light(); send(reply, [], busy ? "steer" : nil) }
            .font(.footnote).buttonStyle(.plain).padding(.horizontal, 11).padding(.vertical, 6).glassEffect(.regular.interactive(), in: .capsule)
        }
      }.padding(.horizontal, 2)
    }.scrollClipDisabled()
  }

  /// The path that is being typed after an @ at the end of the text, and where the @ is.
  static func partial(_ text: String) -> (start: String.Index, query: String)? {
    if let quoted = text.firstMatch(of: /(?:^|[\s(\[{,])@"([^"\n]*)\z/) { return (text.index(quoted.1.startIndex, offsetBy: -2), String(quoted.1)) }
    if let bare = text.firstMatch(of: /(?:^|[\s(\[{,])@([^\s\])},;]*)\z/) { return (text.index(before: bare.1.startIndex), String(bare.1)) }
    return nil
  }

  /// One tap puts the file in place of what was typed; a folder goes on being completed.
  private var files: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        ForEach(found, id: \.self) { path in
          Button {
            guard let start = Self.partial(text)?.start else { return }
            let folder = path.hasSuffix("/"), spaced = path.contains(" ")
            text = String(text[..<start]) + "@" + (spaced ? "\"" : "") + path + (folder ? "" : spaced ? "\" " : " ")
            Haptics.select()
          } label: { Label(path, systemImage: path.hasSuffix("/") ? "folder" : "doc").lineLimit(1) }
            .font(.footnote).buttonStyle(.plain).padding(.horizontal, 11).padding(.vertical, 6).glassEffect(.regular.interactive(), in: .capsule)
        }
      }.padding(.horizontal, 2)
    }.scrollClipDisabled()
  }

  private var strip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(Array(pictures.enumerated()), id: \.offset) { index, picture in
          if let image = UIImage(data: picture.data) {
            Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
              .overlay(alignment: .topTrailing) {
                Button { pictures.remove(at: index) } label: { Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6)) }.offset(x: 5, y: -5).accessibilityLabel("移除图片")
              }
          }
        }
      }.padding(.top, 5)
    }
  }

  /// What waits for the turn to end: up to four are shown.
  private func queued(_ queue: [WireQueued]) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("待发送 \(queue.count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      ForEach(queue.prefix(4)) { item in
        HStack(spacing: 8) {
          Text(item.text.isEmpty ? "\(item.attachmentCount) 张图片" : item.text).font(.footnote).lineLimit(1)
          Spacer()
          if item.kind != "guide" { Button("改为引导") { computer.steer(sid, queued: item.id) }.font(.caption) }
          Button { computer.unqueue(sid, item.id) } label: { Image(systemName: "xmark") }.font(.caption).foregroundStyle(.secondary).accessibilityLabel("移除")
        }
      }
    }
    .padding(10).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  /// JPEG with the long edge at most 1568 points and under 6 MB.
  static func jpeg(_ image: UIImage) -> Data? {
    let longest = max(image.size.width, image.size.height) * image.scale, scale = min(1, 1568 / max(1, longest))
    let size = CGSize(width: (image.size.width * image.scale * scale).rounded(), height: (image.size.height * image.scale * scale).rounded())
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1; format.opaque = true
    let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in UIColor.white.setFill(); UIRectFill(CGRect(origin: .zero, size: size)); image.draw(in: CGRect(origin: .zero, size: size)) }
    for quality in [0.85, 0.7, 0.5, 0.3] { if let data = drawn.jpegData(compressionQuality: quality), data.count <= 6 << 20 { return data } }
    return nil
  }
}

private struct Camera: UIViewControllerRepresentable {
  var taken: (UIImage?) -> Void
  func makeCoordinator() -> Coordinator { Coordinator(taken: taken) }
  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.delegate = context.coordinator
    return picker
  }
  func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    var taken: (UIImage?) -> Void
    init(taken: @escaping (UIImage?) -> Void) { self.taken = taken }
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) { taken(info[.originalImage] as? UIImage); picker.dismiss(animated: true) }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { taken(nil); picker.dismiss(animated: true) }
  }
}

/// Chooses a file of the session's folder, to name it in a message.
struct FilePicker: View {
  var computer: Computer
  var sid: String
  var chosen: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var path = ""
  @State private var entries: [FsEntry]?
  @State private var problem: String?
  var body: some View {
    NavigationStack {
      List {
        if !path.isEmpty { Button { path = ProjectPath.parent(path) } label: { Label("上一级", systemImage: "arrow.turn.left.up") } }
        if let problem { Text(problem).foregroundStyle(.red) }
        ForEach(entries ?? []) { entry in
          Button { if entry.isFolder { path = ProjectPath.join(path, entry.name) } else { chosen(ProjectPath.join(path, entry.name)); dismiss() } } label: {
            Label(entry.name, systemImage: entry.isFolder ? "folder" : "doc").foregroundStyle(.primary)
          }
        }
        if entries == nil, problem == nil { HStack { Spacer(); ProgressView(); Spacer() } }
      }
      .navigationTitle(path.isEmpty ? "引用文件" : ProjectPath.name(path)).navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }
    .task(id: path) { entries = nil; problem = nil; do { entries = try await computer.files(sid, path) } catch { problem = Words.error(error) } }
  }
}
