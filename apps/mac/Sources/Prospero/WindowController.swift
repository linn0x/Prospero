import AppKit
import ProsperoKit
import SwiftUI

final class MainWindow: NSWindow {
  /// An agent that clicks or types in a page must not get the keyboard: the
  /// user may be typing in a terminal at that moment.
  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    if let web = responder as? BrowserWebView, web.agents > 0, firstResponder !== web { return false }
    return super.makeFirstResponder(responder)
  }
  /// Tab in the last field of a page would go on to the next view.
  override func selectKeyView(following view: NSView) { if (view as? BrowserWebView)?.agents ?? 0 == 0 { super.selectKeyView(following: view) } }
  override func selectKeyView(preceding view: NSView) { if (view as? BrowserWebView)?.agents ?? 0 == 0 { super.selectKeyView(preceding: view) } }

  /// Keeps the traffic lights level with the tabs.
  override func layoutIfNeeded() { super.layoutIfNeeded(); placeButtons() }
  func placeButtons() {
    for (index, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
      guard let button = standardWindowButton(kind), let area = button.superview else { continue }
      let origin = NSPoint(x: 14 + CGFloat(index) * 23, y: area.bounds.height - 23 - button.frame.height / 2)
      if button.frame.origin != origin { button.setFrameOrigin(origin) }
    }
  }
}

final class WindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
  let model: WindowModel
  private var root: RootView!
  private var sidebar: Sidebar { root.sidebar }
  private var content: ContentView { root.content }
  private var watcher: Watcher?
  private var palette: Palette?

  init(app: AppModel, layout: WindowLayout, order: Int) {
    model = WindowModel(app: app, layout: layout)
    let window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
      styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init(window: window)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.minSize = NSSize(width: 640, height: 400)
    window.tabbingMode = .disallowed
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.autorecalculatesKeyViewLoop = false
    window.center()
    if !window.setFrameAutosaveName(order == 0 ? "main" : "") || order > 0, let front = app.front?.window, front !== window {
      window.setFrameOrigin(NSPoint(x: front.frame.minX + 28, y: front.frame.minY - 28))
    }
    rebuild()
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  /// Also after the language or tint changed. Terminals attach again.
  func rebuild() {
    palette?.close()
    watcher?.stop()
    root?.content.host.closeAll()
    root = RootView(model)
    window?.backgroundColor = Theme.canvas
    window?.contentView = root
    window?.initialFirstResponder = root.content
    (window as? MainWindow)?.placeButtons()
    watcher = Watcher { [weak self] in self?.update() }
  }

  private func update() {
    let name = model.settings != nil ? L("Settings", "设置") : model.session.map { "\($0.label) — \(model.app.projectName($0.workspace))" } ?? model.current.flatMap(model.app.name) ?? "Prospero"
    if window?.title != name { window?.title = name }
    // A new terminal must see its final size, or its session is resized twice.
    root.update()
    window?.layoutIfNeeded()
    content.update()
  }

  func dim(_ on: Bool) { root.dim(on) }
  func terminal(_ id: String) -> TerminalView? { content.host.terminal(id) }
  func setTerminalFont(_ size: Double) { content.host.setFont(size) }

  func focusTerminal() {
    if window?.firstResponder is NSText { window?.makeFirstResponder(nil) }
    content.host.takeFocus()
  }

  // MARK: Window

  func windowDidBecomeKey(_ notification: Notification) {
    if let current = model.current { model.app.markRead(current) }
    content.host.takeFocus()
  }
  func windowDidResize(_ notification: Notification) {
    (window as? MainWindow)?.placeButtons()
    let width = window?.frame.width ?? 0
    if width <= 1080, !model.narrow { model.narrow = true } else if width >= 1320, model.narrow { model.narrow = false }
  }
  func windowDidExitFullScreen(_ notification: Notification) { (window as? MainWindow)?.placeButtons() }
  func windowWillClose(_ notification: Notification) {
    palette?.close()
    watcher?.stop()
    model.app.closed(self)
    content.host.closeAll()
  }

  // MARK: Commands

  /// Holding a shortcut must not open or close one thing after another.
  private var repeating: Bool { NSApp.currentEvent?.type == .keyDown && NSApp.currentEvent?.isARepeat == true }

  @objc func newTerminal(_ sender: Any?) { if !repeating { model.newTerminal() } }
  @objc func newSession(_ sender: Any?) { if !repeating { newSession(in: nil) } }
  @objc func splitRight(_ sender: Any?) { if !repeating { model.split(.right) } }
  @objc func splitDown(_ sender: Any?) { if !repeating { model.split(.down) } }
  @objc func newBrowser(_ sender: Any?) {
    if repeating { return }
    model.newPage()
    DispatchQueue.main.async { [self] in content.host.browserPane?.editAddress() }
  }
  private var page: BrowserPage? { model.current.flatMap { model.app.browser.pages[$0] } }
  @objc func editAddress(_ sender: Any?) { content.host.browserPane?.editAddress() }
  @objc func reloadPage(_ sender: Any?) { if !repeating { page?.reload() } }
  @objc func pageBack(_ sender: Any?) { page?.web.goBack() }
  @objc func pageForward(_ sender: Any?) { page?.web.goForward() }
  @objc func find(_ sender: Any?) { if model.settings == nil { content.host.currentPane?.showFind() } }
  @objc func findNext(_ sender: Any?) { content.host.currentPane?.findNext(1) }
  @objc func findPrevious(_ sender: Any?) { content.host.currentPane?.findNext(-1) }
  @objc func goBack(_ sender: Any?) { model.go(-1) }
  @objc func goForward(_ sender: Any?) { model.go(1) }
  @objc func showArchived(_ sender: Any?) { showPalette(.archived) }
  /// Disabled, these leave their keys to the terminal.
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(editAddress(_:)), #selector(reloadPage(_:)): page != nil
    case #selector(pageBack(_:)): page?.canGoBack == true
    case #selector(pageForward(_:)): page?.canGoForward == true
    case #selector(find(_:)): content.host.currentPane != nil
    case #selector(findNext(_:)), #selector(findPrevious(_:)): content.host.currentPane?.finder != nil
    case #selector(goBack(_:)): model.canGo(-1)
    case #selector(goForward(_:)): model.canGo(1)
    default: true
    }
  }
  @objc func closePane(_ sender: Any?) {
    if repeating { return }
    if model.settings != nil { model.settings = nil } else if let current = model.current { model.close(current) } else { window?.performClose(nil) }
  }
  @objc func archiveSession(_ sender: Any?) { if !repeating, let session = model.session { model.app.setArchived(session, true) } }
  @objc func renameSession(_ sender: Any?) { if !repeating, let session = model.session { model.app.rename(session, in: window) } }
  @objc func nextTab(_ sender: Any?) { model.step(1) }
  @objc func previousTab(_ sender: Any?) { model.step(-1) }
  @objc func selectTab(_ sender: NSMenuItem) { model.select(index: sender.tag) }
  @objc func focusPane(_ sender: NSMenuItem) { model.focus([PaneTree.Edge.left, .right, .up, .down][sender.tag]) }
  @objc func toggleFocusMode(_ sender: Any?) { if !repeating { model.focusMode.toggle() } }
  @objc func switchSidebar(_ sender: Any?) {
    if repeating { return }
    model.setSidebar(shown: model.focusMode || model.rail)
  }
  @objc func showSettings(_ sender: Any?) { model.focusMode = false; model.settings = model.settings ?? .general }
  @objc func searchSessions(_ sender: Any?) {
    model.setSidebar(shown: true)
    update()
    sidebar.focusSearch()
  }
  @objc func commandPalette(_ sender: Any?) { showPalette(.commands) }
  @objc func quickOpen(_ sender: Any?) { showPalette(.open) }

  private func showPalette(_ mode: Palette.Mode) {
    guard !repeating, let window, window.attachedSheet == nil else { return }
    if let palette, palette.isVisible { return palette.close() }
    let new = Palette(self, mode)
    palette = new
    new.present(over: window)
  }

  func newSession(in project: String?) {
    guard let window, window.attachedSheet == nil else { return }
    let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    let form = NewSessionForm(app: model.app, project: project ?? model.workspace ?? "",
      done: { [weak self, weak sheet] session in
        if let sheet { self?.window?.endSheet(sheet) }
        if let session { self?.model.open(session.id) }
        self?.focusTerminal()
      })
    sheet.contentViewController = NSHostingController(rootView: form)
    window.beginSheet(sheet)
  }
}

