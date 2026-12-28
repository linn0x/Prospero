import ProsperoKit
import SwiftUI

/// One file of the project: its path in a bar, then the file as a preview, as source, or to edit.
struct PreviewScreen: View {
  var computer: Computer
  var sid: String
  var path: String
  var line: Int?
  /// Set when the file list shows the file in its own place, as the old list did: the bar then
  /// carries 返回 and 保存 and there is no path row. Told whether the file turned out to be binary.
  var close: ((_ binary: Bool) -> Void)?
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var content: Computer.Content?
  @State private var kind: Kind?
  @State private var problem: String?
  /// The text as it is on the computer, and as it is here.
  @State private var saved = ""
  @State private var draft = ""
  @State private var mode = Mode.source
  @State private var saving = false
  @State private var leaving = false
  @State private var failure: Failure?
  @State private var typing = false

  private enum Kind { case picture(UIImage), text, binary }
  enum Mode: Hashable { case preview, source, edit }
  private nonisolated static let pictures: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "ico"]
  private static let code: Set<String> = ["swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "json", "py", "rb", "go", "rs", "java", "kt", "c", "h", "cc", "cpp", "hpp", "m", "mm", "cs", "php", "sh", "zsh", "bash",
    "yml", "yaml", "toml", "xml", "html", "css", "scss", "sql", "lua", "dart", "vue", "svelte", "gradle", "ini", "diff"]
  private var ext: String { (path as NSString).pathExtension.lowercased() }
  private var isMarkdown: Bool { ["md", "markdown", "mdx"].contains(ext) }
  private var dirty: Bool { draft != saved }
  /// More than the first megabyte cannot be written back whole.
  private var readOnly: Bool { content?.truncated == true || (content?.size ?? 0) > 1 << 20 }
  private var isText: Bool { if case .text? = kind { true } else { false } }

  var body: some View {
    VStack(spacing: 0) {
      if close == nil {
        HStack(spacing: 8) {
          Sym("doc.fill", 14).foregroundStyle(Theme.accent)
          Text(path).font(.custom("Menlo", size: 13.5)).foregroundStyle(Theme.textDim).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
          if let content { Text(FilesScreen.size(content.size)).font(.system(size: 11)).foregroundStyle(Theme.textFaint) }
        }
        .padding(.horizontal, 14).frame(minHeight: 42).background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
      }
      if let line, isText { reference(line) }
      if content?.truncated == true {
        Text(mode == .edit || readOnly && isText ? "文件超过 1MB,只显示前 1MB —— 只读,保存已禁用" : "文件超过 1 MB，只预览前 1 MB。").font(.system(size: 12.5)).foregroundStyle(Theme.warn)
          .padding(.horizontal, 14).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading).background(Theme.warnBg)
      }
      body(of: kind)
    }
    .background(Theme.bg)
    .navigationTitle(ProjectPath.name(path)).navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(dirty || close != nil)
    .toolbar {
      if dirty || close != nil {
        ToolbarItem(placement: .topBarLeading) { Button("返回") { if dirty { leaving = true } else { close?(false) } }.font(.system(size: 17.5)).foregroundStyle(Theme.accent) }
      }
      ToolbarItem(placement: .topBarTrailing) {
        if mode == .edit || close != nil, isText || close != nil {
          if saving { ProgressView().tint(Theme.accent) }
          else { Button("保存") { save() }.font(.system(size: 17.5, weight: .medium)).foregroundStyle(dirty ? Theme.accent : Theme.textFaint).disabled(!dirty) }
        } else if isText {
          Button("复制") { UIPasteboard.general.string = draft; Haptics.success(); model.say("已复制文件内容") }.font(.system(size: 17.5, weight: .medium)).foregroundStyle(Theme.accent).accessibilityLabel("复制文件内容")
        }
      }
    }
    .alert("放弃修改?", isPresented: $leaving) {
      Button("继续编辑", role: .cancel) {}
      Button("放弃", role: .destructive) { draft = saved; if let close { close(false) } else { dismiss() } }
    } message: { Text("未保存的改动会丢失。") }
    .failure($failure)
    .task { await load() }
  }

  @ViewBuilder private func body(of kind: Kind?) -> some View {
    if let problem {
      VStack(spacing: 12) {
        Sym("exclamationmark.triangle.fill", 25).foregroundStyle(Theme.warn)
        Text(problem).font(.system(size: 14.5)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
        Button { self.problem = nil; Task { await load() } } label: {
          Text("重试").font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.accent).padding(.horizontal, 18).padding(.vertical, 9).background(Theme.accentDim, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }.buttonStyle(PressFade(to: 0.7))
      }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if let kind {
      switch kind {
      case .picture(let image):
        Image(uiImage: image).resizable().scaledToFit().padding(14).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.surface)
      case .binary:
        VStack(spacing: 12) {
          Sym("doc.fill", 30).foregroundStyle(Theme.textFaint)
          Text("这是二进制文件，暂不支持内嵌预览。").font(.system(size: 14.5)).foregroundStyle(Theme.textDim)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      case .text: text
      }
    } else {
      VStack(spacing: 12) {
        ProgressView().tint(Theme.accent)
        Text("正在从电脑读取…").font(.system(size: 14.5)).foregroundStyle(Theme.textDim)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// The line a link pointed at, shown above the file.
  private func reference(_ line: Int) -> some View {
    let lines = saved.split(separator: "\n", omittingEmptySubsequences: false)
    return HStack(alignment: .top, spacing: 10) {
      Text("L\(line)").font(.custom("Menlo-Bold", size: 12.5)).foregroundStyle(Theme.accent)
      Text(line >= 1 && line <= lines.count ? String(lines[line - 1]).trimmingCharacters(in: .whitespaces) : "").font(.custom("Menlo", size: 12.5)).lineSpacing(3).foregroundStyle(Theme.text).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 14).padding(.vertical, 9).background(Theme.accentBg)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.accentDim).frame(height: Theme.hairline) }
  }

  // MARK: Text

  private var modes: [(Mode, String)] {
    var out: [(Mode, String)] = isMarkdown ? [(.preview, "预览"), (.source, "源码")] : [(.source, Self.code.contains(ext) ? "代码" : "原文")]
    if !readOnly { out.append((.edit, "编辑")) }
    return out
  }

  private var text: some View {
    VStack(spacing: 0) {
      HStack {
        HStack(spacing: 0) {
          ForEach(modes, id: \.0) { item in
            let on = item.0 == mode
            Button { Haptics.select(); typing = false; mode = item.0 } label: {
              Text(item.1).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(on ? Theme.accent : Theme.textDim)
                .padding(.horizontal, 10).frame(minWidth: 54, minHeight: 38)
                .background(on ? Theme.accentBg : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(on ? [.isSelected] : [])
          }
        }
        .padding(3).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        Spacer(minLength: 0)
        if (content?.size ?? 0) > 200_000, !isMarkdown { Text("文件较大，已使用原文模式以保持流畅。").font(.system(size: 12.5)).foregroundStyle(Theme.textDim).lineLimit(2) }
      }
      .padding(.horizontal, 12).padding(.vertical, 8)
      .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
      if mode == .preview, isMarkdown {
        ScrollView {
          MarkdownView(text: draft, size: model.settings.chatSize) { model.push(.preview(host: computer.id, sid: sid, path: $0, line: nil)) }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
      } else {
        SourceText(text: $draft, language: (content?.size ?? 0) > 200_000 ? "" : ext, editable: mode == .edit, line: mode == .edit ? nil : line, active: $typing)
          .overlay(alignment: .topTrailing) {
            if typing {
              Button { typing = false; UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) } label: {
                Sym("chevron.down", 17, .semibold).foregroundStyle(Theme.textDim).frame(width: 40, height: 40).background(Theme.surfaceRaised, in: Circle())
                  .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
              }.buttonStyle(PressFade(to: 0.7)).padding(12).accessibilityLabel("收起键盘")
            }
          }
      }
    }
  }

  private func load() async {
    do {
      let read = try await computer.read(sid, path)
      let ext = ext
      // Pictures are decoded off the main thread; a large one would hold the page still.
      let found: Kind = await Task.detached {
        let data = read.data
        if Self.pictures.contains(ext), let image = UIImage(data: data) { return Kind.picture(image.preparingForDisplay() ?? image) }
        return read.binary || String(data: data, encoding: .utf8) == nil ? .binary : .text
      }.value
      if let close, case .binary = found { close(true); return }
      content = read
      saved = String(data: read.data, encoding: .utf8) ?? ""
      draft = saved
      // A line was asked for: that is in the source, not in the rendering.
      mode = isMarkdown && line == nil ? .preview : isMarkdown || Self.code.contains(ext) || readOnly || line != nil ? .source : .edit
      kind = found
    } catch { problem = Words.error(error) }
  }
  private func save() {
    saving = true
    let text = draft
    Task {
      defer { saving = false }
      do { try await computer.write(sid, path, Data(text.utf8)); saved = text; Haptics.success(); model.say("已保存") } catch { failure = Failure(text: "保存失败：\(Words.error(error))") }
    }
  }
}

/// Source in one text view: it stays quick with a megabyte, selects, and edits.
private struct SourceText: UIViewRepresentable {
  @Binding var text: String
  var language: String
  var editable: Bool
  var line: Int?
  /// Whether the keyboard is on it.
  @Binding var active: Bool

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.delegate = context.coordinator
    view.alwaysBounceVertical = true
    view.autocorrectionType = .no; view.autocapitalizationType = .none; view.smartQuotesType = .no; view.smartDashesType = .no; view.spellCheckingType = .no
    view.backgroundColor = .clear
    view.keyboardDismissMode = .interactive
    return view
  }
  func updateUIView(_ view: UITextView, context: Context) {
    context.coordinator.parent = self
    let coordinator = context.coordinator
    let inset: CGFloat = editable ? 14 : 16
    view.textContainerInset = UIEdgeInsets(top: inset, left: inset - 5, bottom: 24, right: inset - 5)
    if view.isEditable != editable || coordinator.shown != text {
      view.isEditable = editable
      if coordinator.shown != text || coordinator.colored == editable {
        // While typing the text stays plain: coloring it again on every key would move the caret.
        let range = view.selectedRange
        let font = UIFont(name: "Menlo", size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
        let lines = NSMutableParagraphStyle()
        lines.minimumLineHeight = 20; lines.maximumLineHeight = 20
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor(Theme.text), .paragraphStyle: lines]
        if editable || language.isEmpty {
          view.attributedText = NSAttributedString(string: text, attributes: plain)
        } else {
          let out = NSMutableAttributedString(CodeBlock.colored(text, language: language, size: 13, dark: view.traitCollection.userInterfaceStyle == .dark))
          let whole = NSRange(location: 0, length: out.length)
          out.addAttribute(.font, value: font, range: whole)
          out.addAttribute(.paragraphStyle, value: lines, range: whole)
          // `colored` drops one newline at the end; the text itself is not changed here.
          if let line, let found = Self.range(of: line, in: out.string) { out.addAttribute(.backgroundColor, value: UIColor(Theme.accentBg), range: found) }
          view.attributedText = out
        }
        view.typingAttributes = plain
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
    func textViewDidBeginEditing(_ view: UITextView) { parent.active = true }
    func textViewDidEndEditing(_ view: UITextView) { parent.active = false }
  }
}
