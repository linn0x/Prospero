import AppKit
import ProsperoKit

/// A filled button with a word on it.
final class PillButton: NSButton {
  /// `quiet` has no box until it is chosen; `float` lies over other things.
  enum Look { case primary, danger, plain, quiet, float }
  private let run: () -> Void, look: Look, icon: NSImage?
  var chosen = false { didSet { needsDisplay = true } }
  /// Shows that a menu opens.
  var opens = false
  /// The key that does the same, shown after the title.
  var key = "" { didSet { needsDisplay = true } }
  /// What it is called when its title holds more than its name, such as a count.
  var name: String?
  override func accessibilityTitle() -> String? { name ?? title }
  private var hint: NSAttributedString {
    let color = switch look { case .primary: Theme.onAccent; case .danger: Theme.red; default: Theme.muted }
    return NSAttributedString(string: key, attributes: [.font: NSFont.ui(ofSize: 12), .foregroundColor: color.withAlphaComponent(0.65)])
  }
  private var hintWidth: CGFloat { key.isEmpty ? 0 : ceil(hint.size().width) + 7 }
  private var radius: CGFloat?
  init(_ title: String, _ look: Look, icon: String? = nil, radius: CGFloat? = nil, _ run: @escaping () -> Void) {
    self.run = run; self.look = look; self.radius = radius
    self.icon = icon.map { Icon.image($0, 15) }
    super.init(frame: .zero)
    self.title = title
    isBordered = false
    font = look == .quiet ? .ui(ofSize: 13) : .ui(ofSize: 14, weight: .medium)
    setAccessibilityLabel(title)
    refusesFirstResponder = true
    target = self
    action = #selector(fire)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  /// Acts after the answer: AppKit reports a failed press, whatever is returned, if the button is disabled by then.
  override func accessibilityPerformPress() -> Bool { guard isEnabled else { return false }; DispatchQueue.main.async { self.performClick(nil) }; return true }
  @objc private func fire() { run() }
  override var title: String { didSet { needsDisplay = true } }
  private var words: NSAttributedString {
    let color = switch look { case .primary: Theme.onAccent; case .danger: Theme.red; case .quiet: chosen ? Theme.text : Theme.muted; default: Theme.text }
    return NSAttributedString(string: title, attributes: [.font: font!, .foregroundColor: color])
  }
  var wantedWidth: CGFloat { ceil(words.size().width) + (look == .quiet ? 16 : 22) + (icon == nil ? 0 : 22) + (opens ? 18 : 0) + hintWidth }
  override func draw(_ rect: NSRect) {
    let round = radius ?? bounds.height / 2, path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: round, yRadius: round)
    let faded: CGFloat = isEnabled ? isHighlighted ? 0.8 : 1 : 0.5
    NSGraphicsContext.current?.cgContext.setAlpha(faded)
    switch look {
    case .primary: Theme.accent.setFill(); path.fill()
    case .danger: Theme.red.withAlphaComponent(0.2).setFill(); path.fill()
    case .quiet:
      if chosen || isHighlighted { Theme.strong.setFill(); path.fill() }
    case .float:
      Theme.popover.setFill(); path.fill()
      Theme.borderStrong.setStroke(); path.stroke()
    case .plain:
      (chosen ? Theme.accentSoft : Theme.field).setFill(); path.fill()
      (chosen ? Theme.accent.withAlphaComponent(0.55) : Theme.border).setStroke(); path.stroke()
    }
    let words = words, size = words.size(), mark: CGFloat = icon == nil ? 0 : 22
    let x = ((bounds.width - size.width - mark - (opens ? 18 : 0) - hintWidth) / 2).rounded()
    icon?.drawTemplate(in: NSRect(x: x, y: ((bounds.height - 15) / 2).rounded(), width: 15, height: 15), look == .primary ? Theme.onAccent : Theme.text, 1)
    words.draw(at: NSPoint(x: x + mark, y: ((bounds.height - size.height) / 2).rounded()))
    if !key.isEmpty { let hint = hint; hint.draw(at: NSPoint(x: x + mark + size.width + 7, y: ((bounds.height - hint.size().height) / 2).rounded())) }
    if opens { Icon.image("chevron-down", 13).drawTemplate(in: NSRect(x: x + mark + size.width + 5, y: ((bounds.height - 13) / 2).rounded(), width: 13, height: 13), Theme.muted, 1) }
  }
}

@MainActor private func label(_ text: String, _ size: CGFloat, _ color: NSColor = Theme.text, _ weight: NSFont.Weight = .regular) -> NSTextField {
  let field = NSTextField(wrappingLabelWithString: text)
  field.font = .ui(ofSize: size, weight: weight)
  field.textColor = color
  field.isSelectable = false
  return field
}
extension NSTextField {
  fileprivate func height(for width: CGFloat) -> CGFloat { ceil(cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 0) }
}

/// An icon that takes the colour of the text around it.
private final class IconMark: NSView {
  var name: String { didSet { needsDisplay = true } }
  private let size: CGFloat, tint: NSColor, circle: Bool
  init(_ name: String, _ size: CGFloat, _ tint: NSColor = Theme.muted, circle: Bool = false) { self.name = name; self.size = size; self.tint = tint; self.circle = circle; super.init(frame: .zero) }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override func draw(_ rect: NSRect) {
    if circle {
      Theme.secondary.setFill()
      let path = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
      path.fill()
      Theme.hairline.setStroke()
      path.stroke()
    }
    Icon.image(name, size).drawTemplate(in: NSRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size), tint, 1)
  }
}

