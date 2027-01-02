import AppKit
import ProsperoKit

/// Skills that fit what follows `$` in the message field. The field keeps the keyboard.
final class SkillList: Surface {
  private let scroll = NSScrollView(), choose: (SkillSuggestion) -> Void
  private var items: [SkillSuggestion] = [], rows: [Row] = [], chosen = 0, mark = "$"
  private static let tall: CGFloat = 46, most: CGFloat = 224

  init(_ choose: @escaping (SkillSuggestion) -> Void) {
    self.choose = choose
    super.init(Theme.popover, line: Theme.borderStrong, radius: 12)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.automaticallyAdjustsContentInsets = false
    let page = Page()
    scroll.documentView = page
    addSubview(scroll)
    isHidden = true
    setAccessibilityRole(.list)
    setAccessibilityLabel(L("Suggestions", "候选"))
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  var wantedHeight: CGFloat { min(Self.most, CGFloat(items.count) * Self.tall + 8) }

  /// `mark` is what was typed to ask for them: `$` for skills, `@` for files, `/` for commands.
  func show(_ next: [SkillSuggestion], mark: String = "$") {
    guard next != items || mark != self.mark else { return }
    items = next
    self.mark = mark
    rows.forEach { $0.removeFromSuperview() }
    rows = next.enumerated().map { index, item in Row(item, mark, over: { [weak self] in self?.select(index, reveal: false) }) { [weak self] in self?.choose(item) } }
    rows.forEach { scroll.documentView?.addSubview($0) }
    isHidden = next.isEmpty
    select(0)
    superview?.needsLayout = true
    needsLayout = true
  }

  /// Whether the key was for the list.
  func take(_ event: NSEvent) -> Bool {
    guard !isHidden, !items.isEmpty, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
    switch event.keyCode {
    case 125: select((chosen + 1) % items.count)
    case 126: select((chosen + items.count - 1) % items.count)
    case 36, 76, 48: choose(items[chosen])
    case 53: show([])
    default: return false
    }
    return true
  }

  private func select(_ index: Int, reveal: Bool = true) {
    chosen = index
    for (at, row) in rows.enumerated() { row.chosen = at == index }
    if reveal, rows.indices.contains(index) { layoutSubtreeIfNeeded(); rows[index].scrollToVisible(rows[index].bounds) }
  }

  override func layout() {
    super.layout()
    scroll.frame = bounds.insetBy(dx: 4, dy: 4)
    scroll.documentView?.frame = NSRect(x: 0, y: 0, width: scroll.frame.width, height: CGFloat(rows.count) * Self.tall)
    for (index, row) in rows.enumerated() { row.frame = NSRect(x: 0, y: CGFloat(index) * Self.tall, width: scroll.frame.width, height: Self.tall) }
  }

  private final class Page: NSView { override var isFlipped: Bool { true } }

  private final class Row: NSView {
    private let name: NSTextField, detail: NSTextField, over: () -> Void, press: () -> Void
    var chosen = false { didSet { if chosen != oldValue { needsDisplay = true; setAccessibilitySelected(chosen) } } }
    init(_ item: SkillSuggestion, _ mark: String, over: @escaping () -> Void, press: @escaping () -> Void) {
      name = NSTextField(labelWithString: mark + (item.label ?? item.value))
      detail = NSTextField(labelWithString: (item.detail ?? "").replacingOccurrences(of: "\n", with: " "))
      self.over = over
      self.press = press
      super.init(frame: .zero)
      name.font = .ui(ofSize: 13, weight: .semibold)
      name.textColor = Theme.text
      detail.font = .ui(ofSize: 12)
      detail.textColor = Theme.muted
      for label in [name, detail] { label.lineBreakMode = .byTruncatingTail; label.setAccessibilityElement(false); addSubview(label) }
      toolTip = item.detail
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel(name.stringValue)
      setAccessibilityHelp(item.detail)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      name.frame = NSRect(x: 10, y: 6, width: max(0, bounds.width - 20), height: 17)
      detail.frame = NSRect(x: 10, y: 24, width: max(0, bounds.width - 20), height: 16)
    }
    override func draw(_ rect: NSRect) {
      guard chosen else { return }
      Theme.hover.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      trackingAreas.forEach(removeTrackingArea)
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { if !chosen { over() } }
    // Not letting go of the field's keyboard focus.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { press() } }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func accessibilityPerformPress() -> Bool { press(); return true }
  }
}