/// The floating sidebar, the line that resizes it, and the rest.
final class RootView: Surface {
  static let rail: CGFloat = 88
  private let model: WindowModel
  private let canvas = Canvas()
  let sidebar: Sidebar
  let content: ContentView
  private lazy var handle = SidebarHandle(model)
  private var scrim: Surface?
  func color(behind view: NSView) -> NSColor { canvas.color(at: canvas.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), from: view)) }
  func dim(_ on: Bool) {
    scrim?.removeFromSuperview()
    scrim = on ? Surface(Theme.scrim) : nil
    if let scrim { scrim.frame = bounds; addSubview(scrim) }
  }

  init(_ model: WindowModel) {
    self.model = model
    sidebar = Sidebar(model)
    content = ContentView(model)
    super.init(Theme.canvas)
    [canvas, sidebar.view, content, handle].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  private var width: CGFloat {
    if model.focusMode { return 0 }
    if model.rail { return Self.rail }
    return min(max(200, model.app.preferences.values.sidebarWidth), 420, max(200, bounds.width - 480)).rounded()
  }
  func update() {
    // Without animation the terminal is resized once, not on every frame.
    if sidebar.view.frame.width != width || sidebar.view.isHidden != model.focusMode { needsLayout = true }
    handle.isHidden = model.focusMode
  }
  override func layout() {
    super.layout()
    let width = width
    canvas.frame = bounds
    scrim?.frame = bounds
    sidebar.view.isHidden = model.focusMode
    if width > 0 { sidebar.view.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height) }
    content.frame = NSRect(x: width, y: 0, width: bounds.width - width, height: bounds.height)
    handle.frame = NSRect(x: width - 6, y: 9, width: 8, height: max(0, bounds.height - 18))
  }
}