private final class UserMessage: Block {
  /// Only who else speaks, or that this came later, is said.
  private let name = label("", 12, Theme.muted)
  private let bubble = Bubble()
  private let text: RichText
  private var chips: [NSView] = []
  /// What was said, as it is copied and written again.
  private var said = ""
  private lazy var copier: IconButton = IconButton("copy", L("Copy Message", "复制消息"), size: 13) { [weak self] in
    guard let self else { return }
    Clipboard.set(said)
    copier.icon = Icon.image("check", 13)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.copier.icon = Icon.image("copy", 13) }
  }
  private lazy var again: IconButton = IconButton("pencil", L("Write It Again", "取回修改"), size: 13) { [weak self] in if let self { ChatView.of(self)?.composer.takeBack(said) } }
  /// Seen while the pointer is on the message.
  private var acts: [IconButton] { [copier, again] }
  override func mouseEntered(with event: NSEvent) { acts.forEach { $0.animator().alphaValue = 1 } }
  override func mouseExited(with event: NSEvent) { acts.forEach { $0.animator().alphaValue = 0 } }

  /// Three round corners and one small one, towards the speaker.
  private final class Bubble: Block {
    override func draw(_ rect: NSRect) {
      let box = bounds.insetBy(dx: 0.5, dy: 0.5), r = min(18, box.height / 2), path = NSBezierPath()
      path.move(to: NSPoint(x: box.minX + r, y: box.minY))
      path.appendArc(from: NSPoint(x: box.maxX, y: box.minY), to: NSPoint(x: box.maxX, y: box.maxY), radius: r)
      path.appendArc(from: NSPoint(x: box.maxX, y: box.maxY), to: NSPoint(x: box.minX, y: box.maxY), radius: 6)
      path.appendArc(from: NSPoint(x: box.minX, y: box.maxY), to: NSPoint(x: box.minX, y: box.minY), radius: r)
      path.appendArc(from: NSPoint(x: box.minX, y: box.minY), to: NSPoint(x: box.maxX, y: box.minY), radius: r)
      path.close()
      Theme.bubble.setFill(); path.fill()
      Theme.edge.setStroke(); path.stroke()
    }
  }
  override init(frame: NSRect) {
    var style = ChatStyle.answer
    style.color = Theme.onBubble
    text = RichText(style)
    super.init(frame: frame)
    [name, bubble].forEach(addSubview)
    bubble.addSubview(text)
    acts.forEach { $0.alphaValue = 0; addSubview($0) }
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  func show(_ content: String, _ attachments: [TimelineRecord.Attachment], _ voices: TurnView.Voices, more: Bool) {
    defer {
      if more { name.stringValue += (name.stringValue.isEmpty ? "" : " · ") + L("Follow-up", "补充") }
      if attachments.isEmpty, text.texts.allSatisfy({ $0.string.allSatisfy(\.isWhitespace) }) { text.show(L("*(Empty message)*", "*（空消息）*")) }
    }
    name.stringValue = ""
    // Notes that the daemon adds for the agent are not the user's words.
    let said = BotText.said(content)
    if voices.agent != nil, said.channel != nil {
      let who = said.sender.map { voices.speaker($0) ?? BotText.short($0) } ?? "?"
      name.stringValue = who + (said.isAdmin ? L(" (admin)", "（管理员）") : "")
      text.show(said.body)
      self.said = said.body
    } else { self.said = BotText.plain(content); text.show(self.said) }
    copier.isHidden = self.said.allSatisfy(\.isWhitespace)
    // Only one's own words are written again.
    again.isHidden = copier.isHidden || (voices.agent != nil && said.channel != nil)
    let names = attachments.enumerated().map { $1.name ?? L("Image \($0 + 1)", "图片 \($0 + 1)") }
    guard names != chips.compactMap({ ($0 as? IconButton)?.label }) else { return }
    chips.forEach { $0.removeFromSuperview() }
    chips = names.map { let chip = IconButton("image", $0, title: $0, font: .ui(ofSize: 13), tint: Theme.onBubble) {}; bubble.addSubview(chip); return chip }
    changed()
  }

  override func arrange(_ width: CGFloat) -> CGFloat {
    let most = min(680, width * 0.85) - 26
    var inner = text.fit(most), wide = most
    if let natural = text.naturalWidth, natural < most { wide = max(20, natural + 1); inner = text.fit(wide) }
    text.isHidden = inner == 0
    var y: CGFloat = 9 + inner + (inner > 0 && !chips.isEmpty ? 6 : 0)
    for case let chip as IconButton in chips { wide = max(inner > 0 ? wide : 20, min(most, chip.wantedWidth)) }
    text.frame = NSRect(x: 13, y: 9, width: wide, height: inner)
    for case let chip as IconButton in chips { chip.frame = NSRect(x: 8, y: y, width: min(most, chip.wantedWidth), height: 26); y += 28 }
    let height = y + 9
    let top: CGFloat = name.stringValue.isEmpty ? 0 : 22
    name.alignment = .right
    name.isHidden = top == 0
    name.frame = NSRect(x: width - 252, y: 0, width: 240, height: 16)
    bubble.frame = NSRect(x: width - wide - 26, y: top, width: wide + 26, height: height)
    bubble.needsDisplay = true
    // Beside its foot, where they take no room of their own.
    for (index, button) in acts.enumerated() { button.frame = NSRect(x: bubble.frame.minX - 30 - CGFloat(acts.count - 1 - index) * 26, y: top + height - 26, width: 24, height: 24) }
    return top + height
  }
  override var texts: [ChatTextView] { text.texts }
}

