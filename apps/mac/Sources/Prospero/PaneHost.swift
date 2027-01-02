import AppKit
import ProsperoKit

/// One leaf of the split tree.
class Pane: NSView {
  let id: String
  /// Something has been drawn, so showing this pane cannot flash an empty one.
  var ready = false
  var onReady: (() -> Void)?
  private let shade = Shade()
  /// Said when there is nothing to show for a while.
  private var loading: NSTextField?
  func showLoading() {
    guard !ready, loading == nil else { return }
    let words = NSTextField(labelWithString: L("Loading the session…", "正在载入会话…"))
    words.font = .ui(ofSize: 13)
    words.textColor = Theme.muted
    words.sizeToFit()
    words.frame.origin = NSPoint(x: ((bounds.width - words.frame.width) / 2).rounded(), y: ((bounds.height - words.frame.height) / 2).rounded())
    words.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
    addSubview(words)
    loading = words
  }
  func endLoading() { loading?.removeFromSuperview(); loading = nil }
  var focused = true { didSet { shade.isHidden = focused; shade.fill = layer?.backgroundColor == Theme.terminal.cgColor ? Shade.dark : Shade.veil } }
  /// What gets the keyboard when this pane does.
  var focusTarget: NSView? { nil }

  init(_ id: String) {
    self.id = id
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = Theme.terminal.cgColor
    shade.isHidden = true
    addSubview(shade)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override func layout() { super.layout(); shade.frame = bounds; layoutFind() }
  func close() { removeFromSuperview() }

  // MARK: Find

  private(set) var finder: FindBar?
  func find(_ text: String) {}
  func findNext(_ step: Int) {}
  func findEnded() {}

  func showFind() {
    if finder == nil {
      let bar = FindBar(search: { [weak self] in self?.find($0) }, step: { [weak self] in self?.findNext($0) }, end: { [weak self] in self?.hideFind() })
      finder = bar
      addSubview(bar)
      layoutFind()
    }
    window?.makeFirstResponder(finder?.field)
    finder?.field.selectText(nil)
  }
  func hideFind() {
    guard let bar = finder else { return }
    let focused = (window?.firstResponder as? NSText)?.delegate === bar.field
    finder = nil
    bar.removeFromSuperview()
    findEnded()
    if focused { window?.makeFirstResponder(focusTarget) }
  }
  var findTop: CGFloat { 8 }
  func layoutFind() {
    let size = FindBar.size
    finder?.frame = NSRect(x: max(4, bounds.width - size.width - 12), y: findTop, width: size.width, height: size.height)
  }

  /// Dims an unfocused pane; clicks go through it.
  private final class Shade: Surface {
    static let dark = NSColor.black.withAlphaComponent(0.22)
    /// Black on a white page would be dirt.
    static let veil = NSColor(name: nil) { $0.isDark ? dark : NSColor.white.withAlphaComponent(0.45) }
    init() { super.init(Self.dark) }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}

/// In place of a terminal on a computer that this app does not know, or not yet.
final class MissingPane: Pane {
  private let words = NSTextField(wrappingLabelWithString: "")
  private let button: IconButton
  init(_ id: String, _ text: String, open: @escaping () -> Void) {
    button = IconButton("monitor", L("Computers", "远程电脑"), title: L("Computers", "远程电脑")) { open() }
    super.init(id)
    ready = true
    layer?.backgroundColor = nil
    words.stringValue = text
    words.font = .ui(ofSize: 14)
    words.textColor = Theme.muted
    words.alignment = .center
    [words, button].forEach { addSubview($0, positioned: .below, relativeTo: subviews.first) }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override func layout() {
    super.layout()
    let width = min(420, bounds.width - 32), height = words.sizeThatFits(NSSize(width: width, height: 200)).height, top = (bounds.height / 2 - height).rounded()
    words.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: top, width: width, height: height)
    button.frame = NSRect(x: ((bounds.width - button.wantedWidth) / 2).rounded(), y: top + height + 12, width: button.wantedWidth, height: 28)
  }
}

/// One session on screen: its terminal or conversation, plus a bar when it needs a decision.
final class SessionPane: Pane {
  let runtime: String?
  private(set) var terminal: TerminalView?
  private(set) var chat: ChatView?
  private let bar = Surface(Theme.popover, line: Theme.borderStrong, radius: 9)
  private let message = NSTextField(labelWithString: "")
  private lazy var button = IconButton(nil, "", font: .ui(ofSize: 12, weight: .medium), radius: 6, tint: Theme.accent) { [weak self] in self?.action?() }
  private var action: (() -> Void)?, noted = false
  override var focusTarget: NSView? { terminal ?? chat.flatMap { $0.composer.isHidden ? nil : $0.composer.field } }

  /// The computer that a remote terminal runs on.
  private let host: String?

  init(_ session: Session, app: AppModel, onFocus: @escaping () -> Void) {
    runtime = session.nativeSession?.runtimeId
    host = nil
    super.init(session.id)
    if session.kind == .pty {
      let view = TerminalView(session: session.id, fontSize: Float(app.preferences.values.terminalFontSize)) { TerminalStream(session: session.id, endpoint: app.endpoint, handlers: $0) }
      view.attachments = app.attachments(session.id)
      show(view, app, onFocus)
    } else {
      let view = ChatView(session, app: app)
      chat = view
      layer?.backgroundColor = nil
      addSubview(view, positioned: .below, relativeTo: subviews.first)
      view.onFocus = onFocus
      view.onReady = { [weak self] in self?.becomeReady() }
      view.onFind = { [weak self] total, at, more, busy in
        self?.finder?.show(busy ? L("Searching…", "查找中…") : total == 0 ? L("Not found", "没有结果") : "\((at ?? 0) + 1) / \(total)\(more ? "+" : "")")
      }
    }
    addBar()
  }

  init(remote id: String, session: String, on host: String, _ link: RemoteLink, app: AppModel, onFocus: @escaping () -> Void) {
    runtime = nil
    self.host = host
    super.init(id)
    show(TerminalView(session: id, remote: true, fontSize: Float(app.preferences.values.terminalFontSize)) { RemoteTerminal(session: session, link: link, handlers: $0) }, app, onFocus)
    addBar()
    show(TerminalStatus(), app)
  }

  private func show(_ view: TerminalView, _ app: AppModel, _ onFocus: @escaping () -> Void) {
    terminal = view
    addSubview(view, positioned: .below, relativeTo: subviews.first)
    view.onFocus = onFocus
    view.preferences = app.preferences
    view.onSearch = { [weak self] total, selected in
      self?.finder?.show(total == 0 ? L("Not found", "没有结果") : selected.map { "\($0 + 1) / \(total)" } ?? "\(total)")
    }
    view.onStatus = { [weak self] in self?.show($0, app) }
  }

  private func addBar() {
    message.lineBreakMode = .byTruncatingTail
    message.font = .ui(ofSize: 12)
    message.textColor = Theme.text
    bar.addSubview(message)
    bar.addSubview(button)
    bar.isHidden = true
    addSubview(bar)
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  override func layout() {
    super.layout()
    terminal?.frame = bounds
    chat?.frame = bounds
    // Beside the text, never over the line being typed; a note without a
    // button stays out of the way at the bottom.
    let action = button.isHidden ? 0 : button.wantedWidth
    let text = min(ceil(message.intrinsicContentSize.width) + 4, max(40, bounds.width - 44 - action))
    let width = text + 20 + (action > 0 ? action + 4 : 0)
    bar.frame = NSRect(x: bounds.width - width - 12, y: button.isHidden ? bounds.height - 42 : 10, width: width, height: 32)
    message.frame = NSRect(x: 10, y: 8, width: text, height: 16)
    button.frame = NSRect(x: width - action - 4, y: 4, width: action, height: 24)
  }

  private func show(_ status: TerminalStatus, _ app: AppModel) {
    if CommandLine.arguments.count > 0, ProcessInfo.processInfo.environment["PROSPERO_ATTACH"] != nil { print("[status]", status) }
    var text: String?, title: String?
    switch status.phase {
    case .connecting: if let host { text = L("Connecting to \(app.remotes.host(host)?.name ?? "…")…", "正在连接 \(app.remotes.host(host)?.name ?? "")…") }
    case .live:
      if !ready {
        // One more refresh gives Ghostty time to draw what just arrived.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.034) { [weak self] in self?.becomeReady() }
      }
      if status.truncated, !noted {
        noted = true
        text = L("The oldest output of this terminal is no longer kept.", "更早的终端历史已被裁剪，从保留的部分开始显示。")
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in if let self, let terminal { show(terminal.status, app) } }
      }
      if status.phoneSizing, !status.observing {
        text = L("Sized for iPhone", "终端正适配手机尺寸")
        title = L("Fit to Mac", "恢复 Mac 尺寸")
        action = { [weak self] in self?.terminal?.takeControl() }
      } else if status.observing, status.unclaimed {
        text = L("You released this terminal. Any device can use it.", "已释放控制，其他设备可以使用这个终端。")
        title = L("Request Control", "请求控制")
        action = { [weak self] in self?.terminal?.requestControl() }
      } else if status.observing {
        text = status.refused ? L("The other device keeps this terminal.", "另一台设备仍在使用这个终端。") : L("Another device is using this terminal.", "另一台设备正在使用这个终端。")
        title = L("Take Control", "接管")
        action = { [weak self] in self?.terminal?.takeControl() }
      }
    case .reconnecting: text = L("Reconnecting…", "正在重新连接…"); if host != nil { becomeReady() }
    case .exited(let code):
      text = code.map { L("The process ended with code \($0).", "进程已结束，退出码 \($0)。") } ?? L("The process ended.", "进程已结束。")
      // The daemon does not keep the command of a custom session.
      if host == nil, app.store.sessions[id]?.agent != .custom { title = L("Resume", "恢复") }
      action = { [weak self] in if let self, let session = app.store.sessions[self.id] { app.setArchived(session, false) } }
      becomeReady()
    case .failed(let reason):
      text = reason
      if let host, reason.isEmpty {
        text = app.remotes.describe(host)
        title = L("Try Again", "重试")
        action = { Task { try? await app.remotes.connect(host) } }
      } else if let host, reason == RemoteTerminal.silent {
        text = L("The other computer is connected but did not send this terminal.", "远程电脑已连接，但没有发来这个终端的内容。")
        title = L("Try Again", "重试")
        action = { app.remotes.disconnect(host); Task { try? await app.remotes.connect(host) } }
      }
      becomeReady()
    }
    message.stringValue = text ?? ""
    button.label = title ?? ""
    button.setAccessibilityLabel(title ?? "")
    button.toolTip = title
    button.isHidden = title == nil
    bar.isHidden = text == nil
    needsLayout = true
  }

  func becomeReady() {
    guard !ready else { return }
    ready = true
    endLoading()
    onReady?()
  }

  override func close() { terminal?.close(); chat?.close(); super.close() }

  override func find(_ text: String) { terminal?.search(text); chat?.find(text) }
  override func findNext(_ step: Int) { terminal?.searchNext(step); chat?.findNext(step) }
  override func findEnded() { terminal?.endSearch(); chat?.endFind() }
}

/// Lays out the current tab. Terminals of other tabs stay attached but hidden,
/// so returning to one shows its last frame at once.
final class PaneHost: NSView {
  private let model: WindowModel
  private var panes: [String: Pane] = [:]
  /// Least recently shown first.
  private var recent: [String] = []
  private var visible: [String] = []
  private var dividers: [Divider] = []
  private var switching = 0
  private static let retained = 16

  init(_ model: WindowModel) {
    self.model = model
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 12
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }

  var focusedView: NSView? { model.current.flatMap { panes[$0]?.focusTarget } }
  var currentPane: Pane? { model.current.flatMap { panes[$0] } }
  var browserPane: BrowserPane? { model.current.flatMap { panes[$0] as? BrowserPane } }

  func terminal(_ id: String) -> TerminalView? { (panes[id] as? SessionPane)?.terminal }
  func setFont(_ size: Double) { for case let pane as SessionPane in panes.values { pane.terminal?.setFont(size) } }

  func update() {
    let store = model.app.store, pages = model.app.browser.pages, tab = model.tab
    let wanted = tab?.tree.sessions.filter { store.sessions[$0] != nil || pages[$0] != nil || SwarmSummary.parse($0) != nil || model.app.bots.pane($0) != nil || RemoteSession.parse($0) != nil } ?? []
    // A resumed session has a new process, and needs a new terminal.
    for case (let id, let pane as SessionPane) in panes where store.loaded {
      if let session = store.sessions[id], session.nativeSession?.runtimeId != pane.runtime { drop(id) }
    }
    for (id, pane) in panes where pane is MissingPane && RemoteSession.parse(id).flatMap({ model.app.remotes.host($0.host) }) != nil { drop(id) }
    for id in wanted where panes[id] == nil {
      let focus: () -> Void = { [weak self] in self?.model.focus(id) }
      let pane: Pane
      if let page = pages[id] { let view = BrowserPane(page, onFocus: focus); view.onClose = { [model] in model.close(id) }; pane = view }
      else if let swarm = SwarmSummary.parse(id) { pane = SwarmPane(model.app.swarms.room(swarm), model: model, onFocus: focus) }
      else if let bot = model.app.bots.pane(id) { pane = BotPane(model.app.bots.room(bot.id), model: model, onFocus: focus) }
      else if let session = store.sessions[id] { pane = SessionPane(session, app: model.app, onFocus: focus) }
      else if let place = RemoteSession.parse(id), let link = model.app.remotes.link(place.host) { pane = SessionPane(remote: id, session: place.session, on: place.host, link, app: model.app, onFocus: focus) }
      else if RemoteSession.parse(id) != nil {
        let problem = model.app.remotes.problem
        pane = MissingPane(id, problem.map { L("The list of paired computers could not be read: ", "无法读取已配对的电脑：") + $0 } ?? L("The computer of this terminal is not paired any more.", "这个终端所在的电脑已不在配对列表里。")) { [model] in model.show(.computers) }
      } else { continue }
      pane.onReady = { [weak self] in self?.finishSwitch() }
      pane.isHidden = true
      panes[id] = pane
      addSubview(pane, positioned: .below, relativeTo: subviews.first)
    }
    let open = model.layout.sessions
    for id in panes.keys where !open.contains(id) { drop(id) }
    recent = recent.filter { panes[$0] != nil && !wanted.contains($0) } + wanted.filter { panes[$0] != nil }
    while recent.count > max(Self.retained, wanted.count) { drop(recent[0]) }

    let changed = visible != wanted
    visible = wanted
    place()
    for id in wanted {
      guard let pane = panes[id] else { continue }
      pane.focused = wanted.count < 2 || id == tab?.focused
      if pane.isHidden { pane.isHidden = false }
      if let terminal = (pane as? SessionPane)?.terminal, !terminal.isOpen {
        // It attaches in its own size, not in the one it was made with.
        pane.layoutSubtreeIfNeeded()
        terminal.open()
      }
    }
    if changed {
      switching += 1
      let token = switching
      finishSwitch()
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in if let self, switching == token { finishSwitch(force: true); visible.forEach { self.panes[$0]?.showLoading() } } }
    }
    takeFocus()
  }

  /// Hides the previous tab once every new pane has something to show.
  private func finishSwitch(force: Bool = false) {
    guard force || visible.allSatisfy({ panes[$0]?.ready != false }) else { return }
    for (id, pane) in panes where !visible.contains(id) && !pane.isHidden { pane.isHidden = true }
  }

  /// Gives the keyboard to the focused pane, unless a dialog or field has it.
  func chat(_ id: String) -> ChatView? { (panes[id] as? SessionPane)?.chat }

  func takeFocus() {
    // A page covers the panes.
    guard model.page == nil else { return }
    guard let window, let view = focusedView, window.firstResponder !== view, window.attachedSheet == nil else { taken = model.current; return }
    // So do the tools: a file being edited keeps the keyboard until another pane is chosen.
    let inTools = (window.firstResponder as? NSView)?.enclosing(ToolsPanel.self) != nil
    if inTools, taken == model.current { return }
    taken = model.current
    if !inTools, let text = window.firstResponder as? NSText {
      // An address field gives way only when another pane was chosen.
      guard let owner = text.delegate as? NSView, let pane = panes.values.first(where: { owner.isDescendant(of: $0) }), pane.id != model.current else { return }
    }
    window.makeFirstResponder(view)
  }

  private var taken: String?

  private func drop(_ id: String) {
    panes.removeValue(forKey: id)?.close()
    recent.removeAll { $0 == id }
  }

  func closeAll() { panes.keys.forEach(drop) }

  override func layout() { super.layout(); place() }
  /// The panes have their final size while the space for them still changes:
  /// what is seen of them grows or shrinks with it, round at its corners, and
  /// a terminal that is not that wide yet, or no longer, goes on in its colour.
  private let apron = CALayer()
  func reveal(from old: ClosedRange<CGFloat>, start: Double, time: Double, _ left: [CGFloat]) {
    guard let layer else { return }
    let seen = CALayer(), now = bounds
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    seen.backgroundColor = .black
    seen.cornerRadius = layer.cornerRadius
    seen.cornerCurve = .continuous
    seen.frame = now
    let last = panes.values.filter { !$0.isHidden && $0.superview === self }.max { $0.frame.maxX < $1.frame.maxX } as? SessionPane
    apron.backgroundColor = last?.terminal == nil ? nil : last?.layer?.backgroundColor
    apron.zPosition = -1
    apron.frame = CGRect(x: min(0, old.lowerBound), y: 0, width: max(now.width, old.upperBound) - min(0, old.lowerBound), height: now.height)
    layer.addSublayer(apron)
    layer.masksToBounds = false
    layer.mask = seen
    for (key, off) in [("position.x", (old.lowerBound + old.upperBound) / 2 - now.midX), ("bounds.size.width", old.upperBound - old.lowerBound - now.width)] {
      let move = CAKeyframeAnimation(keyPath: key)
      move.values = left.map { off * $0 }
      move.isAdditive = true
      move.duration = time
      move.beginTime = layer.convertTime(start, from: nil)
      move.fillMode = .both
      seen.add(move, forKey: key)
    }
    CATransaction.commit()
  }
  func settle() {
    guard layer?.mask != nil else { return }
    layer?.mask = nil
    layer?.masksToBounds = true
    apron.removeFromSuperlayer()
  }
  var movers: [(view: NSView, anchor: CGFloat)] {
    panes.values.filter { !$0.isHidden && $0.superview === self }.map { pane in
      let session = pane as? SessionPane
      return (pane, session?.chat.map { pane.frame.minX + $0.column.x } ?? (session?.terminal != nil ? pane.frame.minX : pane.frame.midX))
    }
      + dividers.map { ($0, $0.frame.minX) }
  }

  private func place() {
    guard bounds.width > 0, let tab = model.tab else {
      dividers.forEach { $0.removeFromSuperview() }
      dividers = []
      return
    }
    var used = 0
    func divide(_ tree: PaneTree, _ rect: NSRect, _ path: [Bool]) {
      switch tree {
      case .leaf(let id):
        if let pane = panes[id], pane.frame != rect { pane.frame = rect }
      case .split(var axis, let ratio, let first, let second):
        // Side by side they would be too narrow to read.
        if bounds.width < 900 { axis = .vertical }
        let along = axis == .horizontal ? rect.width : rect.height
        let point = ((along - 1) * ratio).rounded()
        let (a, rest) = rect.divided(atDistance: point, from: axis == .horizontal ? .minXEdge : .minYEdge)
        let (line, b) = rest.divided(atDistance: 1, from: axis == .horizontal ? .minXEdge : .minYEdge)
        if used == dividers.count { dividers.append(Divider()) }
        let divider = dividers[used]
        used += 1
        divider.place(line, axis: axis, ratio: ratio, area: rect) { [weak self] in self?.model.setRatio($0, at: path) }
        if divider.superview == nil || subviews.last !== divider { addSubview(divider) }
        divide(first, a, path + [false])
        divide(second, b, path + [true])
      }
    }
    divide(tab.tree, bounds, [])
    while dividers.count > used { dividers.removeLast().removeFromSuperview() }
  }
}

/// The line between two panes, with a wider area to grab.
private final class Divider: Grip {
  private var area = NSRect.zero, ratio = 0.5
  init() {
    super.init(L("Resize the panes", "调整分屏大小"))
    toolTip = nil
    stride = 0.05
    spot = { [unowned self] in CGFloat(self.ratio) }
    range = { 0.25...0.75 }
    read = { [unowned self] point in
      guard let superview else { return CGFloat(self.ratio) }
      let point = superview.convert(point, from: nil)
      return upright ? (point.x - area.minX) / area.width : (point.y - area.minY) / area.height
    }
    restore = { [unowned self] in move(0.5) }
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  func place(_ line: NSRect, axis: PaneTree.Axis, ratio: Double, area: NSRect, change: @escaping (Double) -> Void) {
    self.area = area; self.ratio = ratio; upright = axis == .horizontal
    move = { change(Double($0)) }
    let next = upright ? line.insetBy(dx: -3, dy: 0) : line.insetBy(dx: 0, dy: -3)
    if frame != next { frame = next; window?.invalidateCursorRects(for: self) }
  }
  override func draw(_ rect: NSRect) {
    NSColor.white.withAlphaComponent(0.13).setFill()
    (upright ? NSRect(x: 3, y: 0, width: 1, height: bounds.height) : NSRect(x: 0, y: 3, width: bounds.width, height: 1)).fill()
  }
}
