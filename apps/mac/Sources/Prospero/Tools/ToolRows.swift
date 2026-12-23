import AppKit
import ProsperoKit

/// What one row of a tools list shows.
struct RowLook {
  var title = "", small = "", tail = "", badge = ""
  var icon: String?, tint = Theme.muted, ink = Theme.text
  var indent: CGFloat = 0
  /// Whether a folder is open; nil for anything else.
  var open: Bool?
  var number: Int?
  var bold = false, mono = false, wraps = false, topLine = false, selected = false
  var tip: String?
  var action: (icon: String, label: String, enabled: Bool, run: () -> Void)?
  var press: (() -> Void)?
}

/// A list of rows that draw themselves. Only the rows on screen exist.
final class RowList: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
  private let table = Table()
  private var count = 0
  private var look: (Int) -> RowLook = { _ in RowLook() }, height: (Int) -> CGFloat = { _ in 31 }
  var onKey: ((NSEvent, Int) -> Bool)? { didSet { table.onKey = onKey } }
  var menuFor: ((Int) -> NSMenu?)? { didSet { table.menuFor = menuFor } }
  var focusTarget: NSView { table }

  init(_ label: String) {
    super.init(frame: .zero)
    table.addTableColumn(NSTableColumn(identifier: .init("main")))
    table.headerView = nil
    table.backgroundColor = .clear
    table.style = .plain
    table.selectionHighlightStyle = .none
    table.intercellSpacing = .zero
    table.focusRingType = .none
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(label)
    documentView = table
    drawsBackground = false
    hasVerticalScroller = true
    autohidesScrollers = true
    scrollerStyle = .overlay
    automaticallyAdjustsContentInsets = false
    contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  func show(_ count: Int, height: @escaping (Int) -> CGFloat, look: @escaping (Int) -> RowLook) {
    self.count = count; self.height = height; self.look = look
    let row = table.selectedRow
    table.reloadData()
    if row >= 0, row < count { table.selectRowIndexes([row], byExtendingSelection: false) }
  }
  /// The same rows with another look.
  func freshen() { table.enumerateAvailableRowViews { row, index in if index < self.count, let view = row.view(atColumn: 0) as? RowView { view.show(self.look(index), focused: self.table.selectedRow == index && self.table.isFocused) } } }
  func choose(_ row: Int) { guard row >= 0, row < count else { return }; table.selectRowIndexes([row], byExtendingSelection: false); table.scrollRowToVisible(row) }

  func numberOfRows(in tableView: NSTableView) -> Int { count }
  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { max(1, height(row)) }
  func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
    let view = table.makeView(withIdentifier: RowView.identifier, owner: nil) as? RowView ?? RowView()
    view.show(look(row), focused: table.selectedRow == row && table.isFocused)
    return view
  }
  func tableViewSelectionDidChange(_ notification: Notification) { freshen() }
  override func layout() { super.layout(); table.sizeLastColumnToFit() }

  private final class Table: NSTableView {
    var onKey: ((NSEvent, Int) -> Bool)?, menuFor: ((Int) -> NSMenu?)?
    var isFocused: Bool { window?.firstResponder === self }
    private var list: RowList? { enclosingScrollView as? RowList }
    override func keyDown(with event: NSEvent) {
      if [36, 49, 76].contains(event.keyCode), selectedRow >= 0 { list?.look(selectedRow).press?() }
      else if event.keyCode == 115 { list?.choose(0) } else if event.keyCode == 119 { list?.choose(numberOfRows - 1) }
      else if onKey?(event, selectedRow) != true { super.keyDown(with: event) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuFor?(row(at: convert(event.locationInWindow, from: nil))) }
    override func becomeFirstResponder() -> Bool {
      if selectedRow < 0, numberOfRows > 0 { selectRowIndexes([0], byExtendingSelection: false) }
      DispatchQueue.main.async { self.list?.freshen() }
      return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool { DispatchQueue.main.async { self.list?.freshen() }; return super.resignFirstResponder() }
  }
}

final class RowView: NSView {
  static let identifier = NSUserInterfaceItemIdentifier("tool-row")
  private var look = RowLook(), focused = false, button: IconButton?
  private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }

  func show(_ next: RowLook, focused: Bool) {
    look = next
    self.focused = focused
    toolTip = next.tip
    button?.removeFromSuperview()
    button = next.action.map { action in
      let button = IconButton(action.icon, action.label, size: 14, radius: 6) { action.run() }
      button.isEnabled = action.enabled
      addSubview(button)
      return button
    }
    setAccessibilityElement(true)
    setAccessibilityRole(next.press == nil ? .staticText : .button)
    let words = [next.title, next.small, next.tail, next.badge].filter { !$0.isEmpty }.joined(separator: ", ")
    setAccessibilityLabel(words)
    if next.press == nil { setAccessibilityValue(words) }
    setAccessibilitySelected(next.selected)
    needsLayout = true
    needsDisplay = true
  }
  override func accessibilityPerformPress() -> Bool { look.press?(); return look.press != nil }
  /// The button at the end and the context menu: what is inside a button cannot be reached otherwise.
  override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
    let end = look.action.flatMap { action in action.enabled ? [NSAccessibilityCustomAction(name: action.label) { action.run(); return true }] : nil } ?? []
    guard let list = enclosing(RowList.self), let table = list.documentView as? NSTableView, let menu = list.menuFor?(table.row(for: self)) else { return end }
    return end + menu.items.filter(\.isEnabled).map { item in NSAccessibilityCustomAction(name: item.title) { _ = item.target?.perform(item.action, with: item); return true } }
  }

  override func mouseDown(with event: NSEvent) {
    if let list = enclosingScrollView as? RowList, let table = superview?.superview as? NSTableView { list.choose(table.row(for: self)); window?.makeFirstResponder(list.focusTarget) }
    look.press?()
  }

  static func font(_ look: RowLook) -> NSFont { look.mono ? .monospacedSystemFont(ofSize: 11, weight: .regular) : .systemFont(ofSize: look.press == nil && !look.bold ? 12 : 13, weight: look.bold ? .medium : .regular) }
  /// For messages, which use as many lines as they need.
  static func height(_ text: String, _ width: CGFloat) -> CGFloat {
    ceil((text as NSString).boundingRect(with: NSSize(width: max(40, width - 28), height: 1000), options: .usesLineFragmentOrigin, attributes: [.font: NSFont.systemFont(ofSize: 12)]).height) + 20
  }

  override func layout() { super.layout(); button?.frame = NSRect(x: bounds.width - 32, y: ((bounds.height - 24) / 2).rounded(), width: 24, height: 24) }

  override func draw(_ rect: NSRect) {
    let box = bounds.insetBy(dx: 6, dy: 0)
    if look.topLine { Theme.border.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
    if look.press != nil, look.selected || hovering {
      (look.selected ? Theme.strong : Theme.hover).setFill()
      NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
    }
    if focused, look.press != nil {
      Theme.accent.withAlphaComponent(0.7).setStroke()
      let ring = NSBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), xRadius: 5.5, yRadius: 5.5)
      ring.lineWidth = 1.5
      ring.stroke()
    }
    let style = NSMutableParagraphStyle(), font = Self.font(look)
    style.lineBreakMode = look.wraps ? .byWordWrapping : .byTruncatingTail
    func draw(_ text: String, _ font: NSFont, _ color: NSColor, _ area: NSRect) { (text as NSString).draw(with: area, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]) }
    func middle(_ height: CGFloat) -> CGFloat { ((bounds.height - height) / 2).rounded() }
    var x = 14 + look.indent, end = bounds.width - (look.action == nil ? 14 : 38)
    if let open = look.open { Icon.image(open ? "chevron-down" : "chevron-right", 14).drawTemplate(in: NSRect(x: x, y: middle(14), width: 14, height: 14), Theme.muted); x += 21 }
    if let icon = look.icon { Icon.image(icon, 14).drawTemplate(in: NSRect(x: x, y: middle(14), width: 14, height: 14), look.tint); x += 21 }
    if let number = look.number {
      let text = String(number), width = max(24, ceil((text as NSString).size(withAttributes: [.font: font]).width))
      draw(text, font, Theme.muted, NSRect(x: x, y: middle(15), width: width, height: 15)); x += width + 12
    }
    for (text, chip) in [(look.badge, true), (look.tail, false)] where !text.isEmpty {
      let small = NSFont.systemFont(ofSize: 11, weight: chip ? .medium : .regular), width = ceil((text as NSString).size(withAttributes: [.font: small]).width)
      let area = NSRect(x: end - width - (chip ? 6 : 0), y: middle(14), width: width + 1, height: 14)
      if chip { Theme.borderStrong.setStroke(); NSBezierPath(roundedRect: area.insetBy(dx: -5.5, dy: -1.5), xRadius: 5, yRadius: 5).stroke() }
      draw(text, small, Theme.muted, area)
      end = area.minX - (chip ? 12 : 8)
    }
    let width = max(0, end - x)
    if look.wraps { draw(look.title, font, look.ink, NSRect(x: x, y: 10, width: width, height: bounds.height - 20)) }
    else if look.small.isEmpty { let height = ceil(font.ascender - font.descender); draw(look.title, font, look.ink, NSRect(x: x, y: middle(height), width: width, height: height + 1)) }
    else {
      draw(look.title, font, look.ink, NSRect(x: x, y: middle(31), width: width, height: 17))
      draw(look.small, .systemFont(ofSize: 11), Theme.muted, NSRect(x: x, y: middle(31) + 17, width: width, height: 14))
    }
  }
}