private final class AgentMessage: Block {
  private let name = label("", 12, Theme.muted), text = RichText(.answer)
  private var content = ""
  private lazy var copier: IconButton = IconButton("copy", L("Copy Message", "复制消息"), size: 13) { [weak self] in
    guard let self else { return }
    Clipboard.set(content)
    copier.icon = Icon.image("check", 13)
    copier.toolTip = L("Copied", "已复制")
    window.map { NSAccessibility.post(element: $0, notification: .announcementRequested, userInfo: [.announcement: L("Copied", "已复制"), .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.copier.icon = Icon.image("copy", 13); self?.copier.toolTip = L("Copy Message", "复制消息") }
  }
  override init(frame: NSRect) { super.init(frame: frame); [name, text, copier].forEach(addSubview) }
  required init?(coder: NSCoder) { fatalError("not used") }
  /// `all` is what the button copies, when that is more than this text.
  func show(_ content: String, _ voices: TurnView.Voices, all: String? = nil) { self.content = all ?? content; if let agent = voices.agent { name.stringValue = agent }; text.show(content) }
  override func arrange(_ width: CGFloat) -> CGFloat {
    let height = text.fit(width), top: CGFloat = name.stringValue.isEmpty ? 0 : 22
    name.isHidden = top == 0
    name.frame = NSRect(x: 0, y: 0, width: width, height: 16)
    text.frame = NSRect(x: 0, y: top, width: width, height: height)
    copier.frame = NSRect(x: -5, y: top + height + 6, width: 24, height: 24)
    return top + height + 30
  }
  override var texts: [ChatTextView] { text.texts }
}

/// Text of the agent's work, or its thoughts behind a button.
private final class TraceText: Block {
  private let text = RichText(.trace), toggle: IconButton?
  private var open: Bool
  init(thoughts: Bool, title: String = L("Reasoning", "思考过程")) {
    var flip: (() -> Void)?
    toggle = thoughts ? IconButton("chevron-right", title, title: title, size: 13, font: .ui(ofSize: 13)) { flip?() } : nil
    open = !thoughts
    super.init(frame: .zero)
    toggle?.leftAligned = true
    if let toggle { addSubview(toggle) }
    addSubview(text)
    flip = { [weak self] in
      guard let self else { return }
      open.toggle()
      toggle?.icon = Icon.image(open ? "chevron-down" : "chevron-right", 13)
      changed()
      ChatView.of(self)?.resized()
    }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  func show(_ content: String) { text.show(content) }
  override func arrange(_ width: CGFloat) -> CGFloat {
    let top: CGFloat = toggle == nil ? 0 : 26
    toggle?.frame = NSRect(x: -6, y: 0, width: toggle!.wantedWidth, height: 24)
    text.isHidden = !open
    guard open else { return 24 }
    let height = text.fit(width)
    text.frame = NSRect(x: 0, y: top, width: width, height: height)
    return top + height
  }
  override var texts: [ChatTextView] { open ? text.texts : [] }
}

/// What a tool does, said in a word.
private struct ToolKind {
  var icon: String, verb: String
  var command = false, path = false
  /// Looking around, and changing a file: such steps that follow each other are shown as one.
  var reads = false, searches = false, edits = false
  /// What the step is about: the file, or the first line of what it was given.
  static func subject(_ summary: String, _ diff: FileDiff?) -> String { diff?.path ?? summary.split(separator: "\n", omittingEmptySubsequences: true).first.map { String($0.prefix(300)) } ?? "" }
  static func of(_ name: String) -> ToolKind {
    let key = name.lowercased()
    func has(_ words: String...) -> Bool { words.contains { key.contains($0) } }
    if has("bash", "shell", "exec", "command", "terminal") { return ToolKind(icon: "square-terminal", verb: L("Ran", "运行"), command: true) }
    if has("web", "fetch", "browser") { return ToolKind(icon: "globe", verb: L("Web", "网页")) }
    if has("todo", "plan") { return ToolKind(icon: "list-checks", verb: L("Plan", "计划")) }
    if has("task", "agent") { return ToolKind(icon: "bot", verb: L("Task", "子任务")) }
    if has("grep", "glob", "search", "find") || key == "ls" || has("list_dir") { return ToolKind(icon: "search", verb: L("Searched", "搜索"), searches: true) }
    if has("read", "view", "cat") { return ToolKind(icon: "file-text", verb: L("Read", "读取"), path: true, reads: true) }
    if has("write", "create") { return ToolKind(icon: "file-plus-2", verb: L("Wrote", "写入"), path: true, edits: true) }
    if has("edit", "patch", "replace", "filechange") { return ToolKind(icon: "pencil", verb: L("Edited", "编辑"), path: true, edits: true) }
    return ToolKind(icon: key.contains("__") ? "plug" : "wrench", verb: name)
  }
}

/// One step on one line; a press opens it.
private final class ToolRow: NSButton {
  private let run: () -> Void
  private let spinner = Spinner()
  private var kind = ToolKind.of(""), detail = "", faint = false, status = TimelineRecord.ToolState.success, counts: (Int, Int)?
  /// The detail counts things and names nothing: it is set like the words around it.
  var plain = false
  /// How many steps the line stands for, when it is more than one.
  var times = 1
  var open = false { didSet { needsDisplay = true } }
  var opens = false { didSet { needsDisplay = true } }
  private var hovering = false { didSet { needsDisplay = true } }
  init(_ run: @escaping () -> Void) {
    self.run = run
    super.init(frame: .zero)
    title = ""
    isBordered = false
    refusesFirstResponder = true
    target = self
    action = #selector(fire)
    addSubview(spinner)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override func accessibilityPerformPress() -> Bool { DispatchQueue.main.async { self.performClick(nil) }; return true }
  @objc private func fire() { run() }
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }

  /// `faint` marks a detail that is the step's output, for want of what it was asked.
  func show(_ kind: ToolKind, _ detail: String, faint: Bool, _ state: TimelineRecord.ToolState, _ counts: (Int, Int)?) {
    self.kind = kind; self.detail = detail; self.faint = faint; self.status = state; self.counts = counts
    spinner.isHidden = state != .running
    spinner.frame = NSRect(x: 6, y: 5, width: 16, height: 16)
    let said = kind.verb + (detail.isEmpty ? "" : " " + detail)
    setAccessibilityLabel(said)
    toolTip = detail.count > 60 ? detail : nil
    needsDisplay = true
  }

  override func draw(_ rect: NSRect) {
    if opens, hovering || isHighlighted { Theme.hover.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill() }
    let failed = status == .failed, middle = bounds.height / 2
    if status != .running { Icon.image(kind.icon, 15).drawTemplate(in: NSRect(x: 6, y: middle - 7.5, width: 15, height: 15), failed ? Theme.red : Theme.muted, 1) }
    var right = bounds.width - 8
    if opens, hovering || open { Icon.image(open ? "chevron-down" : "chevron-right", 13).drawTemplate(in: NSRect(x: right - 13, y: middle - 6.5, width: 13, height: 13), Theme.muted, 1); right -= 19 }
    let tail = NSMutableAttributedString()
    if times > 1 { tail.append(NSAttributedString(string: "×\(times)" + (counts == nil ? "" : "  "), attributes: [.foregroundColor: Theme.muted])); tail.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), range: NSRange(location: 0, length: tail.length)) }
    if let counts {
      tail.append(NSAttributedString(string: "+\(counts.0)", attributes: [.foregroundColor: Theme.added]))
      tail.append(NSAttributedString(string: " −\(counts.1)", attributes: [.foregroundColor: Theme.removed]))
      tail.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), range: NSRange(location: 0, length: tail.length))
    }
    if failed { tail.append(NSAttributedString(string: (tail.length > 0 ? "  " : "") + L("Failed", "失败"), attributes: [.font: NSFont.ui(ofSize: 12), .foregroundColor: Theme.red])) }
    if tail.length > 0 { let size = tail.size(); tail.draw(at: NSPoint(x: right - size.width, y: (middle - size.height / 2).rounded())); right -= size.width + 10 }
    let verb = NSAttributedString(string: kind.verb, attributes: [.font: NSFont.ui(ofSize: 13.5), .foregroundColor: failed ? Theme.red : Theme.muted])
    let wide = min(verb.size().width, max(0, right - 29))
    verb.draw(with: NSRect(x: 29, y: (middle - verb.size().height / 2).rounded(), width: wide, height: verb.size().height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    let x = 29 + wide + 8
    guard !detail.isEmpty, right - x > 24 else { return }
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = kind.path ? .byTruncatingMiddle : .byTruncatingTail
    let words = NSAttributedString(string: detail, attributes: [.font: plain ? NSFont.ui(ofSize: 13.5) : NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular), .foregroundColor: faint ? Theme.muted : Theme.text, .paragraphStyle: style])
    let high = ceil(words.size().height)
    words.draw(with: NSRect(x: x, y: (middle - high / 2).rounded(), width: right - x, height: high), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
  }
}

/// A line of the work that a press opens.
@MainActor private protocol Step { var open: Bool { get } }

/// Steps of one kind that follow each other, on one line: the files looked at
/// and the searches, or the changes to one file. A press shows each of them.
private final class StepGroup: Block, Step {
  private lazy var row = ToolRow { [weak self] in self?.toggle() }
  private var members: [ToolView] = []
  private(set) var open = false

  override init(frame: NSRect) { super.init(frame: frame); addSubview(row) }
  required init?(coder: NSCoder) { fatalError("not used") }

  func show(_ records: [TimelineRecord], _ views: [ToolView]) {
    var files: Set<String> = [], searches = 0, added = 0, removed = 0, counted = false, failed = false, path = ""
    for record in records {
      guard case .tool(let name, let state, let summary, let diff) = record.body else { continue }
      let kind = ToolKind.of(name), subject = ToolKind.subject(summary, diff)
      if kind.edits {
        path = subject; failed = failed || state == .failed
        if let diff { counted = true; added += diff.additions; removed += diff.deletions }
      } else if kind.reads { files.insert(subject) } else { searches += 1 }
    }
    row.plain = path.isEmpty
    row.times = path.isEmpty ? 1 : records.count
    if path.isEmpty {
      let parts = [files.isEmpty ? nil : L(files.count.of("file"), "\(files.count) 个文件"), searches == 0 ? nil : L(searches == 1 ? "1 search" : "\(searches) searches", "\(searches) 次搜索")].compactMap { $0 }
      row.show(ToolKind(icon: files.isEmpty ? "search" : "file-search", verb: files.isEmpty ? L("Searched", "搜索") : L("Explored", "浏览")), parts.joined(separator: L(", ", "，")), faint: true, .success, nil)
    } else { row.show(ToolKind(icon: "pencil", verb: L("Edited", "编辑"), path: true), path, faint: false, failed ? .failed : .success, counted ? (added, removed) : nil) }
    row.opens = true
    for view in members where !views.contains(where: { $0 === view }) { view.removeFromSuperview() }
    members = views
    place()
    changed()
  }
  /// Those of a closed group are nowhere, wherever they were before.
  private func place() { for view in members { if !open { view.removeFromSuperview() } else if view.superview !== self { addSubview(view) } } }
  private func toggle() {
    open.toggle()
    row.open = open
    place()
    changed()
    ChatView.of(self)?.resized()
  }
  override func arrange(_ width: CGFloat) -> CGFloat {
    row.frame = NSRect(x: -6, y: 0, width: width + 6, height: 26)
    guard open else { return 26 }
    var y: CGFloat = 28
    for view in members { let height = view.fit(width - 20); view.frame = NSRect(x: 20, y: y, width: width - 20, height: height); y += height + 2 }
    return y
  }
  override var texts: [ChatTextView] { open ? members.flatMap(\.texts) : [] }
}

/// A step of the agent: what it ran, and behind a press what came of it.
private final class ToolView: Block, Step {
  private lazy var row = ToolRow { [weak self] in self?.toggle() }
  private var record: TimelineRecord?, input = "", diff: FileDiff?, command = false
  private var boxes: [CodeBox] = [], output: CodeBox?, loaded: Int64 = -1
  private(set) var open = false

  override init(frame: NSRect) { super.init(frame: frame); addSubview(row) }
  required init?(coder: NSCoder) { fatalError("not used") }

