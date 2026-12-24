import AppKit

/// A line that is dragged to resize what is beside it. Esc gives up a drag; the
/// arrow keys, Home and End move it once it has the keyboard.
class Grip: NSView {
  var upright = true { didSet { if upright != oldValue { window?.invalidateCursorRects(for: self) } } }
  /// How far one key press goes.
  var stride: CGFloat = 10
  /// Where the line is now, the range it can move in, and moving it there.
  var spot: () -> CGFloat = { 0 }
  var range: () -> ClosedRange<CGFloat> = { 0...1 }
  var move: (CGFloat) -> Void = { _ in }
  var restore: () -> Void = {}
  /// What a point in the window means as a value.
  var read: (NSPoint) -> CGFloat = { _ in 0 }
  /// A value past which a drag means something else, and what undoes that.
  var cancel: ((CGFloat) -> Void)?

  init(_ name: String) {
    super.init(frame: .zero)
    toolTip = name
    setAccessibilityElement(true)
    setAccessibilityRole(.splitter)
    setAccessibilityLabel(name)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled || NSWorkspace.shared.isVoiceOverEnabled }
  override func resetCursorRects() { addCursorRect(bounds, cursor: upright ? .resizeLeftRight : .resizeUpDown) }

  func go(_ next: CGFloat) { let range = range(); move(min(max(next, range.lowerBound), range.upperBound)) }

  override func mouseDown(with event: NSEvent) {
    if event.clickCount == 2 { return restore() }
    guard let window else { return }
    let before = spot()
    var moved = false
    // One loop until the button is up, so that Esc reaches the drag and not a terminal.
    window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown], timeout: .greatestFiniteMagnitude, mode: .eventTracking) { event, stop in
      guard let event else { return }
      switch event.type {
      case .leftMouseDragged: moved = true; self.move(self.read(event.locationInWindow))
      case .keyDown where event.keyCode == 53:
        if moved { if let cancel = self.cancel { cancel(before) } else { self.move(before) } }
        stop.pointee = true
      case .leftMouseUp: stop.pointee = true
      default: break
      }
    }
  }

  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 123 where upright, 126 where !upright: go(spot() - stride)
    case 124 where upright, 125 where !upright: go(spot() + stride)
    case 115: go(range().lowerBound)
    case 119: go(range().upperBound)
    case 53: window?.makeFirstResponder(nil)
    default: super.keyDown(with: event)
    }
  }
  override func accessibilityPerformIncrement() -> Bool { go(spot() + stride); return true }
  override func accessibilityPerformDecrement() -> Bool { go(spot() - stride); return true }
  override func accessibilityValue() -> Any? { Double(spot()) }
  override func accessibilityMinValue() -> Any? { Double(range().lowerBound) }
  override func accessibilityMaxValue() -> Any? { Double(range().upperBound) }
}

/// Calls back when Esc is pressed while something is dragged.
@MainActor
final class DragEscape {
  private var monitor: Any?
  func start(_ cancel: @escaping () -> Void) {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.keyCode == 53 else { return event }
      cancel()
      return nil
    }
  }
  func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
}

/// Scrolls sideways with a plain mouse wheel too.
final class SidewaysScroll: NSScrollView {
  override func scrollWheel(with event: NSEvent) {
    guard let documentView, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return super.scrollWheel(with: event) }
    let step = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 24), most = max(0, documentView.frame.width - contentView.bounds.width)
    contentView.scroll(to: NSPoint(x: min(max(0, contentView.bounds.minX - step), most), y: 0))
    reflectScrolledClipView(contentView)
  }
}
