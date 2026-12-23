import AppKit
import ProsperoKit

/// One open file or diff with its buttons above and its state below.
final class FileView: NSView {
  let document: FileDocument
  private let tools: ProjectTools
  private let path = NSTextField(labelWithString: ""), left = NSTextField(labelWithString: ""), right = NSTextField(labelWithString: "")
  private let topLine = Surface(Theme.border), bottomLine = Surface(Theme.border)
  private let banner = Surface(Theme.accentSoft), warning = NSTextField(wrappingLabelWithString: "")
  private let message = NSTextField(wrappingLabelWithString: "")
  private var code: CodeView?, diff: DiffView?, picture: NSImageView?, prose: (scroll: NSScrollView, page: MarkdownPage)?
  private var watcher: Watcher?, shownTurn = 0
  private lazy var list = IconButton("panel-right", L("Toggle file tree", "切换文件树"), size: 14) { [tools] in tools.showsList.toggle() }
  private lazy var edit = IconButton("pencil", L("Editor", "编辑器"), size: 14) { [document] in document.preview = false }
  private lazy var read = IconButton("eye", L("Preview", "预览"), size: 14) { [document] in document.preview = true }
  private lazy var beside = IconButton("columns-2", L("Side-by-side diff", "并排对比"), size: 14) { [document] in document.beside.toggle() }
  private lazy var wrap = IconButton("wrap-text", L("Word wrap", "自动换行"), size: 14) { [document] in document.wraps.toggle() }
  private lazy var reload = IconButton("refresh-cw", L("Reload file", "重新读取文件"), size: 14) { [document] in document.reload() }
  private lazy var copy = IconButton("copy", L("Copy contents", "复制内容"), size: 14) { [weak self] in self?.copyAll() }
  private lazy var save = PillButton(L("Save", "保存"), .primary, icon: "save", radius: 7) { [document] in Task { await document.save() } }
  private lazy var take = PillButton(L("Reload", "重新加载"), .plain, radius: 7) { [document] in document.reload() }
  private lazy var keep = PillButton(L("Keep mine", "保留修改"), .plain, radius: 7) { [document] in document.keepMine() }
  /// The list is beside this view and can be hidden.
  var wide = false { didSet { if wide != oldValue { update() } } }

  init(_ document: FileDocument, _ tools: ProjectTools) {
    self.document = document; self.tools = tools
    super.init(frame: .zero)
    for label in [path, left, right] { label.font = .systemFont(ofSize: label === path ? 12 : 11); label.textColor = Theme.muted; label.lineBreakMode = label === path ? .byTruncatingHead : .byTruncatingTail }
    right.alignment = .right
    warning.font = .systemFont(ofSize: 12)
    message.font = .systemFont(ofSize: 13)
    message.textColor = Theme.muted
    message.alignment = .center
    save.font = .systemFont(ofSize: 12, weight: .medium)
    [take, keep].forEach { $0.font = .systemFont(ofSize: 12, weight: .medium) }
    [warning, take, keep].forEach(banner.addSubview)
    ([message, path, topLine, bottomLine, left, right, banner] + buttons).forEach(addSubview)
    watcher = Watcher { [weak self] in self?.update() }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  private var buttons: [NSView] { [list, edit, read, beside, wrap, reload, copy, save] }

  func close() { watcher?.stop(); code?.close(); diff?.close(); removeFromSuperview() }
  var focusTarget: NSView? { code?.isHidden == false ? code?.text : diff?.focusTarget }
  /// Where find works.
  var finder: NSTextView? { code?.isHidden == false ? code?.text : diff.flatMap { view in view.texts.first { $0 === window?.firstResponder } ?? view.texts.last } }

  /// Two columns in a narrow panel would show half of each line.
  private var spacious = false
  private var sideBySide: Bool { spacious && document.beside && !document.isRaw }
  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    if spacious != (size.width >= 720) { spacious.toggle(); update() }
  }

  private func copyAll() {
    switch document.body {
    case .text: Clipboard.set(document.text)
    case .diff(let patch): Clipboard.set(patch.raw ?? patch.hunks.map { hunk in ([hunk.title] + hunk.lines.map { ($0.kind == .added ? "+" : $0.kind == .removed ? "-" : " ") + $0.text }).joined(separator: "\n") }.joined(separator: "\n"))
    default: return
    }
    document.notice = L("Copied", "已复制")
  }