  func show(_ record: TimelineRecord, _ tool: String, _ status: TimelineRecord.ToolState, _ text: String, _ diff: FileDiff?) {
    guard record != self.record else { return }
    self.record = record
    self.diff = diff
    let kind = ToolKind.of(tool)
    command = kind.command
    input = ChatRender.uncolored(text).trimmingCharacters(in: .whitespacesAndNewlines)
    // Entries of before the daemon kept the input have only their output to show.
    let source = input.isEmpty ? ChatRender.uncolored(record.preview).trimmingCharacters(in: .whitespacesAndNewlines) : input
    let lines = source.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
    let first = lines.first.map { String($0.prefix(300)) } ?? ""
    row.show(kind, lines.count > 1 ? first + " …" : first, faint: input.isEmpty, status, diff.map { ($0.additions, $0.deletions) })
    row.opens = record.bytes > 0 || diff?.patch.isEmpty == false || long
    if open { fill() }
    changed()
  }
  /// More than its line holds.
  private var long: Bool { input.contains("\n") || input.count > 90 }

  private func toggle() {
    guard row.opens || open else { return }
    open.toggle()
    row.open = open
    if open { fill() } else { boxes.forEach { $0.removeFromSuperview() }; boxes = []; output = nil; loaded = -1 }
    changed()
    ChatView.of(self)?.resized()
  }

  private func fill() {
    guard let record else { return }
    boxes.forEach { $0.removeFromSuperview() }
    boxes = []
    if long {
      let box = CodeBox(limit: 240)
      box.show(input, language: command ? "bash" : "", title: command ? L("Command", "命令") : L("Input", "输入"))
      boxes.append(box)
    }
    if let diff, !diff.patch.isEmpty {
      let box = CodeBox(limit: 480)
      box.show(diff.patch + (diff.truncated == true ? "\n…" : ""), language: "diff", title: diff.path)
      boxes.append(box)
    }
    if record.bytes > 0 {
      let box = output ?? CodeBox(limit: 360)
      if output == nil { box.show(record.preview, language: "", title: L("Output", "输出")) }
      output = box
      boxes.append(box)
      // The preview is the beginning; the rest is read once for each state of the entry.
      if record.bytes > Int64(TimelineRecord.previewBytes), loaded != record.revision, let chat = ChatView.of(self) {
        loaded = record.revision
        Task { [weak self] in
          guard let text = try? await chat.body(of: record), let self, self.output === box, self.record?.revision == record.revision else { return }
          box.show(text, language: "", title: L("Output", "输出"))
          changed()
          chat.resized()
        }
      } else if record.bytes <= Int64(TimelineRecord.previewBytes) { box.show(record.preview, language: "", title: L("Output", "输出")) }
    } else { output = nil }
    boxes.forEach(addSubview)
  }

  override func arrange(_ width: CGFloat) -> CGFloat {
    row.frame = NSRect(x: -6, y: 0, width: width + 6, height: 26)
    var y: CGFloat = 26
    for box in boxes { let height = box.fit(width - 23); box.frame = NSRect(x: 23, y: y + 4, width: width - 23, height: height); y += height + 8 }
    return boxes.isEmpty ? y : y + 4
  }
  override var texts: [ChatTextView] { boxes.flatMap(\.texts) }
}

/// One line: something that was asked or done and needs nothing more.
private final class NoteView: Block {
  private let mark = IconMark("bot", 15), text = label("", 14, Theme.muted)
  override init(frame: NSRect) { super.init(frame: frame); addSubview(mark); addSubview(text) }
  required init?(coder: NSCoder) { fatalError("not used") }
  func show(_ icon: String, _ note: String) { mark.name = icon; if text.stringValue != note { text.stringValue = note; changed() } }
  override func arrange(_ width: CGFloat) -> CGFloat {
    let height = text.height(for: width - 23)
    mark.frame = NSRect(x: 0, y: 1, width: 15, height: 15)
    text.frame = NSRect(x: 23, y: 0, width: width - 23, height: height)
    return height
  }
}

/// An agent that this one started: its own helper, or a session.
private final class HelperView: Block {
  private let id: String, note = NoteView()
  private var output: CodeBox?, loading = false
  private lazy var more = IconButton("external-link", "", title: " ", size: 13, font: .ui(ofSize: 12, weight: .medium), tint: Theme.text) { [weak self] in self?.act() }
  init(_ id: String, session: Bool) { self.id = id; isSession = session; super.init(frame: .zero); addSubview(note); addSubview(more) }
  required init?(coder: NSCoder) { fatalError("not used") }
  private let isSession: Bool
  private var title: String { isSession ? L("Open Session", "打开子会话") : output == nil ? L("Show Work", "查看执行详情") : L("Hide Work", "收起执行详情") }
  func show(_ icon: String, _ text: String) { note.show(icon, text); changed() }

