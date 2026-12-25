import ProsperoKit
import SwiftUI

/// One file of the project: read, and if it is text, changed.
struct PreviewScreen: View {
  var computer: Computer
  var sid: String
  var path: String
  var line: Int?
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var content: Computer.Content?
  @State private var problem: String?
  /// The text as it is on the computer, and as it is here.
  @State private var saved = ""
  @State private var draft = ""
  @State private var editing = false
  @State private var rendered = true
  @State private var saving = false
  @State private var leaving = false
  @State private var failure: Failure?
  @State private var shared: Shared?

  private enum Kind { case picture(UIImage), text, binary }
  private var kind: Kind? {
    guard let content else { return nil }
    if let image = UIImage(data: content.data), Self.pictures.contains(ext) { return .picture(image) }
    return content.binary || String(data: content.data, encoding: .utf8) == nil ? .binary : .text
  }
  private static let pictures: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "ico"]
  private var ext: String { (path as NSString).pathExtension.lowercased() }
  private var isMarkdown: Bool { ["md", "markdown", "mdx"].contains(ext) }
  private var dirty: Bool { draft != saved }
  /// More than the first megabyte cannot be written back whole.
  private var readOnly: Bool { content?.truncated == true || (content?.size ?? 0) > 1 << 20 }

  var body: some View {
    Group {
      if let problem { Empty(title: "打不开这个文件", symbol: "exclamationmark.triangle", text: problem) }
      else if let kind {
        switch kind {
        case .picture(let image): ScrollView([.horizontal, .vertical]) { Image(uiImage: image).resizable().scaledToFit().containerRelativeFrame(.horizontal) }
        case .binary: Empty(title: "二进制文件", symbol: "doc.zipper", text: Words.bytes(content?.size ?? 0))
        case .text:
          if isMarkdown, rendered, !editing {
            ScrollView { MarkdownView(text: draft, size: model.settings.chatSize) { model.push(.preview(host: computer.id, sid: sid, path: $0, line: nil)) }.padding(16).frame(maxWidth: .infinity, alignment: .leading) }
          } else {
            SourceText(text: $draft, language: ext, editable: editing, line: editing ? nil : line)
          }
        }
      } else { ProgressView() }
    }
    .safeAreaInset(edge: .top) { if content?.truncated == true { Text("只显示前 1 MB，不能编辑").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 6).frame(maxWidth: .infinity).background(.bar) } }
    .navigationTitle(ProjectPath.name(path)).navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(dirty)
    .toolbar {
      if dirty { ToolbarItem(placement: .topBarLeading) { Button("返回", systemImage: "chevron.left") { leaving = true } } }
      ToolbarItem(placement: .topBarTrailing) {
        if dirty { Button("保存") { save() }.disabled(saving).fontWeight(.semibold) } else { menu }
      }
    }
    .confirmationDialog("改动还没有保存", isPresented: $leaving, titleVisibility: .visible) {
      Button("保存") { save { dismiss() } }
      Button("放弃改动", role: .destructive) { draft = saved; dismiss() }
    }
    .sheet(item: $shared) { ShareSheet(url: $0.url) }
    .failure($failure)
    .task { await load() }
  }

  private var menu: some View {
    Menu("更多", systemImage: "ellipsis") {
      if case .text? = kind {
        if isMarkdown, !editing { Button(rendered ? "看源码" : "看预览", systemImage: rendered ? "chevron.left.forwardslash.chevron.right" : "doc.richtext") { rendered.toggle() } }
        if !readOnly { Button(editing ? "结束编辑" : "编辑", systemImage: "pencil") { editing.toggle() } }
        Button("复制全文", systemImage: "doc.on.doc") { UIPasteboard.general.string = draft; Haptics.success(); model.say("已复制") }
      }
      Button("复制路径", systemImage: "link") { UIPasteboard.general.string = path; Haptics.success(); model.say("已复制") }
      Button("分享", systemImage: "square.and.arrow.up") { share() }
      if let content { Section(Words.bytes(content.size)) {} }
    }
  }

  private func load() async {
    do {
      let read = try await computer.read(sid, path)
      content = read
      saved = String(data: read.data, encoding: .utf8) ?? ""
      draft = saved
      // A line was asked for: that is in the source, not in the rendering.
      if line != nil { rendered = false }
    } catch { problem = Words.error(error) }
  }
  private func save(then: (@MainActor () -> Void)? = nil) {
    saving = true
    let text = draft
    Task {
      defer { saving = false }
      do { try await computer.write(sid, path, Data(text.utf8)); saved = text; Haptics.success(); model.say("已保存"); then?() } catch { failure = Failure(text: Words.error(error)) }
    }
  }
  private func share() {
    Task {
      do { shared = try Shared(name: ProjectPath.name(path), data: content?.truncated == false ? content!.data : try await computer.download(sid, path)) } catch { failure = Failure(text: Words.error(error)) }
    }
  }
}

/// Source in one text view: it stays quick with a megabyte, selects, and edits.
private struct SourceText: UIViewRepresentable {
  @Binding var text: String
  var language: String
  var editable: Bool
  var line: Int?

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.delegate = context.coordinator
    view.alwaysBounceVertical = true
    view.autocorrectionType = .no; view.autocapitalizationType = .none; view.smartQuotesType = .no; view.smartDashesType = .no; view.spellCheckingType = .no
    view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 24, right: 10)
    view.backgroundColor = .systemBackground
    view.keyboardDismissMode = .interactive
    return view
  }
  func updateUIView(_ view: UITextView, context: Context) {
    context.coordinator.parent = self
    let coordinator = context.coordinator
    if view.isEditable != editable || coordinator.shown != text {
      view.isEditable = editable
      if coordinator.shown != text || coordinator.colored == editable {
        // While typing the text stays plain: coloring it again on every key would move the caret.
        let range = view.selectedRange
        let size = UIFontMetrics.default.scaledValue(for: 13)
        if editable {
          view.attributedText = NSAttributedString(string: text, attributes: [.font: UIFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: UIColor.label])
        } else {
          let out = NSMutableAttributedString(CodeBlock.colored(text, language: language, size: size))
          // `colored` drops one newline at the end; the text itself is not changed here.
          if let line, let found = Self.range(of: line, in: out.string) { out.addAttribute(.backgroundColor, value: UIColor.systemYellow.withAlphaComponent(0.25), range: found) }
          view.attributedText = out
        }
        view.typingAttributes = [.font: UIFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: UIColor.label]
        if range.upperBound <= view.attributedText.length { view.selectedRange = range }
        coordinator.shown = text; coordinator.colored = !editable
      }
    }
    if let line, coordinator.scrolled != line, !text.isEmpty, let found = Self.range(of: line, in: view.text) {
      coordinator.scrolled = line
      DispatchQueue.main.async { view.layoutIfNeeded(); view.scrollRangeToVisible(found) }
    }
  }
  private static func range(of line: Int, in text: String) -> NSRange? {
    guard line >= 1 else { return nil }
    let whole = text as NSString
    var start = 0
    for _ in 1..<line {
      let next = whole.range(of: "\n", range: NSRange(location: start, length: whole.length - start))
      if next.location == NSNotFound { return nil }
      start = next.upperBound
    }
    return whole.lineRange(for: NSRange(location: start, length: 0))
  }

  @MainActor final class Coordinator: NSObject, UITextViewDelegate {
    var parent: SourceText
    var shown: String?
    var colored = false
    var scrolled: Int?
    init(_ parent: SourceText) { self.parent = parent }
    func textViewDidChange(_ view: UITextView) { shown = view.text; parent.text = view.text }
  }
}