  private func update() {
    let staged = document.staged
    path.stringValue = document.path.split(separator: "/").joined(separator: "  /  ") + (staged.map { " · " + ($0 ? L("Staged", "已暂存") : L("Working tree", "工作区")) } ?? "")
    path.toolTip = document.path
    var text = false, note: String?, patch: Patch?, image: NSImage?, loading = false
    switch document.body {
    case .loading: note = L("Opening file…", "正在打开文件…"); loading = true
    case .text: text = true
    case .image(let found): image = found
    case .binary: note = L("Binary file\nText preview is not available for this file.", "二进制文件\n此文件不支持文本预览。")
    case .foreign: note = L("This file is not UTF-8 text and cannot be edited here.", "这个文件不是 UTF-8 编码，不能在这里编辑。")
    case .failed(let reason): note = reason
    case .diff(let found):
      if found.binary { note = L("Binary file. Its changes cannot be shown as text.", "二进制文件，无法显示文本差异。") }
      else if let raw = found.raw { patch = Patch.plain(raw) }
      else if found.hunks.isEmpty { note = L("No changes", "没有改动") } else { patch = found }
    }
    let reading = text && document.isMarkdown && document.preview
    if text, code == nil {
      let view = CodeView(document.storage, undo: document.undo)
      view.text.indent = TextCoding.indent(of: document.text)
      view.text.lineEnd = document.coding.lineEnd
      view.text.setAccessibilityLabel(document.path)
      view.language = ProjectPath.language(document.path)
      view.onCursor = { [document] line, column in DispatchQueue.main.async { if document.cursor != (line, column) { document.cursor = (line, column) } } }
      code = view
      addSubview(view, positioned: .below, relativeTo: path)
    }
    if let code {
      code.isHidden = !text || reading
      // Also while saving: what is sent is a copy.
      code.text.isEditable = document.editable
      if code.wraps != document.wraps { code.wraps = document.wraps }
    }
    if let patch {
      let view = diff ?? DiffView()
      if diff == nil { diff = view; addSubview(view, positioned: .below, relativeTo: path) }
      view.show(patch, language: document.isRaw ? "" : ProjectPath.language(document.path), beside: sideBySide)
      if view.wraps != document.wraps { view.wraps = document.wraps }
    }
    diff?.isHidden = patch == nil
    if let image {
      let view = picture ?? NSImageView()
      if picture == nil { picture = view; view.imageScaling = .scaleProportionallyDown; addSubview(view, positioned: .below, relativeTo: path) }
      view.image = image
      view.setAccessibilityLabel(document.path)
    }
    picture?.isHidden = image == nil
    if reading {
      if prose == nil {
        let scroll = NSScrollView(), page = MarkdownPage { [weak self] in self?.openLink($0) }
        scroll.documentView = page
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        prose = (scroll, page)
        addSubview(scroll, positioned: .below, relativeTo: path)
      }
      prose?.page.text.show(document.text)
    }
    prose?.scroll.isHidden = !reading
    message.stringValue = note ?? ""
    message.isHidden = note == nil

    list.isHidden = !wide
    list.chosen = tools.showsList
    edit.isHidden = !(text && document.isMarkdown)
    read.isHidden = edit.isHidden
    edit.chosen = !reading
    read.chosen = reading
    beside.isHidden = patch == nil || document.isRaw
    beside.chosen = sideBySide
    beside.isEnabled = spacious
    beside.toolTip = spacious ? L("Side-by-side diff", "并排对比") : L("Widen the tools to see both sides", "加宽工具面板后可并排对比")
    wrap.isHidden = reading || !(text || patch != nil)
    wrap.chosen = document.wraps
    // Two columns stay level only while each line is one row.
    wrap.isEnabled = !(patch != nil && sideBySide)
    reload.isEnabled = !loading && !document.dirty && !document.saving
    reload.toolTip = document.dirty ? L("Save changes first", "请先保存修改") : L("Reload file", "重新读取文件")
    copy.isEnabled = text || patch != nil
    save.isHidden = !document.editable || staged != nil
    save.isEnabled = document.dirty && !document.saving

    let problem = document.error ?? (document.changedOnDisk ? L("File changed on disk while you have unsaved edits.", "文件已在磁盘更新，当前有未保存修改。")
      : document.truncated ? L("Large file preview: read-only, showing the first 1 MB.", "大文件只读预览：仅显示前 1 MB。")
      : { if case .diff(let patch) = document.body, patch.truncated { L("This diff is too large. Only its start is shown.", "差异过大，仅显示开头部分。") } else { nil } }())
    banner.isHidden = problem == nil
    banner.fill = document.error == nil ? Theme.accentSoft : Theme.removedFill
    warning.stringValue = problem ?? ""
    warning.textColor = document.error == nil ? Theme.text : Theme.removed
    take.isHidden = !(document.changedOnDisk && document.error == nil)
    keep.isHidden = take.isHidden

    left.stringValue = document.saving ? L("Saving…", "正在保存…") : document.notice ?? (document.dirty ? L("Unsaved changes", "尚未保存") : staged != nil ? { if case .diff(let patch) = document.body { "+\(patch.added) −\(patch.removed)" } else { "Diff" } }() : ProjectPath.language(document.path))
    let place = text && !reading ? L("Ln \(document.cursor.line), Col \(document.cursor.column)", "行 \(document.cursor.line), 列 \(document.cursor.column)") : nil
    right.stringValue = [place, staged == nil && !loading ? Self.size(document.size) : nil, text ? "UTF-8" : nil].compactMap { $0 }.joined(separator: " · ")
    if let target = document.target, text, target.turn != shownTurn {
      shownTurn = target.turn
      DispatchQueue.main.async { [weak self] in self?.layoutSubtreeIfNeeded(); self?.code?.reveal(line: target.line) }
    }
    needsLayout = true
  }
  private static func size(_ bytes: Int) -> String { bytes < 1024 ? "\(bytes) B" : bytes < 1 << 20 ? String(format: "%.1f KB", Double(bytes) / 1024) : String(format: "%.1f MB", Double(bytes) / 1_048_576) }

