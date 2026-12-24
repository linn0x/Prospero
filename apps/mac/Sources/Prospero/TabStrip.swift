import AppKit
import ProsperoKit

/// The tabs of the current project, in the title bar.
final class TabStrip: NSView {
  private let model: WindowModel
  private let scroll = SidewaysScroll()
  private let escape = DragEscape()
  /// Every tab by name, when they do not fit.
  private lazy var all = IconButton("chevron-down", L("All tabs", "全部标签"), size: 14) { [weak self] in self?.showAll() }
  private let strip = NSView()
  /// Lies under the tab in front and slides to the next one.
  private let lens = Glass.capsule(28)
  private var lensed: UUID?
  private var items: [UUID: TabItem] = [:]
  private var order: [UUID] = []
  private var dragging: (id: UUID, offset: CGFloat)?
  private var widths: [UUID: CGFloat] = [:]

  init(_ model: WindowModel) {
    self.model = model
    super.init(frame: .zero)
    scroll.documentView = strip
    if let lens { strip.addSubview(lens); lens.isHidden = true }
    scroll.drawsBackground = false
    scroll.automaticallyAdjustsContentInsets = false
    scroll.horizontalScrollElasticity = .none
    scroll.verticalScrollElasticity = .none
    scroll.hasHorizontalScroller = false
    all.isHidden = true
    [scroll, all].forEach(addSubview)
    setAccessibilityRole(.tabGroup)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { true }

  func update() {
    let group = model.layout.group, app = model.app
    let sessions = app.store.sessions, unread = app.preferences.values.unreadSessions
    var counts: [String: Int] = [:], names: [UUID: String] = [:]
    for tab in group.tabs {
      let name = app.name(tab.focused) ?? "…"
      counts[name, default: 0] += 1
      names[tab.id] = counts[name]! > 1 ? "\(name) \(counts[name]!)" : name
    }
    for tab in group.tabs {
      let item = items[tab.id] ?? {
        let new = TabItem(tab.id)
        items[tab.id] = new
        strip.addSubview(new)
        new.onSelect = { [weak self] in self?.model.select(tab.id) }
        new.onClose = { [weak self] in if let self, let tab = self.model.layout.group.tabs.first(where: { $0.id == new.tabID }) { self.model.closeTab(tab) } }
        new.menuFor = { [weak self] in self?.menu(tab.id) }
        new.onDrag = { [weak self] in self?.drag(tab.id, $0, ended: $1) }
        return new
      }()
      let marks = tab.tree.sessions.compactMap { id in sessions[id].map { Mark($0, unread: unread.contains(id)) } ?? app.bots.pane(id).map(app.bots.mark) }
      let mark = Mark.order.first(where: marks.contains) ?? .none
      let team = app.swarms.pane(tab.focused).flatMap { $0.isActive && $0.workingCount > 0 ? "\($0.workingCount)/\($0.memberCount)" : nil }
      let icon = sessions[tab.focused].map { Icon.agent($0.agent.rawValue) } ?? (SwarmSummary.parse(tab.focused) == nil ? nil : Icon.image("users", 15)) ?? app.bots.pane(tab.focused).map { Icon.sign($0.avatar) } ?? (RemoteSession.parse(tab.focused) == nil ? nil : Icon.image("square-terminal", 15)) ?? Icon.image("globe", 15)
      item.show([names[tab.id], team].compactMap { $0 }.joined(separator: "  "), icon: icon, panes: tab.tree.sessions.count, mark: mark, selected: tab.id == group.selected, alone: group.tabs.count == 1)
      item.toolTip = tab.tree.sessions.map(about).joined(separator: "\n\n")
    }
    let ids = group.tabs.map(\.id)
    for (id, item) in items where !ids.contains(id) { item.removeFromSuperview(); items[id] = nil }
    let selected = group.selected
    order = ids
    needsLayout = true
    layoutSubtreeIfNeeded()
    if let selected, let item = items[selected] { strip.scrollToVisible(item.frame) }
  }

  private static let gap: CGFloat = 3

  /// Tabs are as wide as their names. When they do not fit they first shrink
  /// together, then scroll.
  override func layout() {
    super.layout()
    let whole = max(0, bounds.width), gaps = Self.gap * CGFloat(max(0, order.count - 1))
    let natural = order.map { items[$0]?.wantedWidth ?? 0 }, sum = natural.reduce(0, +)
    let least = natural.reduce(gaps) { $0 + min($1, 84) }
    all.isHidden = least <= whole
    let room = all.isHidden ? whole : max(0, whole - 30)
    all.frame = NSRect(x: whole - 28, y: (bounds.height - 26) / 2, width: 28, height: 26)
    let scale = sum > 0 ? min(1, (room - gaps) / sum) : 1
    for (id, width) in zip(order, natural) { widths[id] = scale < 1 ? max(min(width, 84), (width * scale).rounded(.down)) : width }
    let total = order.reduce(gaps) { $0 + (widths[$1] ?? 0) }
    scroll.frame = NSRect(x: 0, y: 0, width: min(total, room), height: bounds.height)
    strip.frame = NSRect(x: 0, y: 0, width: total, height: bounds.height)
    place { $0.frame = $1 }
    placeLens()
  }

  private func placeLens() {
    guard let lens else { return }
    let selected = model.layout.group.selected, item = selected.flatMap { items[$0] }
    let slides = lensed != nil && lensed != selected && item != nil && !lens.isHidden && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    lensed = selected
    // One tab alone is only a title.
    lens.isHidden = item == nil || order.count < 2
    guard let item, lens.frame != item.frame else { return }
    if slides { NSAnimationContext.runAnimationGroup { $0.duration = 0.16; $0.timingFunction = .init(name: .easeOut); lens.animator().frame = item.frame } }
    else { lens.frame = item.frame }
  }

  private func place(_ set: (TabItem, NSRect) -> Void) {
    var x: CGFloat = 0
    for id in order {
      let width = widths[id] ?? 0
      if dragging?.id != id, let item = items[id] { set(item, NSRect(x: x, y: (bounds.height - 28) / 2, width: width, height: 28)) }
      x += width + Self.gap
    }
  }

  /// What a pane without a heading does not say itself.
  private func about(_ id: String) -> String {
    let name = model.app.name(id) ?? "…"
    guard let session = model.app.store.sessions[id] else { return name }
    let kind = session.kind == .structured ? L("Chat", "对话") : session.agent == .shell ? "Shell" : "TUI"
    return [name, DetailsView.word(session.isArchived ? "exited" : session.status.rawValue) + " · " + (session.workspace as NSString).abbreviatingWithTildeInPath,
      [Session.agentNames[session.agent.rawValue] ?? session.agent.rawValue, kind, session.model].compactMap { $0 }.joined(separator: " · ")].joined(separator: "\n")
  }
  private func showAll() {
    let menu = NSMenu()
    for tab in model.layout.group.tabs {
      let item = ActionItem(model.app.name(tab.focused) ?? "…") { [model] in model.select(tab.id) }
      item.state = tab.id == model.layout.group.selected ? .on : .off
      menu.addItem(item)
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: all.bounds.maxY + 4), in: all)
  }
  private func menu(_ id: UUID) -> NSMenu? {
    guard let tab = model.layout.group.tabs.first(where: { $0.id == id }) else { return nil }
    let menu = NSMenu(), app = model.app
    if let session = app.store.sessions[tab.focused] {
      let pinned = app.preferences.values.pinnedSessions.contains(session.id)
      menu.addItem(ActionItem(pinned ? L("Unpin", "取消置顶") : L("Pin", "置顶"), icon: pinned ? "pin-off" : "pin") { app.togglePin(session: session.id) })
      menu.addItem(ActionItem(L("Rename…", "编辑名称"), icon: "pencil") { [weak self] in app.rename(session, in: self?.window) })
      menu.addItem(.separator())
    }
    menu.addItem(ActionItem(L("Close Tab", "关闭标签"), icon: "x") { [model] in model.closeTab(tab) })
    menu.addItem(ActionItem(L("Close Other Tabs", "关闭其他标签"), enabled: order.count > 1) { [model] in model.closeOthers(id) })
    return menu
  }

