import AppKit
import ProsperoKit

/// The tabs of the current project, in the title bar.
final class TabStrip: NSView {
  private let model: WindowModel
  private let scroll = NSScrollView()
  private let strip = NSView()
  private var items: [UUID: TabItem] = [:]
  private var order: [UUID] = []
  private var dragging: (id: UUID, offset: CGFloat)?
  private lazy var add = IconButton("plus", L("New Terminal", "新建终端")) { [model] in model.newTerminal() }
  var leading: CGFloat = 8 { didSet { if leading != oldValue { needsLayout = true } } }

  init(_ model: WindowModel) {
    self.model = model
    super.init(frame: .zero)
    scroll.documentView = strip
    scroll.drawsBackground = false
    scroll.horizontalScrollElasticity = .none
    scroll.verticalScrollElasticity = .none
    scroll.hasHorizontalScroller = false
    addSubview(scroll)
    addSubview(add)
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
      let name = sessions[tab.focused]?.label ?? "…"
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
        new.onDrag = { [weak self] in self?.drag(tab.id, $0, ended: $1) }
        return new
      }()
      let marks = tab.tree.sessions.compactMap { id in sessions[id].map { Mark($0, unread: unread.contains(id)) } }
      let mark = [Mark.waiting, .failed, .running, .unread].first(where: marks.contains) ?? .none
      item.show(names[tab.id] ?? "", panes: tab.tree.sessions.count, mark: mark, selected: tab.id == group.selected)
    }
    let ids = group.tabs.map(\.id)
    for (id, item) in items where !ids.contains(id) { item.removeFromSuperview(); items[id] = nil }
    let selected = group.selected
    order = ids
    needsLayout = true
    layoutSubtreeIfNeeded()
    if let selected, let item = items[selected] { strip.scrollToVisible(item.frame) }
  }

  override func layout() {
    super.layout()
    let room = bounds.width - leading - 40
    let width = order.isEmpty ? 0 : min(200, max(110, room / CGFloat(order.count)))
    let total = width * CGFloat(order.count)
    scroll.frame = NSRect(x: leading, y: 0, width: min(total, max(0, room)), height: bounds.height)
    strip.frame = NSRect(x: 0, y: 0, width: total, height: bounds.height)
    for (index, id) in order.enumerated() where dragging?.id != id {
      items[id]?.frame = NSRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height)
    }
    add.frame = NSRect(x: scroll.frame.maxX + 6, y: (bounds.height - 24) / 2, width: 26, height: 24)
  }

  private func drag(_ id: UUID, _ event: NSEvent, ended: Bool) {
    guard let item = items[id], let index = order.firstIndex(of: id) else { return }
    let x = strip.convert(event.locationInWindow, from: nil).x
    if ended {
      dragging = nil
      needsLayout = true
      model.move(id, to: index)
      return
    }
    if dragging == nil { dragging = (id, x - item.frame.minX); item.layer?.zPosition = 1 }
    guard let dragging else { return }
    item.frame.origin.x = min(max(0, x - dragging.offset), strip.bounds.width - item.frame.width)
    let target = min(max(0, Int((item.frame.midX / item.frame.width).rounded(.down))), order.count - 1)
    if target != index {
      order.remove(at: index)
      order.insert(id, at: target)
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.12
        for (place, other) in order.enumerated() where other != id { items[other]?.animator().frame.origin.x = CGFloat(place) * item.frame.width }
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
  private let title = NSTextField(labelWithString: "")
  private let dot = NSView()
  private lazy var close = IconButton("xmark", L("Close Tab", "关闭标签"), size: 9) { [weak self] in self?.onClose?() }
  private var selected = false
  private var hovering = false { didSet { refresh() } }
  private var start: NSPoint?
  private var moved = false

  init(_ id: UUID) {
    tabID = id
    super.init(frame: .zero)
    wantsLayer = true
    title.font = .systemFont(ofSize: 12)
    title.lineBreakMode = .byTruncatingTail
    dot.wantsLayer = true
    dot.layer?.cornerRadius = 3
    [title, dot, close].forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.radioButton)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func accessibilityPerformPress() -> Bool { onSelect?(); return true }

  func show(_ name: String, panes: Int, mark: Mark, selected: Bool) {
    title.stringValue = panes > 1 ? "\(name)  ⊞\(panes)" : name
    toolTip = name
    dot.isHidden = mark == .none
    dot.layer?.backgroundColor = mark.color?.cgColor
    self.selected = selected
    setAccessibilityLabel([name, mark.spoken].filter { !$0.isEmpty }.joined(separator: ", "))
    setAccessibilityValue(selected)
    refresh()
    needsLayout = true
  }

  private func refresh() {
    title.textColor = selected ? .labelColor : .secondaryLabelColor
    close.isHidden = !(selected || hovering)
    needsDisplay = true
  }

  override func draw(_ rect: NSRect) {
    guard selected || hovering else { return }
    (selected ? Theme.selection : Theme.hover).setFill()
    NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 6), xRadius: 7, yRadius: 7).fill()
  }

  override func layout() {
    super.layout()
    dot.frame = NSRect(x: 11, y: bounds.midY - 3, width: 6, height: 6)
    let left: CGFloat = dot.isHidden ? 12 : 23
    title.frame = NSRect(x: left, y: bounds.midY - 8, width: max(0, bounds.width - left - 28), height: 16)
    close.frame = NSRect(x: bounds.width - 26, y: bounds.midY - 10, width: 20, height: 20)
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