  private func act() {
    guard let chat = ChatView.of(self), !loading else { return }
    if isSession { return chat.open(id) }
    if let output { output.removeFromSuperview(); self.output = nil; changed(); chat.resized(); return }
    loading = true
    Task {
      defer { loading = false }
      let text: String
      do { let found = try await chat.work(of: id); text = found.isEmpty ? L("Nothing yet.", "还没有内容。") : found } catch { text = error.localizedDescription }
      let box = CodeBox(limit: 360)
      box.show(text, language: "", title: L("Work", "执行详情"))
      output = box
      addSubview(box)
      changed()
      chat.resized()
    }
  }
  override func arrange(_ width: CGFloat) -> CGFloat {
    var y = note.fit(width)
    note.frame = NSRect(x: 0, y: 0, width: width, height: y)
    if more.label != title { more.label = title; more.toolTip = title; more.setAccessibilityLabel(title) }
    more.frame = NSRect(x: 17, y: y + 4, width: more.wantedWidth, height: 26)
    y += 30
    if let output { let height = output.fit(width - 23); output.frame = NSRect(x: 23, y: y + 4, width: width - 23, height: height); y += height + 8 }
    return y
  }
  override var texts: [ChatTextView] { output?.texts ?? [] }
}

/// A framed question to the user with its buttons at the bottom.
private class Card: Block {
  let box = Surface(Theme.block, line: Theme.hairline, radius: 12), foot = Surface(Theme.composer), line = Surface(Theme.hairline)
  let mark: IconMark, title = label("", 16, Theme.text, .medium), note = label("", 14, Theme.muted), problem = label("", 13, Theme.red)
  var buttons: [PillButton] = []
  init(_ icon: String, tint: NSColor = Theme.text) {
    mark = IconMark(icon, 16, tint)
    super.init(frame: .zero)
    box.clipsToBounds = true
    addSubview(box)
    foot.addSubview(line)
    for view in [mark, title, note, foot] as [NSView] { box.addSubview(view) }
    foot.addSubview(problem)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  func arrangeBody(_ width: CGFloat, _ y: CGFloat) -> CGFloat { y }
  override func arrange(_ width: CGFloat) -> CGFloat {
    let inner = width - 32
    var y: CGFloat = 16
    let top = title.height(for: inner - 24)
    mark.frame = NSRect(x: 16, y: y + 3, width: 16, height: 16)
    title.frame = NSRect(x: 40, y: y, width: inner - 24, height: top)
    y += top + 5
    if !note.stringValue.isEmpty { let height = note.height(for: inner); note.frame = NSRect(x: 16, y: y, width: inner, height: height); y += height + 14 }
    y = arrangeBody(inner, y)
    foot.isHidden = buttons.isEmpty
    if !buttons.isEmpty {
      foot.frame = NSRect(x: 0, y: y, width: width, height: 60)
      line.frame = NSRect(x: 0, y: 0, width: width, height: 1)
      var x = width - 16
      for button in buttons.reversed() {
        if button.superview !== foot { foot.addSubview(button) }
        let wide = button.wantedWidth
        x -= wide
        button.frame = NSRect(x: x, y: 15, width: wide, height: 30)
        x -= 9
      }
      problem.frame = NSRect(x: 16, y: 21, width: max(0, x - 16), height: 18)
      y += 60
    }
    box.frame = NSRect(x: 0, y: 0, width: width, height: y)
    return y
  }
  /// The session that asks, if it is not the one on screen.
  var asker: String?
  /// Sends an answer once; the buttons come back only when it failed.
  func send(_ work: @escaping @MainActor (ChatView) async throws -> Void) {
    guard let chat = ChatView.of(self) else { return }
    buttons.forEach { $0.isEnabled = false }
    problem.stringValue = ""
    Task {
      do { try await work(chat); chat.answered() } catch { problem.stringValue = error.localizedDescription; problem.toolTip = error.localizedDescription; buttons.forEach { $0.isEnabled = true } }
    }
  }
}

private final class PermissionCard: Card {
  private let field = Surface(Theme.secondary, radius: 8), tool = label("", 13)
  init(_ request: String) {
    self.request = request
    super.init("shield-alert")
    note.stringValue = L("Check whether this may go on.", "请确认这项操作是否可以继续。")
    tool.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    box.addSubview(field)
    field.addSubview(tool)
    buttons = [PillButton(L("Deny", "拒绝"), .danger) { [weak self] in self?.reply(false) },
      PillButton(L("Allow Once", "允许一次"), .primary) { [weak self] in self?.reply(true) }]
    buttons[0].key = "esc"; buttons[0].toolTip = L("Escape, while nothing is written", "Esc（输入框为空时）")
    buttons[1].key = "⏎"; buttons[1].toolTip = L("Return, while nothing is written", "回车（输入框为空时）")
  }
  private let request: String
  /// False when it was answered already.
  var waits: Bool { buttons.allSatisfy(\.isEnabled) }
  func reply(_ allow: Bool) { send { [asker, request] in try await $0.client().permit(asker ?? $0.id, request, allow) } }
  required init?(coder: NSCoder) { fatalError("not used") }
  func show(_ summary: String, _ name: String) {
    let text = summary.isEmpty ? name : summary
    guard title.stringValue != text || tool.stringValue != name else { return }
    title.stringValue = text
    tool.stringValue = name
    changed()
  }
  override func arrangeBody(_ width: CGFloat, _ y: CGFloat) -> CGFloat {
    let height = tool.height(for: width - 24)
    field.frame = NSRect(x: 16, y: y, width: width, height: height + 24)
    tool.frame = NSRect(x: 12, y: 12, width: width - 24, height: height)
    return y + height + 40
  }
}

private final class QuestionCard: Card {
  private final class Choice: NSButton {
    let option: AgentQuestion.Option
    private let run: (Choice) -> Void
    init(_ option: AgentQuestion.Option, _ run: @escaping (Choice) -> Void) {
      self.option = option; self.run = run
      super.init(frame: .zero)
      title = ""
      setButtonType(.pushOnPushOff)
      isBordered = false
      setAccessibilityLabel(option.label)
      refusesFirstResponder = true
      toolTip = option.preview
      target = self
      action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    @objc private func fire() { run(self); needsDisplay = true }
    private var words: NSAttributedString {
      let text = NSMutableAttributedString(string: option.label, attributes: [.font: NSFont.ui(ofSize: 14, weight: .medium), .foregroundColor: Theme.text])
      if let more = option.description, !more.isEmpty { text.append(NSAttributedString(string: "\n" + more, attributes: [.font: NSFont.ui(ofSize: 13), .foregroundColor: Theme.muted])) }
      return text
    }
    func height(for width: CGFloat) -> CGFloat { ceil(words.boundingRect(with: NSSize(width: width - 24, height: 10_000), options: [.usesLineFragmentOrigin]).height) + 20 }
    override func draw(_ rect: NSRect) {
      let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
      (state == .on ? Theme.accentSoft : Theme.composer).setFill(); path.fill()
      (state == .on ? Theme.accent : Theme.border).setStroke(); path.stroke()
      words.draw(with: bounds.insetBy(dx: 12, dy: 10), options: [.usesLineFragmentOrigin])
    }
  }
  private let questions: [AgentQuestion]
  private var parts: [(head: NSTextField, choices: [Choice], other: NSTextField?)] = []

  init(_ request: String, _ questions: [AgentQuestion]) {
    self.questions = questions
    super.init("list-checks")
    title.stringValue = L("The agent needs your choice", "Agent 需要你的选择")
    for question in questions {
      let head = label(question.question, 14, Theme.text, .medium)
      box.addSubview(head)
      var choices: [Choice] = []
      choices = question.options.map { option in
        Choice(option) { [weak self] chosen in
          guard let self, let part = parts.first(where: { $0.choices.contains { $0 === chosen } }) else { return }
          if !question.multiSelect, chosen.state == .on { for choice in part.choices where choice !== chosen { choice.state = .off; choice.needsDisplay = true }; part.other?.stringValue = "" }
        }
      }
      choices.forEach(box.addSubview)
      var other: NSTextField?
      if question.allowOther || question.options.isEmpty {
        let field = NSTextField()
        field.placeholderString = question.options.isEmpty ? L("Your answer", "你的回答") : L("Other", "其他")
        field.font = .ui(ofSize: 14)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(field.placeholderString)
        let around = Surface(Theme.composer, line: Theme.border, radius: 8)
        around.addSubview(field)
        box.addSubview(around)
        other = field
      }
      parts.append((head, choices, other))
    }
    buttons = [PillButton(L("Cancel Question", "取消问题"), .plain) { [weak self] in if let self { send { [asker] in try await $0.client().answer(asker ?? $0.id, request, nil) } } },
      PillButton(L("Submit", "提交回答"), .primary) { [weak self] in self?.submit(request) }]
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  private func submit(_ request: String) {
    let answers = zip(questions, parts).map { question, part -> (id: String, values: [String]) in
      let typed = part.other?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let chosen = part.choices.filter { $0.state == .on }.map(\.option.label)
      return (question.id, question.multiSelect ? chosen + (typed.isEmpty ? [] : [typed]) : typed.isEmpty ? chosen : [typed])
    }
    guard answers.allSatisfy({ !$0.values.isEmpty }) else { problem.stringValue = L("Answer every question first.", "请先回答每个问题。"); return }
    send { [asker] in try await $0.client().answer(asker ?? $0.id, request, answers) }
  }

  override func arrangeBody(_ width: CGFloat, _ y: CGFloat) -> CGFloat {
    var y = y + 6
    let half = ((width - 8) / 2).rounded(.down)
    for part in parts {
      let height = part.head.height(for: width)
      part.head.frame = NSRect(x: 16, y: y, width: width, height: height)
      y += height + 8
      for start in stride(from: 0, to: part.choices.count, by: 2) {
        let row = part.choices[start..<min(start + 2, part.choices.count)], tall = row.map { $0.height(for: half) }.max()!
        for (column, choice) in row.enumerated() { choice.frame = NSRect(x: 16 + CGFloat(column) * (half + 8), y: y, width: half, height: tall) }
        y += tall + 8
      }
      if let other = part.other { other.superview?.frame = NSRect(x: 16, y: y, width: width, height: 30); other.frame = NSRect(x: 8, y: 6, width: width - 16, height: 18); y += 38 }
      y += 8
    }
    return y + 4
  }
}

private final class ErrorCard: Card {
  init() { super.init("circle-alert", tint: Theme.red); title.stringValue = L("Agent error", "Agent 运行错误"); title.textColor = Theme.red }
  required init?(coder: NSCoder) { fatalError("not used") }
  func show(_ text: String) { if note.stringValue != text { note.stringValue = text; changed() } }
}

/// The files that an answer names.
private final class ResultFiles: Block {
  private let title = label(L("Files", "成果文件"), 13, Theme.muted)
  private var files: [String] = [], buttons: [IconButton] = []
  override init(frame: NSRect) { super.init(frame: frame); addSubview(title) }
  required init?(coder: NSCoder) { fatalError("not used") }
  func show(_ next: [String]) {
    guard next != files else { return }
    files = next
    buttons.forEach { $0.removeFromSuperview() }
    buttons = next.prefix(24).map { path in
      let button = IconButton("file", L("Open file ", "打开文件 ") + path, title: path, size: 13, font: .ui(ofSize: 13), tint: Theme.text) { [weak self] in if let self { ChatView.of(self)?.openFile(path) } }
      button.toolTip = path
      addSubview(button)
      return button
    }
    changed()
  }
  override func arrange(_ width: CGFloat) -> CGFloat {
    title.frame = NSRect(x: 0, y: 0, width: width, height: 18)
    var x: CGFloat = 0, y: CGFloat = 24
    for button in buttons {
      let wide = min(width, button.wantedWidth)
      if x > 0, x + wide > width { x = 0; y += 28 }
      button.frame = NSRect(x: x, y: y, width: wide, height: 26)
      x += wide + 6
    }
    return y + 26
  }
}

/// The files that a turn changed.
private final class ChangesView: Block {
  private let title = label("", 13, Theme.muted)
  private lazy var review = IconButton("git-branch", L("Review the Changes", "审查改动"), title: L("Review", "审查"), size: 13, font: .ui(ofSize: 13)) { [weak self] in if let self { ChatView.of(self)?.review() } }
  private var rows: [(diff: FileDiff, button: IconButton, count: NSTextField, box: CodeBox?, open: IconButton)] = []
  override init(frame: NSRect) { super.init(frame: frame); [title, review].forEach(addSubview) }
  required init?(coder: NSCoder) { fatalError("not used") }