  private func drag(_ id: UUID, _ event: NSEvent, ended: Bool) {
    guard let item = items[id], let index = order.firstIndex(of: id) else { return }
    let x = strip.convert(event.locationInWindow, from: nil).x
    if ended {
      escape.stop()
      if dragging == nil { return }
      dragging = nil
      needsLayout = true
      model.move(id, to: index)
      return
    }
    if dragging == nil {
      dragging = (id, x - item.frame.minX)
      item.layer?.zPosition = 1
      escape.start { [weak self, weak item] in
        guard let self else { return }
        item?.giveUp()
        escape.stop()
        dragging = nil
        order = model.layout.group.tabs.map(\.id)
        needsLayout = true
      }
    }
    guard let dragging else { return }
    item.frame.origin.x = min(max(0, x - dragging.offset), strip.bounds.width - item.frame.width)
    if model.layout.group.selected == id { lens?.frame = item.frame }
    // It belongs before the first tab whose middle it has not passed.
    var target = 0, edge: CGFloat = 0
    for other in order where other != id {
      let width = widths[other] ?? 0
      if item.frame.midX > edge + (width + item.frame.width) / 2 { target += 1 }
      edge += width + Self.gap
    }
    if target != index {
      order.remove(at: index)
      order.insert(id, at: target)
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.12
        place { $0.animator().frame = $1 }
      }
    }
    strip.scrollToVisible(item.frame)
  }
}

