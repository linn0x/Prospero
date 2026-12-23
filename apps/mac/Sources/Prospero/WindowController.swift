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
      let origin = NSPoint(x: 13 + CGFloat(index) * 20, y: area.bounds.height - (WindowController.barHeight + button.frame.height) / 2)
      if button.frame.origin != origin { button.setFrameOrigin(origin) }
    }
  }
}

final class WindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
  static let barHeight: CGFloat = 38
  let model: WindowModel
  private let sidebar: Sidebar
  private let content: ContentView
  private let split = NSSplitViewController()
  private var watcher: Watcher?
  private var palette: Palette?

  init(app: AppModel, layout: WindowLayout, order: Int) {
    model = WindowModel(app: app, layout: layout)
    sidebar = Sidebar(model)
    content = ContentView(model)
    let window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
      styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init(window: window)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.minSize = NSSize(width: 560, height: 360)
    window.tabbingMode = .disallowed
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.backgroundColor = Theme.content

    let side = NSSplitViewItem(sidebarWithViewController: sidebar)
    side.minimumThickness = 190
    side.maximumThickness = 420
    side.canCollapse = true
    side.isCollapsed = app.preferences.values.sidebarHidden
    side.allowsFullHeightLayout = true
    let page = NSViewController()
    page.view = content
    let main = NSSplitViewItem(viewController: page)
    main.minimumThickness = 320
    split.addSplitViewItem(side)
    split.addSplitViewItem(main)
    window.contentViewController = split
    window.setContentSize(NSSize(width: 1180, height: 760))
    window.autorecalculatesKeyViewLoop = false
    window.initialFirstResponder = content
    window.center()
    if !window.setFrameAutosaveName(order == 0 ? "main" : "") || order > 0, let front = app.front?.window, front !== window {
      window.setFrameOrigin(NSPoint(x: front.frame.minX + 28, y: front.frame.minY - 28))
    }
    split.splitView.setPosition(app.preferences.values.sidebarWidth, ofDividerAt: 0)
    NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split.splitView, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.sidebarMoved() }
    }
    watcher = Watcher { [weak self] in self?.update() }
    sidebarMoved()
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  private func update() {
    let name = model.session.map { "\($0.label) — \(model.app.projectName($0.workspace))" } ?? model.current.flatMap(model.app.name) ?? "Prospero"
    if window?.title != name { window?.title = name }
    let hidden = model.focusMode || model.app.preferences.values.sidebarHidden
    if split.splitViewItems[0].isCollapsed != hidden {
      // Without animation the terminal is resized once, not on every frame.
      split.splitViewItems[0].isCollapsed = hidden
      sidebarMoved()
    }
    // A new terminal must see its final size, or its session is resized twice.
    window?.layoutIfNeeded()
    content.update()
  }

  private func sidebarMoved() {
    let hidden = split.splitViewItems[0].isCollapsed
    content.leading = hidden ? 82 : 8
    if !hidden, window?.inLiveResize == false {
      let width = sidebar.view.frame.width
      if width >= 190, abs(width - model.app.preferences.values.sidebarWidth) >= 1 { model.app.preferences.values.sidebarWidth = width }
      if model.app.preferences.values.sidebarHidden, !model.focusMode { model.app.preferences.values.sidebarHidden = false }
    }
  }

  func focusTerminal() {
    if window?.firstResponder is NSText { window?.makeFirstResponder(nil) }
    content.host.takeFocus()
  }

  // MARK: Window

  func windowDidBecomeKey(_ notification: Notification) {
    if let current = model.current { model.app.markRead(current) }
    content.host.takeFocus()
  }
  func windowDidResize(_ notification: Notification) { (window as? MainWindow)?.placeButtons() }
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
  @objc func find(_ sender: Any?) { content.host.currentPane?.showFind() }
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
    if let current = model.current { model.close(current) } else { window?.performClose(nil) }
  }
  @objc func archiveSession(_ sender: Any?) { if !repeating, let session = model.session { model.app.setArchived(session, true) } }
  @objc func renameSession(_ sender: Any?) { if !repeating, let session = model.session { model.app.rename(session, in: window) } }
  @objc func nextTab(_ sender: Any?) { model.step(1) }
  @objc func previousTab(_ sender: Any?) { model.step(-1) }
  @objc func selectTab(_ sender: NSMenuItem) { model.select(index: sender.tag) }
  @objc func focusPane(_ sender: NSMenuItem) { model.focus([PaneTree.Edge.left, .right, .up, .down][sender.tag]) }
  @objc func toggleFocusMode(_ sender: Any?) { if !repeating { model.focusMode.toggle() } }
  @objc func toggleSidebar(_ sender: Any?) {
    if repeating { return }
    if model.focusMode { model.focusMode = false; model.app.preferences.values.sidebarHidden = false }
    else { model.app.preferences.values.sidebarHidden.toggle() }
  }
  @objc func searchSessions(_ sender: Any?) {
    if model.focusMode { model.focusMode = false }
    model.app.preferences.values.sidebarHidden = false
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

/// Tabs above, panes below.
final class ContentView: NSView {
  private let model: WindowModel
  let host: PaneHost
  private let tabs: TabStrip
  private let empty = NSStackView()
  private let request: BrowserRequestBar
  var leading: CGFloat = 8 { didSet { tabs.leading = leading } }

  init(_ model: WindowModel) {
    self.model = model
    host = PaneHost(model)
    tabs = TabStrip(model)
    request = BrowserRequestBar(model.app.browser)
    super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
    empty.orientation = .vertical
    empty.spacing = 10
    let title = NSTextField(labelWithString: L("No session open", "没有打开的会话"))
    title.font = .systemFont(ofSize: 17, weight: .medium)
    let hint = NSTextField(labelWithString: L("⌘T new terminal   ⌘N new session   ⌘P open", "⌘T 新建终端   ⌘N 新建会话   ⌘P 打开"))
    hint.textColor = .secondaryLabelColor
    empty.addArrangedSubview(title)
    empty.addArrangedSubview(hint)
    [host, empty, tabs, request].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  func update() {
    tabs.isHidden = model.focusMode
    host.update()
    tabs.update()
    host.isHidden = model.layout.tab == nil
    empty.isHidden = model.layout.tab != nil
    // Every window shows it: the user may be looking at any of them.
    request.update()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let bar = WindowController.barHeight
    tabs.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bar)
    host.frame = NSRect(x: 0, y: bar, width: bounds.width, height: max(0, bounds.height - bar))
    // Over the panes, not beside them, so terminals keep their size; at the
    // top, because the line being typed is usually at the bottom.
    request.frame = NSRect(x: 0, y: bar, width: bounds.width, height: 48)
    let size = empty.fittingSize
    empty.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
  }
}