  private func openLink(_ link: String) {
    if let url = ChatLink.url(link) { NSWorkspace.shared.open(url); return }
    // Links in a document start at its folder.
    let base = (tools.root as NSString).appendingPathComponent(ProjectPath.parent(document.path))
    guard !link.hasPrefix("#"), let file = ChatLink.file(link.hasPrefix("/") ? link : base + "/" + link, in: tools.root) else { return }
    let root = URL(fileURLWithPath: tools.root).resolvingSymlinksInPath().path
    tools.open(String(file.path.dropFirst(root.count + 1)), line: ChatLink.line(link))
  }

  override func layout() {
    super.layout()
    var x = bounds.width - 10
    for button in buttons.reversed() where !button.isHidden {
      let width = (button as? PillButton)?.wantedWidth ?? 26
      x -= width
      button.frame = NSRect(x: x, y: 7, width: width, height: 26)
      x -= 4
    }
    path.frame = NSRect(x: 12, y: 12, width: max(0, x - 20), height: 16)
    topLine.frame = NSRect(x: 0, y: 39, width: bounds.width, height: 1)
    var top: CGFloat = 40
    if !banner.isHidden {
      let room = take.isHidden ? 0 : take.wantedWidth + keep.wantedWidth + 14, width = max(60, bounds.width - 24 - room)
      let height = max(26, ceil(warning.sizeThatFits(NSSize(width: width, height: 400)).height))
      banner.frame = NSRect(x: 0, y: 40, width: bounds.width, height: height + 14)
      warning.frame = NSRect(x: 12, y: 7 + ((height - warning.sizeThatFits(NSSize(width: width, height: 400)).height) / 2).rounded(), width: width, height: height)
      keep.frame = NSRect(x: bounds.width - 10 - keep.wantedWidth, y: 7, width: keep.wantedWidth, height: 26)
      take.frame = NSRect(x: keep.frame.minX - 6 - take.wantedWidth, y: 7, width: take.wantedWidth, height: 26)
      top += height + 14
    }
    let body = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - 28))
    code?.frame = body
    diff?.frame = body
    picture?.frame = body.insetBy(dx: 24, dy: 24)
    if let prose { prose.scroll.frame = body; prose.page.place(prose.scroll.contentSize.width) }
    let size = message.sizeThatFits(NSSize(width: max(60, bounds.width - 60), height: 400))
    message.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: body.midY - size.height / 2, width: size.width, height: size.height)
    bottomLine.frame = NSRect(x: 0, y: bounds.height - 28, width: bounds.width, height: 1)
    let wide = min(bounds.width * 0.65, right.intrinsicContentSize.width + 4)
    right.frame = NSRect(x: bounds.width - 14 - wide, y: bounds.height - 21, width: wide, height: 14)
    left.frame = NSRect(x: 14, y: bounds.height - 21, width: max(0, bounds.width - 36 - wide), height: 14)
  }
}

private extension FileDocument { var isRaw: Bool { if case .diff(let patch) = body { patch.raw != nil } else { false } } }
/// A Markdown file as it reads.
final class MarkdownPage: NSView, LinkOpener {
  let text = RichText(ChatStyle(size: 14, line: 22.75))
  private let open: (String) -> Void
  init(_ open: @escaping (String) -> Void) { self.open = open; super.init(frame: .zero); addSubview(text) }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  func openLink(_ link: String) { open(link) }
  func place(_ width: CGFloat) {
    let inner = min(900, max(40, width - 40)), height = text.fit(inner)
    text.frame = NSRect(x: ((width - inner) / 2).rounded(), y: 20, width: inner, height: height)
    let size = NSSize(width: width, height: height + 40)
    if frame.size != size { setFrameSize(size) }
  }
}