extension ProjectPath.Look {
  var icon: String { switch self { case .git: "git-branch"; case .image: "file-image"; case .text: "file-text"; case .json: "file-json-2"; case .config: "settings-2"; case .shell: "square-terminal"; case .style: "braces"; case .code: "file-code-2"; case .file: "file" } }
  @MainActor var tint: NSColor { switch self { case .image: Theme.filePink; case .git: Theme.fileRust; case .code: Theme.fileBlue; case .json, .style: Theme.fileGold; default: Theme.muted } }
}

/// A text field in a rounded box, as in the search form.
final class FieldBox: Surface, NSTextFieldDelegate {
  let field = NSTextField()
  var onChange: ((String) -> Void)?, onKey: ((Selector) -> Bool)?
  init(_ placeholder: String, icon: String? = nil) {
    super.init(Theme.field, line: Theme.border, radius: 9)
    field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Theme.muted])
    field.font = .systemFont(ofSize: 13)
    field.textColor = Theme.text
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.cell?.isScrollable = true
    field.cell?.usesSingleLineMode = true
    field.delegate = self
    field.setAccessibilityLabel(placeholder)
    addSubview(field)
    if let icon {
      let view = NSImageView(image: Icon.image(icon, 14))
      view.contentTintColor = Theme.muted
      view.frame = NSRect(x: 9, y: 8, width: 14, height: 14)
      addSubview(view)
      left = 28
    }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  private var left: CGFloat = 8
  override func layout() { super.layout(); field.frame = NSRect(x: left, y: ((bounds.height - 17) / 2).rounded(), width: max(0, bounds.width - left - 8), height: 17) }
  func controlTextDidChange(_ notification: Notification) { onChange?(field.stringValue) }
  func controlTextDidBeginEditing(_ notification: Notification) { line = Theme.accent; needsDisplay = true }
  func controlTextDidEndEditing(_ notification: Notification) { line = Theme.border; needsDisplay = true }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool { onKey?(selector) ?? false }
}
