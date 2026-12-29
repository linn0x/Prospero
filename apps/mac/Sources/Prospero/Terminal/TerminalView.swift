import AppKit
import GhosttyC
import IOKit.hidsystem
import ProsperoKit

/// Carries bytes between Ghostty's IO thread and the stream. It outlives the
/// surface, which is freed only after the stream has stopped feeding it.
private final class SurfaceIO: @unchecked Sendable {
  var stream: (any TerminalSource)?
  /// Set once, before the stream opens.
  var surface: ghostty_surface_t?
  weak var view: TerminalView?
}

/// A session's terminal, drawn by Ghostty and fed straight from the daemon.
final class TerminalView: NSView, @preconcurrency NSTextInputClient, NSMenuItemValidation {
  let session: String
  var onStatus: ((TerminalStatus) -> Void)?
  var onFocus: (() -> Void)?
  var onSearch: ((_ total: Int, _ selected: Int?) -> Void)?
  /// Where pasted pictures are saved for the agent to read.
  var attachments: URL?
  private(set) var status = TerminalStatus()

  private let io = SurfaceIO()
  private var surface: ghostty_surface_t? { io.surface }
  private var cursor = NSCursor.iBeam
  private var marked = ""
  private var markedSelection = NSRange(location: 0, length: 0)
  private var keyText: String?
  private var screenObserver: NSObjectProtocol?

  func setFont(_ size: Double) { binding("set_font_size:\(size)") }

  /// Files of this Mac mean nothing to a terminal on another computer.
  private let isRemote: Bool

  init(session: String, remote: Bool = false, fontSize: Float = 0, source: (TerminalStream.Handlers) -> any TerminalSource) {
    self.session = session
    isRemote = remote
    super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    wantsLayer = true
    if !remote { registerForDraggedTypes([.fileURL]) }
    setAccessibilityElement(true)
    setAccessibilityRole(.textArea)
    setAccessibilityLabel("Terminal")
    io.view = self
    let io = io
    io.stream = source(.init(
      feed: { bytes in ghostty_surface_feed(io.surface, bytes.baseAddress, bytes.count) },
      grid: { size in ghostty_surface_feed_grid(io.surface, size.cols, size.rows) },
      status: { status in DispatchQueue.main.async { io.view?.apply(status) } }))

    guard let app = Ghostty.shared.app else { return }
    var config = ghostty_surface_config_new()
    config.platform_tag = GHOSTTY_PLATFORM_MACOS
    config.platform.macos.nsview = Unmanaged.passUnretained(self).toOpaque()
    config.userdata = Unmanaged.passUnretained(self).toOpaque()
    config.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2)
    config.font_size = fontSize
    config.external.userdata = Unmanaged.passUnretained(io).toOpaque()
    config.external.write = { userdata, bytes, count in
      guard let userdata, let bytes else { return }
      Unmanaged<SurfaceIO>.fromOpaque(userdata).takeUnretainedValue().stream?.input(Data(bytes: bytes, count: count))
    }
    config.external.resize = { userdata, cols, rows in
      guard let userdata else { return }
      Unmanaged<SurfaceIO>.fromOpaque(userdata).takeUnretainedValue().stream?.resize(TerminalSize(cols: cols, rows: rows))
    }
    io.surface = ghostty_surface_new(app, &config)
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  static func from(_ userdata: UnsafeMutableRawPointer?) -> TerminalView? {
    userdata.map { Unmanaged<TerminalView>.fromOpaque($0).takeUnretainedValue() }
  }

  /// Start the stream once the view has its real size, so the session is
  /// resized at most once on attach.
  func open() {
    guard surface != nil, !isOpen else { return }
    isOpen = true
    syncSize()
    io.stream?.open()
  }
  private(set) var isOpen = false

  /// Detach. The session keeps running in the daemon.
  func close() {
    guard io.view != nil else { return }
    let io = io, view = self
    io.view = nil
    removeFromSuperview()
    io.stream?.close {
      if let surface = io.surface { ghostty_surface_free(surface) }
      io.surface = nil
      // The stream's handlers keep io alive. Drop the other half of the
      // cycle only after both the stream and Ghostty have stopped calling it.
      io.stream = nil
      withExtendedLifetime(view) {}
    }
  }