final class TabItem: NSView {
  let tabID: UUID
  var onSelect: (() -> Void)?
  var onClose: (() -> Void)?
  var onDrag: ((NSEvent, Bool) -> Void)?
  var menuFor: (() -> NSMenu?)?
  override func menu(for event: NSEvent) -> NSMenu? { menuFor?() }
  /// The rest of this drag is ignored.
  func giveUp() { start = nil; moved = false; layer?.zPosition = 0 }
  private let title = NSTextField(labelWithString: "")
  private let dot = StatusDot()
  private var icon: NSImage?
  private lazy var close = IconButton("x", L("Close Tab", "关闭标签"), size: 12, radius: 5) { [weak self] in self?.onClose?() }
  private var selected = false, alone = false
  private var hovering = false { didSet { refresh() } }
  private var start: NSPoint?
  private var moved = false

  init(_ id: UUID) {
    tabID = id
    super.init(frame: .zero)
    wantsLayer = true
    title.font = .ui(ofSize: 12)
    title.lineBreakMode = .byTruncatingTail
    [title, dot, close].forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.radioButton)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func accessibilityPerformPress() -> Bool { onSelect?(); return true }

  func show(_ name: String, icon: NSImage, panes: Int, mark: Mark, selected: Bool, alone: Bool) {
    self.alone = alone
    title.stringValue = panes > 1 ? "\(name)  ⊞\(panes)" : name
    self.icon = icon
    dot.show(mark, breathes: selected)
    self.selected = selected
    title.font = .ui(ofSize: 12, weight: selected ? .medium : .regular)
    setAccessibilityLabel([name, mark.spoken].filter { !$0.isEmpty }.joined(separator: ", "))
    setAccessibilityValue(selected)
    refresh()
    needsLayout = true
  }

  /// 10 + icon 15 + 6 + name + 12, and 13 for a dot
  var wantedWidth: CGFloat { min(196, ceil(title.intrinsicContentSize.width) + (dot.isHidden ? 45 : 58)) }

  private func refresh() {
    title.textColor = selected || hovering ? Theme.text : Theme.muted
    // It takes the place of the icon under the pointer. Who does not point can still press that of the tab in front.
    close.isHidden = !(selected && !alone || hovering)
    close.alphaValue = hovering ? 1 : 0
    needsDisplay = true
  }

  override func draw(_ rect: NSRect) {
    if selected {
      // Glass lies under it.
      if !Theme.glass, !alone {
      let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5)
      Theme.raised.setFill()
      path.fill()
      Theme.borderStrong.withAlphaComponent(0.72).setStroke()
      path.stroke()
      }
    } else if hovering, !alone {
      Theme.hover.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: Theme.glass ? 14 : 7, yRadius: Theme.glass ? 14 : 7).fill()
    }
    if !hovering { icon?.drawTemplate(in: NSRect(x: 10, y: 6.5, width: 15, height: 15), selected ? Theme.text : Theme.muted) }
  }

  override func layout() {
    super.layout()
    let height = title.intrinsicContentSize.height, tight = bounds.width < wantedWidth, end = bounds.width - (dot.isHidden ? tight ? 6 : 12 : 25)
    title.frame = NSRect(x: 29, y: ((bounds.height - height) / 2).rounded(), width: max(0, end - 29 + 2), height: height)
    dot.frame = NSRect(x: bounds.width - 19, y: bounds.midY - 3.5, width: 7, height: 7)
    close.frame = NSRect(x: 8.5, y: bounds.midY - 9, width: 18, height: 18)
  }

  /// What is not seen is not pressed: the pointer may be here before the tab knows, as when the window comes to the front.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === close && !hovering ? self : hit
  }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }
  override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { onClose?() } }
  override func mouseDown(with event: NSEvent) { start = event.locationInWindow; moved = false; onSelect?() }
  override func mouseDragged(with event: NSEvent) {
    guard let start else { return }
    if !moved, abs(event.locationInWindow.x - start.x) < 6 { return }
    moved = true
    onDrag?(event, false)
  }
  override func mouseUp(with event: NSEvent) {
    if moved { onDrag?(event, true) }
    layer?.zPosition = 0
    start = nil
  }
}

/// What can be done with the session in front, at the right of the tabs.
final class Toolbar: NSView {
  private let model: WindowModel
  private lazy var stop = IconButton("square", L("Stop the current turn", "停止当前轮次"), size: 14) { [model] in
    if let session = model.session { model.app.interrupt(session) }
  }
  private lazy var tools = IconButton("panel-right", L("Tools: files, search and git", "工具：文件、搜索与 Git"), size: 14) { [model] in model.toggleTools() }
  private lazy var more = IconButton("ellipsis", L("Session actions", "会话操作"), size: 15) { [weak self] in self?.showMenu() }
  private var controller: WindowController? { window?.windowController as? WindowController }

