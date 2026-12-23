import AppKit

/// Find in a terminal or a page, over the top right of its pane.
final class FindBar: NSView, NSTextFieldDelegate {
  static let size = NSSize(width: 300, height: 34)
  let field = NSTextField()
  private let count = NSTextField(labelWithString: "")
  private let search: (String) -> Void, step: (Int) -> Void, end: () -> Void
  private var pending: DispatchWorkItem?

  init(search: @escaping (String) -> Void, step: @escaping (Int) -> Void, end: @escaping () -> Void) {
    self.search = search; self.step = step; self.end = end
    super.init(frame: NSRect(origin: .zero, size: Self.size))
    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.borderWidth = 1
    field.placeholderString = L("Find", "查找")
    field.font = .systemFont(ofSize: 12)
    field.textColor = Theme.text
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.delegate = self
    count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    count.textColor = Theme.muted
    count.alignment = .right
    let previous = IconButton("chevron-up", L("Previous Match", "上一个结果"), size: 14) { step(-1) }
    let next = IconButton("chevron-down", L("Next Match", "下一个结果"), size: 14) { step(1) }
    let close = IconButton("x", L("Close Find", "关闭查找"), size: 14) { end() }
    field.frame = NSRect(x: 10, y: 8, width: 136, height: 17)
    count.frame = NSRect(x: 146, y: 9, width: 70, height: 15)
    for (index, button) in [previous, next, close].enumerated() { button.frame = NSRect(x: 220 + index * 25, y: 5, width: 25, height: 24) }
    [field, count, previous, next, close].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  override func updateLayer() {
    layer?.backgroundColor = Theme.popover.cgColor
    layer?.borderColor = Theme.borderStrong.cgColor
  }
  override var wantsUpdateLayer: Bool { true }
  /// Clicks between the buttons must not reach the terminal below.
  override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }

  func show(_ text: String) { count.stringValue = field.stringValue.isEmpty ? "" : text }

  func controlTextDidChange(_ notification: Notification) {
    pending?.cancel()
    let text = field.stringValue, work = DispatchWorkItem { [weak self] in self?.pending = nil; self?.search(text) }
    pending = work
    if text.isEmpty { show("") }
    // One or two letters match almost everything; wait for more of them.
    DispatchQueue.main.asyncAfter(deadline: .now() + (text.isEmpty || text.count > 2 ? 0.03 : 0.25), execute: work)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(insertNewline(_:)):
      if let work = pending { work.perform(); work.cancel() } else { step(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1) }
    case #selector(cancelOperation(_:)): end()
    default: return false
    }
    return true
  }
}