  func takeControl() { io.stream?.takeControl() }

  /// Who types here. Empty for a terminal that has ended or belongs to another computer.
  func controlItems() -> [NSMenuItem] {
    guard !isRemote, let stream = io.stream else { return [] }
    if case .exited = status.phase { return [] }
    let owner: [NSMenuItem] = status.phase != .live ? [] : status.observing
      ? [ActionItem(L("Request Control", "请求控制"), icon: "square-terminal") { stream.requestControl() }, ActionItem(L("Take Control", "接管")) { stream.takeControl() }]
      : [ActionItem(L("Release Control", "释放控制"), icon: "square-terminal") { stream.release() }]
    return owner + [ActionItem(L("Reconnect Terminal", "重新连接终端"), icon: "rotate-cw") { stream.reconnect() }]
  }
  static func mouseItem(_ preferences: Preferences) -> NSMenuItem {
    let item = ActionItem(L("Mouse Always Selects Text", "鼠标始终用来选择文字")) {
      preferences.values.terminalMouseSelects.toggle()
      Ghostty.shared.setMouse(selects: preferences.values.terminalMouseSelects)
    }
    item.toolTip = L("Otherwise a program such as an editor gets the mouse; hold ⌥ to select there.", "关闭时，编辑器等程序会接收鼠标操作；按住 ⌥ 拖动仍可选择文字。")
    item.state = preferences.values.terminalMouseSelects ? .on : .off
    return item
  }
  var preferences: Preferences?
  func requestControl() { io.stream?.requestControl() }
  func interrupt() { io.stream?.input(Data([3])) }

  private(set) var programTitle = ""
  func setProgramTitle(_ text: String) {
    let title = String(text.prefix(160)).components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    guard title != programTitle else { return }
    programTitle = title
    setAccessibilityHelp(title.isEmpty ? nil : title)
    (window?.windowController as? WindowController)?.updateTitle()
  }

  /// A short visual bell. Never play a backlog of bells on attach.
  func ringBell() {
    guard status.phase == .live, !isHiddenOrHasHiddenAncestor, let layer, layer.animation(forKey: "bell") == nil else { return }
    layer.borderColor = NSColor.controlAccentColor.cgColor
    let pulse = CABasicAnimation(keyPath: "borderWidth")
    pulse.fromValue = 3
    pulse.toValue = 0
    pulse.duration = 0.17
    layer.add(pulse, forKey: "bell")
  }

  private func apply(_ new: TerminalStatus) {
    status = new
    if !new.acceptsInput, hasMarkedText() { inputContext?.discardMarkedText(); unmarkText() }
    onStatus?(new)
  }

  // MARK: Geometry