  func show(_ diffs: [FileDiff], _ workspace: String) {
    guard diffs != rows.map(\.diff) else { return }
    for row in rows { row.button.removeFromSuperview(); row.count.removeFromSuperview(); row.box?.removeFromSuperview(); row.open.removeFromSuperview() }
    let words = NSMutableAttributedString(string: L("\(diffs.count.of("file")) changed", "更改了 \(diffs.count) 个文件") + "   ", attributes: [.foregroundColor: Theme.muted, .font: NSFont.ui(ofSize: 13)])
    let digits = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    words.append(NSAttributedString(string: "+\(diffs.reduce(0) { $0 + $1.additions })", attributes: [.foregroundColor: Theme.added, .font: digits]))
    words.append(NSAttributedString(string: "  −\(diffs.reduce(0) { $0 + $1.deletions })", attributes: [.foregroundColor: Theme.removed, .font: digits]))
    title.attributedStringValue = words
    rows = diffs.map { diff in
      let name = diff.path.hasPrefix(workspace + "/") ? String(diff.path.dropFirst(workspace.count + 1)) : diff.path
      let button = IconButton("chevron-right", name, title: name, size: 13, font: .monospacedSystemFont(ofSize: 13, weight: .regular), tint: Theme.text) { [weak self] in self?.toggle(diff) }
      button.leftAligned = true
      let count = label("", 13), text = NSMutableAttributedString(string: "+\(diff.additions)", attributes: [.foregroundColor: Theme.added])
      text.append(NSAttributedString(string: "  −\(diff.deletions)", attributes: [.foregroundColor: Theme.removed]))
      text.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular), range: NSRange(location: 0, length: text.length))
      count.attributedStringValue = text
      addSubview(button)
      addSubview(count)
      let open = IconButton("external-link", L("Open file ", "打开文件 ") + name, size: 13) { [weak self] in if let self { ChatView.of(self)?.openFile(name) } }
      open.isHidden = name.hasPrefix("/")
      addSubview(open)
      return (diff, button, count, nil, open)
    }
    changed()
  }
  private func toggle(_ diff: FileDiff) {
    guard let index = rows.firstIndex(where: { $0.diff == diff }) else { return }
    if let box = rows[index].box { box.removeFromSuperview(); rows[index].box = nil } else {
      let box = CodeBox(limit: 480)
      box.show(diff.patch + (diff.truncated == true ? "\n…" : ""), language: "diff")
      addSubview(box)
      rows[index].box = box
    }
    rows[index].button.icon = Icon.image(rows[index].box == nil ? "chevron-right" : "chevron-down", 13)
    changed()
    ChatView.of(self)?.resized()
  }
  override func arrange(_ width: CGFloat) -> CGFloat {
    let wide = min(width, ceil(title.attributedStringValue.size().width) + 6)
    title.frame = NSRect(x: 0, y: 3, width: wide, height: 18)
    review.frame = NSRect(x: min(wide + 6, max(0, width - review.wantedWidth)), y: 0, width: review.wantedWidth, height: 24)
    var y: CGFloat = 30
    for row in rows {
      let count = ceil(row.count.attributedStringValue.size().width) + 6 + 28
      row.button.frame = NSRect(x: 0, y: y, width: min(row.button.wantedWidth, width - count - 10), height: 26)
      row.count.frame = NSRect(x: row.button.frame.maxX + 6, y: y + 4, width: count - 28, height: 18)
      row.open.frame = NSRect(x: row.count.frame.maxX, y: y, width: 26, height: 26)
      y += 28
      if let box = row.box { let height = box.fit(width); box.frame = NSRect(x: 0, y: y, width: width, height: height); y += height + 8 }
    }
    return y
  }
}

/// How far a request to a Bot is, and what can be done about it.
private final class JobBar: Block {
  private let spinner = Spinner(), words = label("", 12, Theme.muted)
  private var buttons: [IconButton] = [], job: BotJob?
  override init(frame: NSRect) { super.init(frame: frame); [spinner, words].forEach(addSubview) }
  required init?(coder: NSCoder) { fatalError("not used") }