/// Drag to resize, further in to collapse; a double click restores the width.
private final class SidebarHandle: NSView {
  private let model: WindowModel
  init(_ model: WindowModel) { self.model = model; super.init(frame: .zero); toolTip = L("Resize the sidebar", "调整侧栏宽度") }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var mouseDownCanMoveWindow: Bool { false }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
  override func mouseDown(with event: NSEvent) {
    if event.clickCount == 2 { model.app.preferences.values.sidebarWidth = 240; model.setSidebar(shown: true) }
  }
  override func mouseDragged(with event: NSEvent) {
    let x = event.locationInWindow.x
    if x < 144 { if !model.rail { model.setSidebar(shown: false) }; return }
    if model.rail { model.setSidebar(shown: true) }
    let width = Double(min(max(200, x), 420).rounded())
    if model.app.preferences.values.sidebarWidth != width { model.app.preferences.values.sidebarWidth = width }
  }
}

/// Tabs and tools above, panes below.
final class ContentView: NSView {
  /// From the edge of the content to a terminal.
  static let insets = NSEdgeInsets(top: 45, left: 9, bottom: 9, right: 9)
  private let model: WindowModel
  let host: PaneHost
  private let tabs: TabStrip
  private let tools: Toolbar
  private let card = Surface(.clear, line: Theme.edge, radius: Corner.radius)
  private let corners = [Corner(right: false, bottom: false), Corner(right: true, bottom: false), Corner(right: false, bottom: true), Corner(right: true, bottom: true)]
  private let empty = NSStackView()
  private let request: BrowserRequestBar
  private var settings: NSView?

  init(_ model: WindowModel) {
    self.model = model
    host = PaneHost(model)
    tabs = TabStrip(model)
    tools = Toolbar(model)
    request = BrowserRequestBar(model.app.browser)
    super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
    empty.orientation = .vertical
    empty.spacing = 10
    let title = NSTextField(labelWithString: L("No session open", "没有打开的会话"))
    title.font = .systemFont(ofSize: 15, weight: .medium)
    title.textColor = Theme.text
    let hint = NSTextField(labelWithString: L("⌘N new session   ⌘T new terminal   ⌘P open", "⌘N 新建会话   ⌘T 新建终端   ⌘P 打开"))
    hint.font = .systemFont(ofSize: 12)
    hint.textColor = Theme.muted
    let new = IconButton("plus", L("New Session", "新建会话"), title: L("New Session", "新建会话"), size: 14, font: .systemFont(ofSize: 13, weight: .medium), radius: 99, tint: Theme.text) { [weak self] in
      (self?.window?.windowController as? WindowController)?.newSession(nil)
    }
    new.widthAnchor.constraint(equalToConstant: new.wantedWidth + 8).isActive = true
    new.heightAnchor.constraint(equalToConstant: 30).isActive = true
    [title, hint, new].forEach(empty.addArrangedSubview)
    ([card, host] + corners + [empty, tabs, tools, request]).forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override var mouseDownCanMoveWindow: Bool { true }

  func update() {
    let page = model.settings != nil, blank = model.layout.tab == nil
    tabs.isHidden = model.focusMode || page
    tools.isHidden = tabs.isHidden
    host.update()
    tabs.update()
    tools.update()
    host.isHidden = blank || page
    corners.forEach { $0.isHidden = host.isHidden }
    card.fill = blank || page ? Theme.content : .clear
    empty.isHidden = !blank || page
    if page, settings == nil {
      let view = SettingsPage.make(model)
      settings = view
      addSubview(view)
      window?.makeFirstResponder(self)
    } else if !page, let view = settings {
      settings = nil
      view.removeFromSuperview()
      host.takeFocus()
    }
    // Every window shows it: the user may be looking at any of them.
    request.update()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let inner = Self.insets
    let page = settings != nil, top: CGFloat = page ? 8 : 44
    card.frame = NSRect(x: 8, y: top, width: max(0, bounds.width - 16), height: max(0, bounds.height - top - 8))
    tools.compact = bounds.width < 820
    let wide = tools.wantedWidth
    tools.frame = NSRect(x: bounds.width - 10 - wide, y: 6, width: wide, height: 32)
    tabs.frame = NSRect(x: 10, y: 6, width: max(0, bounds.width - 20 - wide - 6), height: 32)
    host.frame = NSRect(x: inner.left, y: inner.top, width: max(0, bounds.width - inner.left - inner.right), height: max(0, bounds.height - inner.top - inner.bottom))
    let r = Corner.radius
    for (index, corner) in corners.enumerated() {
      corner.frame = NSRect(x: index % 2 == 0 ? 8 : bounds.width - 8 - r, y: index < 2 ? 44 : bounds.height - 8 - r, width: r, height: r)
      corner.needsDisplay = true
    }
    settings?.frame = card.frame
    // Over the panes, not beside them, so terminals keep their size; at the
    // top, because the line being typed is usually at the bottom.
    request.frame = NSRect(x: 8, y: 44, width: max(0, bounds.width - 16), height: 48)
    let size = empty.fittingSize
    empty.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
  }
}