  override var isFlipped: Bool { true }

  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    syncSize()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    guard let surface, let window else { return }
    ghostty_surface_set_content_scale(surface, window.backingScaleFactor, window.backingScaleFactor)
    syncSize()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    screenObserver = nil
    guard let window else { return }
    viewDidChangeBackingProperties()
    syncDisplay()
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.syncDisplay() } }
  }

  override func viewDidHide() { if let surface { ghostty_surface_set_occlusion(surface, false) } }
  override func viewDidUnhide() { if let surface { ghostty_surface_set_occlusion(surface, true) } }

  private func syncDisplay() {
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    guard let surface, let id = window?.screen?.deviceDescription[key] as? NSNumber else { return }
    ghostty_surface_set_display_id(surface, id.uint32Value)
  }

  /// Tells the session how much fits here. The grid on screen follows once the
  /// session has changed, so bytes are always drawn at the width they were made for.
  private func syncSize() {
    guard let surface, window != nil, bounds.width > 0, bounds.height > 0 else { return }
    let size = convertToBacking(bounds.size)
    ghostty_surface_set_size(surface, UInt32(size.width), UInt32(size.height))
  }

  // MARK: Focus

  override var acceptsFirstResponder: Bool { true }

  /// A window can lose the keyboard without changing its first responder.
  func setFocus(_ focused: Bool) {
    if let surface { ghostty_surface_set_focus(surface, focused) }
  }

  override func becomeFirstResponder() -> Bool {
    setFocus(window?.isKeyWindow == true)
    onFocus?()
    return true
  }

  override func resignFirstResponder() -> Bool {
    setFocus(false)
    return true
  }

  // MARK: Mouse

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
  }

  override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }

  func setCursor(_ shape: ghostty_action_mouse_shape_e) {
    cursor = switch shape {
    case GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand
    case GHOSTTY_MOUSE_SHAPE_TEXT, GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: .iBeam
    case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: .crosshair
    case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP: .operationNotAllowed
    default: .arrow
    }
    window?.invalidateCursorRects(for: self)
  }

  private func movePointer(_ event: NSEvent) {
    guard let surface else { return }
    let point = convert(event.locationInWindow, from: nil)
    ghostty_surface_mouse_pos(surface, point.x, point.y, mods(event))
  }

  @discardableResult
  private func press(_ event: NSEvent, _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e) -> Bool {
    movePointer(event)
    return surface.map { ghostty_surface_mouse_button($0, state, button, mods(event)) } ?? false
  }
  /// While a program has the mouse, a drag with ⌥ selects text all the same.
  private var borrowed = false
  private func mods(_ event: NSEvent) -> ghostty_input_mods_e {
    borrowed ? ghostty_input_mods_e(event.ghosttyMods.rawValue & ~(GHOSTTY_MODS_ALT.rawValue | GHOSTTY_MODS_ALT_RIGHT.rawValue)) : event.ghosttyMods
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseEntered(with event: NSEvent) { movePointer(event) }
  override func mouseMoved(with event: NSEvent) { movePointer(event) }
  override func mouseDragged(with event: NSEvent) { movePointer(event) }
  override func otherMouseDragged(with event: NSEvent) { movePointer(event) }
  override func mouseExited(with event: NSEvent) {
    guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
    ghostty_surface_mouse_pos(surface, -1, -1, event.ghosttyMods)
  }
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    if event.modifierFlags.contains(.option), let surface, ghostty_surface_mouse_captured(surface) { borrowed = true; binding("toggle_mouse_reporting") }
    press(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT)
  }
  override func mouseUp(with event: NSEvent) {
    press(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT)
    if borrowed { borrowed = false; binding("toggle_mouse_reporting") }
  }
  /// Selects the word there and opens the menu, unless the program wants the click.
  override func rightMouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    if !press(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT) { super.rightMouseDown(with: event) }
  }
  override func rightMouseUp(with event: NSEvent) { if !press(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT) { super.rightMouseUp(with: event) } }
  override func rightMouseDragged(with event: NSEvent) { movePointer(event) }
  override func otherMouseDown(with event: NSEvent) { press(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_MIDDLE) }
  override func otherMouseUp(with event: NSEvent) { press(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_MIDDLE) }

  override func menu(for event: NSEvent) -> NSMenu? {
    window?.makeFirstResponder(self)
    let menu = NSMenu()
    menu.addItem(withTitle: L("Copy", "拷贝"), action: #selector(copy(_:)), keyEquivalent: "")
    menu.addItem(withTitle: L("Paste", "粘贴"), action: #selector(paste(_:)), keyEquivalent: "")
    menu.addItem(.separator())
    menu.addItem(withTitle: L("Select All", "全选"), action: #selector(selectAll(_:)), keyEquivalent: "")
    menu.addItem(withTitle: L("Clear", "清屏"), action: #selector(clearScreen(_:)), keyEquivalent: "")
    if let preferences { menu.addItem(.separator()); menu.addItem(Self.mouseItem(preferences)) }
    let control = controlItems()
    if !control.isEmpty { menu.addItem(.separator()); control.forEach(menu.addItem) }
    return menu
  }

  override func scrollWheel(with event: NSEvent) {
    guard let surface else { return }
    let precise = event.hasPreciseScrollingDeltas
    let scale = precise ? 2.0 : 1.0
    let momentum: ghostty_input_mouse_momentum_e = switch event.momentumPhase {
    case .began: GHOSTTY_MOUSE_MOMENTUM_BEGAN
    case .stationary: GHOSTTY_MOUSE_MOMENTUM_STATIONARY
    case .changed: GHOSTTY_MOUSE_MOMENTUM_CHANGED
    case .ended: GHOSTTY_MOUSE_MOMENTUM_ENDED
    case .cancelled: GHOSTTY_MOUSE_MOMENTUM_CANCELLED
    case .mayBegin: GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
    default: GHOSTTY_MOUSE_MOMENTUM_NONE
    }
    ghostty_surface_mouse_scroll(surface, event.scrollingDeltaX * scale, event.scrollingDeltaY * scale,
      (precise ? 1 : 0) | Int32(momentum.rawValue) << 1)
  }

  // MARK: Clipboard

  private func binding(_ action: String) {
    if let surface { _ = ghostty_surface_binding_action(surface, action, UInt(action.utf8.count)) }
  }

  @objc func copy(_ sender: Any?) { binding("copy_to_clipboard") }
  @objc func paste(_ sender: Any?) { if status.acceptsInput { binding("paste_from_clipboard") } }
  override func selectAll(_ sender: Any?) { binding("select_all") }
  /// Also what was scrolled away. The shell draws its prompt again.
  @objc func clearScreen(_ sender: Any?) {
    guard status.acceptsInput else { return }
    binding("clear_screen")
    io.stream?.input(Data([12]))
  }
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(copy(_:)): surface.map(ghostty_surface_has_selection) ?? false
    case #selector(paste(_:)), #selector(clearScreen(_:)): status.acceptsInput
    default: true
    }
  }

  // MARK: Find

  private var matches = 0, match: Int?
  func search(_ text: String) {
    matches = 0; match = nil
    binding("search:" + text.replacingOccurrences(of: "\n", with: " "))
  }
  /// Ghostty counts from the newest line up, so "next" goes back in time.
  func searchNext(_ step: Int) { binding(step > 0 ? "navigate_search:next" : "navigate_search:previous") }
  func endSearch() { binding("end_search") }
  func found(total: Int) {
    guard total >= 0 else { return }
    matches = total
    if total > 0, match == nil { searchNext(1) }
    onSearch?(total, match)
  }
  func found(selected: Int) {
    match = selected >= 0 ? selected : nil
    onSearch?(matches, match)
  }

  // MARK: Dropped files

  private func files(_ info: NSDraggingInfo) -> [URL] {
    info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
  }
  override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { status.acceptsInput && !isRemote && !files(info).isEmpty ? .copy : [] }
  override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
    let files = files(info)
    guard status.acceptsInput, !isRemote, !files.isEmpty else { return false }
    window?.makeFirstResponder(self)
    send(files.map(\.path.shellQuoted).joined(separator: " ") + " ")
    return true
  }

  /// Saves a copied picture, such as a screenshot, and returns its path.
  private func savePicture(_ board: NSPasteboard) -> String? {
    guard let attachments, let data = board.data(forType: .png) ?? board.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }),
      data.count <= 20 << 20 else { return nil }
    let file = attachments.appendingPathComponent(UUID().uuidString.lowercased() + ".png")
    try? FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) ? file.path : nil
  }

  func completePaste(_ state: UnsafeMutableRawPointer?) -> Bool {
    guard let surface else { return false }
    let board = NSPasteboard.shared
    let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    if isRemote, !files.isEmpty || board.string(forType: .string) == nil && board.availableType(from: [.png, .tiff]) != nil {
      "".withCString { ghostty_surface_complete_clipboard_request(surface, $0, state, true) }
      DispatchQueue.main.async { [weak self] in
        guard let window = self?.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = L("Only text can be pasted here", "这里只能粘贴文字")
        alert.informativeText = L("This terminal runs on another computer, which cannot read files and pictures of this Mac.", "这个终端运行在另一台电脑上，读不到这台 Mac 里的文件和图片。")
        alert.beginSheetModal(for: window, completionHandler: nil)
      }
      return true
    }
    // Copied text that carries a picture of itself, as from a spreadsheet, is text.
    let text = files.isEmpty ? board.string(forType: .string) ?? savePicture(board)?.shellQuoted ?? "" : files.map(\.path.shellQuoted).joined(separator: " ")
    text.withCString { ghostty_surface_complete_clipboard_request(surface, $0, state, false) }
    return true
  }

  func confirmPaste(_ text: String, state: UnsafeMutableRawPointer?, request: ghostty_clipboard_request_e) {
    let finish = { [weak self] (accepted: Bool) in
      guard let surface = self?.surface else { return }
      (accepted ? text : "").withCString { ghostty_surface_complete_clipboard_request(surface, $0, state, true) }
    }
    // Programs in the terminal may not read the clipboard.
    guard request == GHOSTTY_CLIPBOARD_REQUEST_PASTE, let window else { return finish(false) }
    let alert = NSAlert()
    alert.messageText = L("Paste multiple lines?", "粘贴多行内容？")
    alert.informativeText = L("The text contains several lines and could run commands.", "内容有多行，粘贴后可能会直接执行命令。")
    alert.addButton(withTitle: L("Paste", "粘贴"))
    alert.addButton(withTitle: L("Cancel", "取消"))
    alert.beginSheetModal(for: window) { finish($0 == .alertFirstButtonReturn) }
  }

  // MARK: Keyboard

  override func keyDown(with event: NSEvent) {
    guard let surface, status.acceptsInput else { return }
    let composing = hasMarkedText()
    var key = event.ghosttyKey(event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS)
    let option = event.modifierFlags.contains(.option)
    let meta = option && !composing && ghostty_surface_key_translation_mods(surface, key.mods).rawValue & GHOSTTY_MODS_ALT.rawValue == 0
    let text: String
    if meta {
      // AppKit would turn ⌥B into ∫ and ⌥E into a dead key. Let Ghostty
      // encode the modifier using the keyboard protocol of the running TUI.
      text = event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.option)) ?? ""
    } else {
      keyText = ""
      interpretKeyEvents([event])
      text = keyText ?? ""
      keyText = nil
    }
    if composing || hasMarkedText() {
      if text.isEmpty {
        // The input method used this key; Ghostty only needs to know it is held.
        key.mods = GHOSTTY_MODS_NONE
        key.composing = true
        _ = ghostty_surface_key(surface, key)
      } else {
        send(text)
        if hasMarkedText() { showPreedit() }
      }
      return
    }
    key.consumed_mods = ghostty_input_mods_e(key.mods.rawValue & (GHOSTTY_MODS_SHIFT.rawValue | (meta ? 0 : GHOSTTY_MODS_ALT.rawValue)))
    // AppKit uses private-use scalars for function keys, including arrows.
    if let first = text.unicodeScalars.first, first.value >= 0x20, first.value != 0x7f, !(0xf700...0xf8ff).contains(first.value) {
      text.withCString { key.text = $0; _ = ghostty_surface_key(surface, key) }
    } else {
      _ = ghostty_surface_key(surface, key)
    }
  }

  override func keyUp(with event: NSEvent) {
    if let surface, status.acceptsInput { _ = ghostty_surface_key(surface, event.ghosttyKey(GHOSTTY_ACTION_RELEASE)) }
  }

  override func flagsChanged(with event: NSEvent) {
    guard let surface, !hasMarkedText() else { return }
    let flag: NSEvent.ModifierFlags
    switch event.keyCode {
    case 0x39: flag = .capsLock
    case 0x38, 0x3C: flag = .shift
    case 0x3B, 0x3E: flag = .control
    case 0x3A, 0x3D: flag = .option
    case 0x37, 0x36: flag = .command
    default: return
    }
    _ = ghostty_surface_key(surface, event.ghosttyKey(event.modifierFlags.contains(flag) ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE))
  }

  // Ghostty encodes keys that produce no text.
  override func doCommand(by selector: Selector) {}

  func send(_ text: String) {
    if let surface, status.acceptsInput { text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) } }
  }

  // MARK: NSTextInputClient

  private static func plain(_ value: Any) -> String { (value as? NSAttributedString)?.string ?? value as? String ?? "" }

  private func showPreedit() {
    if let surface { marked.withCString { ghostty_surface_preedit(surface, $0, UInt(marked.utf8.count)) } }
  }

  func insertText(_ value: Any, replacementRange: NSRange) {
    unmarkText()
    let text = Self.plain(value)
    if keyText != nil { keyText! += text } else { send(text) }
  }

  func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
    guard status.acceptsInput else { return }
    marked = Self.plain(value)
    let length = marked.utf16.count
    let location = selectedRange.location == NSNotFound ? length : min(selectedRange.location, length)
    markedSelection = NSRange(location: location, length: min(selectedRange.length, length - location))
    showPreedit()
  }

  func unmarkText() {
    guard !marked.isEmpty else { return }
    marked = ""
    markedSelection = NSRange(location: 0, length: 0)
    showPreedit()
  }

  func hasMarkedText() -> Bool { !marked.isEmpty }
  func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
  func selectedRange() -> NSRange { markedSelection }
  func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
  func characterIndex(for point: NSPoint) -> Int { NSNotFound }
  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    guard let surface, let window else { return .zero }
    var x = 0.0, y = 0.0, width = 1.0, height = 16.0
    ghostty_surface_ime_point(surface, &x, &y, &width, &height)
    return window.convertToScreen(convert(NSRect(x: x, y: y, width: width, height: height), to: nil))
  }

  // MARK: Accessibility

  override func accessibilityValue() -> Any? { visibleText }
  override func isAccessibilityFocused() -> Bool { window?.firstResponder === self }
  override func setAccessibilityFocused(_ focused: Bool) { if focused { window?.makeFirstResponder(self) } }

  var visibleText: String {
    guard let surface else { return "" }
    var selection = ghostty_selection_s()
    selection.top_left.tag = GHOSTTY_POINT_VIEWPORT
    selection.top_left.coord = GHOSTTY_POINT_COORD_TOP_LEFT
    selection.bottom_right.tag = GHOSTTY_POINT_VIEWPORT
    selection.bottom_right.coord = GHOSTTY_POINT_COORD_BOTTOM_RIGHT
    var text = ghostty_text_s()
    guard ghostty_surface_read_text(surface, selection, &text) else { return "" }
    defer { ghostty_surface_free_text(surface, &text) }
    return String(decoding: UnsafeRawBufferPointer(start: text.text, count: Int(text.text_len)), as: UTF8.self)
  }
}