  func show(_ job: BotJob) {
    guard job.state != self.job?.state || job.worker != self.job?.worker else { return }
    self.job = job
    spinner.isHidden = !["starting", "running", "pausing", "cancelling"].contains(job.state)
    words.stringValue = BotWords.state(job.state)
    words.textColor = job.state == "failed" ? Theme.red : job.state == "waiting" ? Theme.yellow : Theme.muted
    buttons.forEach { $0.removeFromSuperview() }
    func button(_ icon: String, _ title: String, _ act: @escaping (ChatView) -> Void) -> IconButton {
      IconButton(icon, title, title: title, size: 13, font: .ui(ofSize: 12)) { [weak self] in if let self, let chat = ChatView.of(self) { act(chat) } }
    }
    func control(_ icon: String, _ title: String, _ verb: String) -> IconButton { button(icon, title) { $0.control(verb, job.id) } }
    buttons = switch job.state {
    case "queued", "running", "waiting": [control("pause", L("Pause", "暂停"), "pause"), control("square", L("Stop", "停止"), "cancel")]
    case "starting": [control("square", L("Stop", "停止"), "cancel")]
    case "paused": [control("play", L("Continue", "继续"), "resume"), control("square", L("Stop", "停止"), "cancel")]
    case "failed", "cancelled": job.dispatch == nil ? [control("rotate-cw", L("Try Again", "重试"), "retry")] : []
    default: []
    }
    if let worker = job.worker { buttons.append(button("external-link", L("Show Work", "查看过程")) { $0.open(worker) }) }
    buttons.forEach(addSubview)
    changed()
  }
  override func arrange(_ width: CGFloat) -> CGFloat {
    var x: CGFloat = 0
    if !spinner.isHidden { spinner.frame = NSRect(x: 0, y: 5, width: 16, height: 16); x = 23 }
    let wide = ceil(words.intrinsicContentSize.width) + 6
    words.frame = NSRect(x: x, y: 5, width: wide, height: 17)
    x += wide + 6
    for button in buttons { button.frame = NSRect(x: x, y: 0, width: button.wantedWidth, height: 26); x += button.wantedWidth + 2 }
    return 26
  }
}

/// The line that says how much was done, and opens it.
private final class ProcessButton: NSButton {
  private let run: () -> Void
  private let spinner = Spinner()
  private var text = "", open = false, done = false
  init(_ run: @escaping () -> Void) {
    self.run = run
    super.init(frame: .zero)
    title = ""
    isBordered = false
    refusesFirstResponder = true
    target = self
    action = #selector(fire)
    addSubview(spinner)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  @objc private func fire() { run() }
  /// `now` says what is being done, `all` what was done.
  func show(_ count: Int, open: Bool, done: Bool, now: String, all: String) {
    isEnabled = count > 0
    text = count == 0 ? L("Working…", "处理中…") : done ? all : "\(now)  \(count)"
    self.open = open
    self.done = done
    spinner.isHidden = done
    spinner.frame = NSRect(x: 11, y: 6, width: 16, height: 16)
    setAccessibilityLabel(text)
    needsDisplay = true
  }
  private var words: NSAttributedString { NSAttributedString(string: text, attributes: [.font: NSFont.ui(ofSize: 12.8), .foregroundColor: Theme.muted]) }
  var wantedWidth: CGFloat { ceil(words.size().width) + 62 }
  override func draw(_ rect: NSRect) {
    if isHighlighted { Theme.hover.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill() }
    if done { Icon.image("check", 15).drawTemplate(in: NSRect(x: 11, y: 6.5, width: 15, height: 15), Theme.muted, 1) }
    let words = words
    words.draw(at: NSPoint(x: 34, y: ((bounds.height - words.size().height) / 2).rounded()))
    if isEnabled { Icon.image(open ? "chevron-up" : "chevron-down", 14).drawTemplate(in: NSRect(x: bounds.width - 23, y: 7, width: 14, height: 14), Theme.muted, 1) }
  }
}

/// Turns in the render server, so waiting costs the app nothing.
private final class Spinner: NSView {
  private let ring = CAShapeLayer()
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    ring.fillColor = nil
    ring.lineWidth = 1.5
    ring.lineCap = .round
    ring.strokeEnd = 0.75
    layer?.addSublayer(ring)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() { ring.strokeColor = Theme.muted.cgColor }
  override func layout() {
    super.layout()
    ring.frame = bounds
    ring.path = CGPath(ellipseIn: bounds.insetBy(dx: 2, dy: 2), transform: nil)
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    ring.removeAllAnimations()
    guard window != nil else { return }
    let turn = CABasicAnimation(keyPath: "transform.rotation.z")
    turn.byValue = -2 * Double.pi
    turn.duration = 1
    turn.repeatCount = .infinity
    ring.add(turn, forKey: "turn")
  }
}

/// A question of the user with everything that followed.
final class TurnView: Block {
  /// Whose names stand beside the messages. Without an agent this is no Bot.
  struct Voices { var agent: String?; var thread: String?; var speaker: (String) -> String? = { _ in nil } }
  private var bar: JobBar?
  private var views: [String: Block] = [:]
  private var users: [Block] = [], trace: [Block] = [], outcomes: [Block] = []
  private lazy var process = ProcessButton { [weak self] in self?.toggle() }
  private let status = label("", 12, Theme.muted)
  private var changes: ChangesView?, results: ResultFiles?
  /// What the user chose; otherwise open while the turn runs.
  private var chosen: Bool?
  private var turn: Turn?
  private var isOpen: Bool { chosen ?? !(turn?.completed ?? true) }