  init(_ model: WindowModel) {
    self.model = model
    super.init(frame: .zero)
    if let back { addSubview(back) }
    [stop, tools, more].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }

  private let back = Glass.capsule(30)
  private var shown: [IconButton] { [stop, tools, more].filter { !$0.isHidden } }
  var wantedWidth: CGFloat { CGFloat(shown.count) * 30 - 2 + (back == nil ? 0 : 8) }

  func update() {
    let active: [SessionStatus] = [.running, .starting, .waitingInput, .waitingPermission]
    // Only a shell at its prompt has nothing to stop. Silence says nothing of other programs.
    stop.isHidden = !(model.session.map { active.contains($0.status) && !$0.isArchived && ($0.agent != .shell || $0.busySince != nil) } ?? false)
    tools.isHidden = model.root == nil
    tools.chosen = model.showsTools
    needsLayout = true
  }

  override func layout() {
    super.layout()
    back?.frame = NSRect(x: 0, y: (bounds.height - 30) / 2, width: bounds.width, height: 30)
    var x: CGFloat = back == nil ? 0 : 4
    for button in shown {
      let width: CGFloat = 28
      button.frame = NSRect(x: x, y: (bounds.height - 26) / 2, width: width, height: 26)
      x += width + 2
    }
  }

  private func showMenu() {
    let menu = NSMenu()
    if let session = model.session {
      let kind = session.kind == .structured ? "Chat" : session.agent == .shell ? "Shell" : "TUI"
      let place = (session.workspace as NSString).abbreviatingWithTildeInPath
      menu.addItem(.sectionHeader(title: [place, session.agent.rawValue, kind, session.model].compactMap { $0 }.joined(separator: " · ")))
    }
    if model.layout.tab != nil {
    menu.addItem(ActionItem(L("Split Right", "向右分屏"), icon: "columns-2") { [model] in model.split(.right) })
    menu.addItem(ActionItem(L("Split Down", "向下分屏"), icon: "rows-2") { [model] in model.split(.down) })
    if model.isSplit { menu.addItem(ActionItem(L("Move to Its Own Tab", "移到单独的标签页"), icon: "external-link") { [model] in model.detach() }) }
    menu.addItem(ActionItem(L("Find…", "查找…"), icon: "search") { [weak self] in self?.controller?.find(nil) })
    }
    menu.addItem(ActionItem(L("Built-in Browser", "内置浏览器"), icon: "globe") { [weak self] in self?.controller?.newBrowser(nil) })
    menu.addItem(ActionItem(L("Focus Mode", "专注模式"), icon: "maximize-2") { [model] in model.focusMode.toggle() })
    if let session = model.session {
      let app = model.app
      let others = app.sorted(app.store.sessions.values.filter { model.canPlace($0.id) && !app.isInner($0) }).prefix(20)
      if !others.isEmpty {
        let item = NSMenuItem(title: L("Split With", "与其他会话分屏"), action: nil, keyEquivalent: ""), list = NSMenu()
        item.image = Icon.image("columns-2", 15)
        for other in others { list.addItem(ActionItem(other.label) { [model] in model.place(other.id, .right) }) }
        item.submenu = list
        menu.addItem(item)
      }
      menu.addItem(.separator())
      menu.addItem(ActionItem(L("Open in Terminal", "在外部终端打开"), icon: "terminal") { app.openInTerminal(session.workspace) })
      menu.addItem(ActionItem(L("Reveal in Finder", "在访达中显示"), icon: "folder-open") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.workspace) })
      menu.addItem(ActionItem(L("Rename…", "编辑名称"), icon: "pencil") { [weak self] in app.rename(session, in: self?.window) })
      if session.kind == .pty, let models = app.modelMenu(session, { error in if let error { app.perform(L("Could not change the model", "无法切换模型")) { _ in throw error } } }) {
        let item = NSMenuItem(title: L("Change Model (Restarts the Terminal)", "切换模型（会重启终端）"), action: nil, keyEquivalent: "")
        item.image = Icon.image("boxes", 15)
        item.submenu = models
        menu.addItem(item)
      }
      if let terminal = controller?.terminal(session.id) {
        let control = terminal.controlItems()
        menu.addItem(TerminalView.mouseItem(app.preferences))
        control.forEach(menu.addItem)
      }
      if !(session.isArchived && session.agent == .custom) {
        menu.addItem(ActionItem(session.isArchived ? L("Resume Session", "恢复会话") : L("Archive Session", "归档会话"), icon: session.isArchived ? "archive-restore" : "archive", enabled: !app.busy.contains(session.id)) { app.setArchived(session, !session.isArchived) })
      }
    }
    menu.popUp(positioning: nil, at: NSPoint(x: more.frame.maxX - menu.size.width, y: bounds.maxY + 4), in: self)
  }
}