private extension NSEvent {
  var ghosttyMods: ghostty_input_mods_e {
    var raw = GHOSTTY_MODS_NONE.rawValue
    if modifierFlags.contains(.shift) { raw |= GHOSTTY_MODS_SHIFT.rawValue }
    if modifierFlags.contains(.control) { raw |= GHOSTTY_MODS_CTRL.rawValue }
    if modifierFlags.contains(.option) { raw |= GHOSTTY_MODS_ALT.rawValue }
    if modifierFlags.contains(.command) { raw |= GHOSTTY_MODS_SUPER.rawValue }
    if modifierFlags.contains(.capsLock) { raw |= GHOSTTY_MODS_CAPS.rawValue }
    if modifierFlags.rawValue & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { raw |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
    if modifierFlags.rawValue & UInt(NX_DEVICERCTLKEYMASK) != 0 { raw |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
    if modifierFlags.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0 { raw |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
    if modifierFlags.rawValue & UInt(NX_DEVICERCMDKEYMASK) != 0 { raw |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
    return ghostty_input_mods_e(raw)
  }

  func ghosttyKey(_ action: ghostty_input_action_e) -> ghostty_input_key_s {
    var key = ghostty_input_key_s()
    key.action = action
    key.keycode = UInt32(keyCode)
    key.mods = ghosttyMods
    if type == .keyDown || type == .keyUp { key.unshifted_codepoint = characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0 }
    return key
  }
}

private extension String {
  var shellQuoted: String {
    let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-/:@~")
    if !isEmpty, unicodeScalars.allSatisfy(safe.contains) { return self }
    return "'" + replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}