  override init(frame: NSRect) {
    super.init(frame: frame)
    // All turns move on every frame of a resize, and nobody listens.
    postsFrameChangedNotifications = false
    [process, status].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  func show(_ turn: Turn, _ store: TimelineStore, workspace: String, _ voices: Voices) {
    if self.turn?.completed == false, turn.completed { chosen = nil }
    self.turn = turn
    var used: Set<String> = []
    func view<V: Block>(_ record: TimelineRecord, _ kind: String, _ make: () -> V) -> V {
      let key = kind + record.id
      used.insert(key)
      if let known = views[key] as? V { return known }
      let made = make()
      made.identifier = .init(record.id)
      views[key] = made
      return made
    }
    func item(_ record: TimelineRecord, outcome: Bool) -> Block {
      switch record.body {
      case .message:
        if outcome { 
          let message = view(record, "a") { AgentMessage() }
          let answers = voices.agent == nil ? [] : turn.activity.filter { if case .message(user: false, _, _) = $0.body { true } else { false } }
          message.show(store.text(record), voices, all: answers.isEmpty ? nil : (answers + [record]).map(store.text).joined(separator: "\n\n"))
          return message
        }
        let text = view(record, "t") { TraceText(thoughts: false) }
        text.show(store.text(record))
        return text
      case .reasoning: let text = view(record, "r") { TraceText(thoughts: true) }; text.show(store.text(record)); return text
      case .tool(let name, let state, let summary, let diff): let tool = view(record, "c") { ToolView() }; tool.show(record, name, state, summary, diff); return tool
      case .permission(let request, let name, let resolved):
        if resolved {
          let label = record.allowed.map { $0 ? L("Allowed", "已允许") : L("Denied", "已拒绝") } ?? L("Handled", "已处理")
          let note = view(record, "n") { NoteView() }
          note.show("shield-alert", label + " · " + (record.preview.isEmpty ? name : record.preview))
          return note
        }
        let card = view(record, "p") { PermissionCard(request) }
        card.asker = turn.job?.worker
        card.show(store.text(record), name)
        return card
      case .question(let request, let questions, let resolved):
        if resolved {
          let label = record.cancelled.map { $0 ? L("Cancelled", "已取消") : L("Answered", "已回答") } ?? L("Handled", "已处理")
          let note = view(record, "n") { NoteView() }
          note.show("list-checks", label + " · " + questions.map(\.question).joined(separator: " · "))
          return note
        }
        let card = view(record, "q") { QuestionCard(request, questions) }
        card.asker = turn.job?.worker
        return card
      case .subagent(let helper, let name, let role, let state, let summary):
        let note = view(record, "s") { HelperView(helper, session: role == TimelineRecord.childRole) }
        let words = ["running": L("running", "运行中"), "starting": L("starting", "启动中"), "waiting_input": L("waiting", "等待输入"), "failed": L("failed", "失败")][state] ?? L("done", "已完成")
        if role == TimelineRecord.childRole { note.show("bot", L("Child session", "子会话") + " · \(words)\n\(name.prefix(200))"); return note }
        note.show("bot", "\(name)\(role.map { " · \($0)" } ?? "") · \(words)\(summary.isEmpty ? "" : "\n\(summary.prefix(400))")")
        return note
      default: let card = view(record, "e") { ErrorCard() }; card.show(store.text(record)); return card
      }
    }
    let continued = turn.users.isEmpty && turn.job == nil && voices.agent != nil ? turn.activity.first ?? turn.outcomes.first : nil
    users = turn.users.isEmpty ? continued.map { record in let note = view(record, "k") { NoteView() }; note.show("corner-down-right", L("Continued", "接着上一轮")); return [note] } ?? [] : turn.users.map { record in
      if record.isChildReport { let note = view(record, "n") { NoteView() }; note.show("bot", L("News of the child sessions went to the agent.", "子会话的进展已交给 Agent。")); return note }
      if voices.agent != nil, let task = BotText.scheduled(store.text(record)) {
        // What the agent was told is there for those who look for it.
        let note = view(record, "n") { TraceText(thoughts: true, title: L("Scheduled: ", "定时任务：") + BotText.taskLabel(task.name)) }
        note.show(BotText.plain(task.text))
        return note
      }
      let message = view(record, "u") { UserMessage() }
      if case .message(_, _, let attachments) = record.body { message.show(store.text(record), attachments, voices, more: voices.agent != nil && record.id != turn.users.first?.id) }
      return message
    }
    /// What steps that follow each other share, if they are shown as one.
    func run(_ record: TimelineRecord) -> String? {
      guard case .tool(let name, let state, let summary, let diff) = record.body, state != .running else { return nil }
      let kind = ToolKind.of(name)
      if kind.reads || kind.searches { return "look" }
      let path = ToolKind.subject(summary, diff)
      return kind.edits && !path.isEmpty ? "edit " + path : nil
    }
    trace = []
    var from = 0
    while isOpen, from < turn.activity.count {
      let key = run(turn.activity[from])
      var to = from + 1
      if key != nil { while to < turn.activity.count, run(turn.activity[to]) == key { to += 1 } }
      let steps = turn.activity[from..<to]
      // Two files read are two lines; more of them are a list of their own.
      if let key, steps.count >= (key == "look" ? 3 : 2) {
        let group = view(steps[from], "g") { StepGroup() }
        group.show(Array(steps), steps.compactMap { item($0, outcome: false) as? ToolView })
        trace.append(group)
      } else { trace += steps.map { item($0, outcome: false) } }
      from = to
    }
    outcomes = turn.outcomes.map { item($0, outcome: true) }
    for (key, view) in views where !used.contains(key) {
      // Folded work keeps what the user opened in it.
      if turn.activity.contains(where: { key.hasSuffix($0.id) }) { view.removeFromSuperview() } else { view.removeFromSuperview(); views[key] = nil }
    }
    for view in users + trace + outcomes where view.superview !== self { addSubview(view) }
    // Also before the first step, so a message that was sent shows that it is being answered.
    process.isHidden = turn.activity.isEmpty && (turn.completed || turn.job != nil || !turn.outcomes.isEmpty)
    process.show(turn.activity.count, open: isOpen, done: turn.completed, now: Self.doing(turn.activity.last), all: turn.completed ? Self.done(turn.activity) : "")
    if turn.completed, !turn.diffs.isEmpty {
      let list = changes ?? ChangesView()
      if changes == nil { changes = list; addSubview(list) }
      list.show(turn.diffs, workspace)
    } else { changes?.removeFromSuperview(); changes = nil }
    let files = turn.completed && !workspace.isEmpty ? turn.final.map { MarkdownText.files(store.text($0), in: workspace) } ?? [] : []
    if files.isEmpty { results?.removeFromSuperview(); results = nil } else {
      let list = results ?? ResultFiles()
      if results == nil { results = list; addSubview(list) }
      list.show(files)
    }
    if let job = turn.job, job.number > 0 {
      let bar = bar ?? JobBar()
      if self.bar == nil { self.bar = bar; addSubview(bar) }
      bar.show(job)
    }
    let silent = turn.final == nil
    status.stringValue = !turn.completed || turn.job != nil ? "" : turn.finish == "failed" ? silent ? L("Turn failed without an answer", "本轮失败，没有最终答复") : L("Turn failed", "本轮失败")
      : turn.finish == "interrupted" ? silent ? L("Turn stopped without an answer", "本轮已停止，没有最终答复") : L("Turn stopped", "本轮已停止") : silent ? L("Turn complete without an answer", "本轮完成，没有最终答复") : L("Turn complete", "本轮完成")
    changed()
  }

  private static func doing(_ record: TimelineRecord?) -> String {
    switch record?.body {
    case .reasoning: L("Reasoning", "正在思考")
    case .tool(let name, .running, let summary, _):
      { let kind = ToolKind.of(name), what = summary.split(separator: "\n").first.map { String($0.prefix(48)) } ?? ""
        return kind.command || kind.path ? "\(kind.verb) \(what)" : L("Running \(name.prefix(40))", "正在运行 \(name.prefix(40))") }()
    case .subagent: L("Working with a helper", "正在协调子任务")
    case .message: L("Writing", "正在生成回答")
    default: L("Working", "执行过程")
    }
  }
  /// What was done, by kind: the three that tell most.
  private static func done(_ activity: [TimelineRecord]) -> String {
    var commands = 0, searches = 0, helpers = 0, others = 0, read: Set<String> = [], edited: Set<String> = []
    for record in activity {
      switch record.body {
      case .tool(let name, _, let summary, let diff):
        let kind = ToolKind.of(name), subject = ToolKind.subject(summary, diff)
        if kind.command { commands += 1 } else if kind.edits { edited.insert(subject) } else if kind.reads { read.insert(subject) } else if kind.searches { searches += 1 } else { others += 1 }
      case .subagent: helpers += 1
      default: break
      }
    }
    let parts = [
      commands == 0 ? nil : L("ran " + commands.of("command"), "运行 \(commands) 条命令"),
      edited.isEmpty ? nil : L("edited " + edited.count.of("file"), "编辑 \(edited.count) 个文件"),
      read.isEmpty ? nil : L("read " + read.count.of("file"), "读取 \(read.count) 个文件"),
      searches == 0 ? nil : L(searches == 1 ? "1 search" : "\(searches) searches", "搜索 \(searches) 次"),
      helpers == 0 ? nil : L(helpers.of("helper"), "\(helpers) 个子任务"),
      others == 0 ? nil : L(others.of("other step"), "其他 \(others) 步"),
    ].compactMap { $0 }.prefix(3).joined(separator: " · ")
    return parts.isEmpty ? L("Thoughts", "思考过程") : parts.prefix(1).uppercased() + parts.dropFirst()
  }
  private func toggle() {
    chosen = !isOpen
    ChatView.of(self)?.refresh(self)
  }
  /// Answers the request that waits here. False when there is none.
  func permit(_ allow: Bool) -> Bool {
    guard let card = outcomes.compactMap({ $0 as? PermissionCard }).last(where: \.waits) else { return false }
    card.reply(allow)
    return true
  }

  override func arrange(_ width: CGFloat) -> CGFloat {
    var y: CGFloat = 0
    func place(_ view: Block, x: CGFloat = 0, gap: CGFloat = 22) {
      let height = view.fit(width - x)
      view.frame = NSRect(x: x, y: y, width: width - x, height: height)
      y += height + gap
    }
    users.forEach { place($0) }
    if !process.isHidden { process.frame = NSRect(x: -11, y: y, width: min(width + 11, process.wantedWidth), height: 28); y += 28 + (trace.isEmpty ? 22 : 8) }
    // Steps stand close as one list; words between them have air.
    for (index, view) in trace.enumerated() {
      let next = index + 1 < trace.count ? trace[index + 1] : nil
      let close = (view as? Step)?.open == false && (next as? Step)?.open == false
      place(view, gap: next == nil ? 22 : close ? 2 : 12)
    }
    outcomes.forEach { place($0) }
    if let results { place(results) }
    if let changes { place(changes) }
    if let bar { place(bar) }
    status.isHidden = status.stringValue.isEmpty
    // In the line of the button that copies the answer, if that is what stands above.
    if !status.isHidden, outcomes.last is AgentMessage, results == nil, changes == nil, bar == nil { status.frame = NSRect(x: 26, y: y - 22 - 20, width: width - 26, height: 19) }
    else if !status.isHidden { status.frame = NSRect(x: 0, y: y, width: width, height: 19); y += 19 + 22 }
    return y - 22
  }

  override var texts: [ChatTextView] { (users + trace + outcomes).flatMap(\.texts) }
  /// The entry at a height, to keep it in place while others change.
  func entry(at y: CGFloat) -> NSView? { (users + trace + outcomes).first { $0.frame.maxY > y } }
  func entry(_ id: NSUserInterfaceItemIdentifier?) -> NSView? { id.flatMap { id in (users + trace + outcomes).first { $0.identifier == id } } }
}
