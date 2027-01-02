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
      let origin = NSPoint(x: 14 + CGFloat(index) * 23, y: area.bounds.height - 20 - button.frame.height / 2)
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
    root?.content.panel?.close()
    root = RootView(model)
    window?.isOpaque = !Theme.glass
    window?.backgroundColor = Theme.glass ? .clear : Theme.canvas
    window?.contentView = root
    window?.initialFirstResponder = root.content
    (window as? MainWindow)?.placeButtons()
    watcher = Watcher { [weak self] in self?.update() }
  }

  /// The shell can name the running program without renaming a saved session.
  func updateTitle() {
    var name = "Prospero"
    if let page = model.page { name = L("Settings", "设置") + " — " + page.title }
    else if let session = model.session { name = "\(session.label) — \(model.app.projectName(session.workspace))" }
    else if let current = model.current.flatMap(model.app.name) {
      name = current
      if model.isRemote, let workspace = model.workspace { name += " — " + model.app.projectName(workspace) }
    }
    if model.page == nil, let id = model.current, let title = terminal(id)?.programTitle, !title.isEmpty, title != model.app.name(id) {
      name += " — " + title
    }
    if window?.title != name { window?.title = name }
  }

  private func update() {
    updateTitle()
    // A new terminal must see its final size, or its session is resized twice.
    let slide = root.slide()
    root.update()
    window?.layoutIfNeeded()
    content.update()
    slide?()
  }

  func dim(_ on: Bool) { root.dim(on) }
  func terminal(_ id: String) -> TerminalView? { content.host.terminal(id) ?? (content.panel?.shell?.id == id ? content.panel?.shell?.terminal : nil) }
  func setTerminalFont(_ size: Double) { content.host.setFont(size); content.panel?.shell?.terminal?.setFont(size) }

  func focusTerminal() {
    if window?.firstResponder is NSText { window?.makeFirstResponder(nil) }
    content.host.takeFocus()
  }

  // MARK: Window

  func windowDidBecomeKey(_ notification: Notification) {
    model.app.markVisibleRead()
    content.host.takeFocus()
    (window?.firstResponder as? TerminalView)?.setFocus(true)
    if model.showsTools { model.tools?.refresh() }
  }
  func windowDidResignKey(_ notification: Notification) { (window?.firstResponder as? TerminalView)?.setFocus(false) }
  func windowDidResize(_ notification: Notification) {
    (window as? MainWindow)?.placeButtons()
    let width = window?.frame.width ?? 0
    if width <= 1080, !model.narrow { model.narrow = true } else if width >= 1320, model.narrow { model.narrow = false }
  }
  func windowDidExitFullScreen(_ notification: Notification) { (window as? MainWindow)?.placeButtons(); root.refit() }
  func windowDidEnterFullScreen(_ notification: Notification) { root.refit() }
  func windowWillClose(_ notification: Notification) {
    palette?.close()
    watcher?.stop()
    model.app.closed(self)
    content.host.closeAll()
    content.panel?.close()
  }

  // MARK: Commands

  /// Holding a shortcut must not open or close one thing after another.
  private var repeating: Bool { NSApp.currentEvent?.type == .keyDown && NSApp.currentEvent?.isARepeat == true }

  @objc func newTerminal(_ sender: Any?) { if !repeating { model.newTerminal() } }
  @objc func newSession(_ sender: Any?) { if !repeating { newSession(in: nil) } }
  @objc func splitRight(_ sender: Any?) { if !repeating { model.split(.right) } }
  @objc func splitDown(_ sender: Any?) { if !repeating { model.split(.down) } }
  @objc func newSwarm(_ sender: Any?) { if let folder = model.folder { SwarmForms.create(in: folder, self) } else { model.app.chooseProject(in: window) { SwarmForms.create(in: $0, self) } } }
  @objc func newBot(_ sender: Any?) { if !repeating { BotForms.create(self) } }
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
  @objc func find(_ sender: Any?) { if model.page == nil, !findInFile(.showFindInterface) { pane?.showFind() } }
  @objc func findNext(_ sender: Any?) { if !findInFile(.nextMatch) { pane?.findNext(1) } }
  @objc func findPrevious(_ sender: Any?) { if !findInFile(.previousMatch) { pane?.findNext(-1) } }

  // MARK: Tools

  /// The keyboard is in the tools panel.
  private var inTools: Bool { (window?.firstResponder as? NSView)?.enclosing(ToolsPanel.self) != nil }
  /// What finding applies to.
  private var pane: Pane? { inTools && model.dock.active == .terminal ? content.panel?.shell : content.host.currentPane }
  func showTool(_ tool: ToolsDock.Tool) {
    model.showTool(tool)
    update()
    content.panel?.focus(tool)
  }
  /// Every change of the project, on one page of the tools.
  func showReview() {
    model.showTool(.git)
    model.tools?.showReview()
    update()
  }
  private func findInFile(_ action: NSTextFinder.Action) -> Bool {
    guard inTools, let text = content.panel?.finder else { return false }
    let item = NSMenuItem()
    item.tag = action.rawValue
    if action == .showFindInterface { window?.makeFirstResponder(text) }
    text.performTextFinderAction(item)
    return true
  }
  private var file: FileDocument? { model.showsTools && model.tools?.showsFile == true ? model.tools?.selected : nil }
  @objc func saveFile(_ sender: Any?) { if let file { Task { await file.save() } } }
  @objc func toggleTools(_ sender: Any?) { if !repeating { model.toggleTools(); if !model.showsTools { content.host.takeFocus() } } }
  @objc func searchProject(_ sender: Any?) {
    if repeating || model.root == nil { return }
    showTool(.search)
  }
  func openFile(_ path: String, line: Int? = nil) { model.openFile(path, line: line) }
  /// From the keyboard: the file gets it.
  func openQuickly(_ path: String) {
    model.openFile(path)
    update()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in content.panel?.focusFile() }
  }

  func closeFile(_ file: FileDocument) {
    guard let tools = model.tools, let window, window.attachedSheet == nil else { return }
    let finish = { [self] in tools.close(file); if tools.selected == nil, inTools || window.firstResponder === window { content.host.takeFocus() } }
    guard file.dirty else { return finish() }
    let alert = NSAlert()
    alert.messageText = L("Save the changes to “\(ProjectPath.name(file.path))”?", "要保存对“\(ProjectPath.name(file.path))”的修改吗？")
    alert.informativeText = L("Your changes are lost if you do not save them.", "如果不保存，修改将会丢失。")
    alert.addButton(withTitle: L("Save", "保存"))
    alert.addButton(withTitle: L("Cancel", "取消"))
    alert.addButton(withTitle: L("Discard Changes", "放弃修改")).hasDestructiveAction = true
    alert.beginSheetModal(for: window) { answer in
      if answer == .alertThirdButtonReturn { finish() } else if answer == .alertFirstButtonReturn { Task { if await file.save() { finish() } } }
    }
  }

  func create(in tools: ProjectTools, at folder: String, folder makes: Bool) {
    if !folder.isEmpty { tools.setFolder(folder, open: true) }
    askName(makes ? L("New folder", "新建文件夹") : L("New file", "新建文件"), folder.isEmpty ? model.app.projectName(tools.root) : folder, "") { name in
      self.model.app.perform(makes ? L("Could not create the folder", "无法新建文件夹") : L("Could not create the file", "无法新建文件"), in: self.window) { _ in try await tools.create(ProjectPath.join(folder, name), folder: makes) }
    }
  }
  func rename(_ path: String, in tools: ProjectTools) {
    keepingEdits(under: path, in: tools) { [self] in
      askName(L("Rename", "重命名"), path, ProjectPath.name(path)) { name in
        self.model.app.perform(L("Could not rename", "无法重命名"), in: self.window) { _ in try await tools.rename(path, to: ProjectPath.join(ProjectPath.parent(path), name)) }
      }
    }
  }
  func trash(_ path: String, in tools: ProjectTools) {
    keepingEdits(under: path, in: tools) { [self] in
      confirm(L("Move to Trash", "移入回收站"), L("“\(path)” and its contents move to the Trash.", "将“\(path)”及其内容移入系统回收站。"), L("Move to Trash", "移入回收站")) {
        self.model.app.perform(L("Could not move to the Trash", "无法移入回收站"), in: self.window) { _ in try await tools.trash(path) }
      }
    }
  }
  private func keepingEdits(under path: String, in tools: ProjectTools, _ go: @escaping () -> Void) {
    guard tools.documents(under: path).contains(where: \.dirty) else { return go() }
    confirm(L("Unsaved changes", "有尚未保存的修改"), L("Continuing discards unsaved edits to the affected files. Cancel to save them first.", "继续会丢弃相关文件的未保存修改。你也可以取消，先保存文件。"), L("Discard and Continue", "放弃并继续"), go)
  }
  private func confirm(_ title: String, _ text: String, _ button: String, _ go: @escaping () -> Void) {
    guard let window, window.attachedSheet == nil else { return }
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    alert.addButton(withTitle: button).hasDestructiveAction = true
    alert.addButton(withTitle: L("Cancel", "取消"))
    // After the sheet has gone, so that the next one can open.
    alert.beginSheetModal(for: window) { answer in if answer == .alertFirstButtonReturn { DispatchQueue.main.async(execute: go) } }
  }
  private func askName(_ title: String, _ place: String, _ value: String, _ done: @escaping (String) -> Void) {
    guard let window, window.attachedSheet == nil else { return }
    let alert = NSAlert(), field = NSTextField(string: value)
    alert.messageText = title
    alert.informativeText = place
    field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
    field.setAccessibilityLabel(L("Name", "名称"))
    alert.accessoryView = field
    alert.addButton(withTitle: value.isEmpty ? L("Create", "创建") : L("Rename", "重命名"))
    alert.addButton(withTitle: L("Cancel", "取消"))
    alert.window.initialFirstResponder = field
    alert.beginSheetModal(for: window) { [self] answer in
      let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard answer == .alertFirstButtonReturn, name != value else { return }
      DispatchQueue.main.async { [self] in
        if ProjectPath.accepts(name: name) { return done(name) }
        let refused = NSAlert()
        refused.messageText = L("Enter a valid file or folder name", "请输入有效的文件或文件夹名称")
        refused.beginSheetModal(for: window)
      }
    }
  }
  @objc func goBack(_ sender: Any?) { model.go(-1) }
  @objc func goForward(_ sender: Any?) { model.go(1) }
  @objc func showArchived(_ sender: Any?) { showPalette(.archived) }
  /// Disabled, these leave their keys to the terminal.
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(editAddress(_:)), #selector(reloadPage(_:)): page != nil
    case #selector(pageBack(_:)): page?.canGoBack == true
    case #selector(pageForward(_:)): page?.canGoForward == true
    case #selector(saveFile(_:)): file?.dirty == true
    case #selector(toggleTools(_:)), #selector(searchProject(_:)): model.root != nil
    case #selector(find(_:)): pane != nil || inTools
    case #selector(findNext(_:)), #selector(findPrevious(_:)): inTools && content.panel?.finder != nil || pane?.finder != nil
    case #selector(goBack(_:)): model.canGo(-1)
    case #selector(renameSession(_:)), #selector(pinSession(_:)), #selector(archiveSession(_:)): model.session != nil
    case #selector(nextWaiting(_:)): waiting.contains { $0.id != model.current }
    case #selector(stepQuestion(_:)): (pane as? SessionPane)?.chat != nil
    case #selector(moveTab(_:)): model.layout.group.tabs.count > 1
    case #selector(goForward(_:)): model.canGo(1)
    default: true
    }
  }
  @objc func closePane(_ sender: Any?) {
    if repeating { return }
    if inTools, let file { return closeFile(file) }
    // The page where a session begins gives way to the tab behind it.
    if model.page != nil { model.page = nil } else if model.starting, model.layout.tab != nil { model.starting = false }
    else if let current = model.current { model.close(current) } else { window?.performClose(nil) }
  }
  @objc func archiveSession(_ sender: Any?) { if !repeating, let session = model.session { model.app.setArchived(session, true) } }
  @objc func renameSession(_ sender: Any?) { if !repeating, let session = model.session { model.app.rename(session, in: window) } }
  @objc func pinSession(_ sender: Any?) { if !repeating, let id = model.session?.id { model.app.togglePin(session: id) } }
  /// The sessions that wait for the user, one after the other.
  private var waiting: [Session] { let app = model.app; return app.sorted(app.store.sessions.values.filter { !$0.isArchived && $0.needsAttention }) }
  @objc func nextWaiting(_ sender: Any?) {
    let all = waiting
    guard !repeating, !all.isEmpty else { return }
    let here = all.firstIndex { $0.id == model.current }
    model.visit(all[here.map { ($0 + 1) % all.count } ?? 0].id)
  }
  @objc func nextTab(_ sender: Any?) { model.step(1) }
  @objc func previousTab(_ sender: Any?) { model.step(-1) }
  @objc func selectTab(_ sender: NSMenuItem) { model.select(index: sender.tag) }
  @objc func focusPane(_ sender: NSMenuItem) { model.focus([PaneTree.Edge.left, .right, .up, .down][sender.tag]) }
  @objc func stepQuestion(_ sender: NSMenuItem) { (pane as? SessionPane)?.chat?.step(sender.tag) }
  @objc func moveTab(_ sender: NSMenuItem) {
    guard let id = model.layout.tab?.id, let place = model.moveTab(id, by: sender.tag) else { return }
    say(L("Tab \(place) of \(model.layout.group.tabs.count)", "第 \(place) 个标签，共 \(model.layout.group.tabs.count) 个"))
  }
  func say(_ text: String) { if let window { NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]) } }
  @objc func toggleFocusMode(_ sender: Any?) { if !repeating { model.focusMode.toggle() } }
  @objc func switchSidebar(_ sender: Any?) {
    if repeating { return }
    model.setSidebar(shown: model.focusMode || model.rail)
  }
  @objc func showSettings(_ sender: Any?) { if model.page == nil { model.show(.general) } }
  @objc func showPage(_ sender: NSMenuItem) { model.show(Page.allCases[sender.tag]) }
  @objc func searchSessions(_ sender: Any?) {
    model.page = nil
    model.setSidebar(shown: true)
    update()
    sidebar.focusSearch()
  }
  @objc func commandPalette(_ sender: Any?) { showPalette(.commands) }
  @objc func openSession(_ sender: Any?) { showPalette(.open) }
  /// Files of the project in front; without one, sessions.
  @objc func quickOpen(_ sender: Any?) { showPalette(model.root == nil || model.app.store.sessions.values.allSatisfy { $0.workspace != model.root } ? .open : .files) }

  private func showPalette(_ mode: Palette.Mode) {
    guard !repeating, let window, window.attachedSheet == nil else { return }
    if let palette, palette.isVisible { return palette.close() }
    let new = Palette(self, mode)
    palette = new
    new.present(over: window)
  }

  func open(_ session: String) { model.find(session) }
  func chat(_ id: String) -> ChatView? { content.host.chat(id) }
  func newChild(of parent: Session) {
    showSheet { [model] close in NewSessionForm(app: model.app, parent: parent) { session in close(); if let session { model.open(session.id) } } }
  }
  /// No form: the page where it begins, with what was chosen last.
  func newSession(in project: String?, source: SourceChoice? = nil) {
    if let project, RemoteWorkspace.isRemote(project) { return model.app.newTerminal(in: project) { [model] in model.open($0) } }
    model.start()
    content.start.begin(in: project, source: source)
  }
  /// `make` gets what closes the sheet.
  func showSheet(_ make: (@escaping () -> Void) -> some View) {
    guard let window, window.attachedSheet == nil else { return }
    let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    sheet.appearance = window.effectiveAppearance
    if Theme.glass { sheet.isOpaque = false; sheet.backgroundColor = .clear }
    sheet.contentViewController = NSHostingController(rootView: make { [weak self, weak sheet] in
      if let sheet { self?.window?.endSheet(sheet) }
      DispatchQueue.main.async { self?.focusTerminal() }
    })
    window.beginSheet(sheet)
  }
}

/// The floating sidebar, the line that resizes it, and the rest.
final class RootView: Surface {
  /// One column of buttons, below the row of the title: the traffic lights are wider than that.
  static let rail: CGFloat = 52
  private let model: WindowModel
  private let canvas = Canvas()
  /// The desktop, blurred by the window server, under the sidebar only: every frame has to blend it.
  private let desktop = Theme.glass ? NSVisualEffectView() : nil
  let sidebar: Sidebar
  let content: ContentView
  private lazy var handle = SidebarHandle(model)
  private var scrim: Surface?
  func dim(_ on: Bool) {
    scrim?.removeFromSuperview()
    scrim = on ? Surface(Theme.scrim) : nil
    if let scrim { scrim.frame = bounds; addSubview(scrim) }
  }

  init(_ model: WindowModel) {
    self.model = model
    sidebar = Sidebar(model)
    content = ContentView(model)
    super.init(Theme.glass ? .clear : Theme.canvas)
    if let desktop {
      desktop.material = .hudWindow
      desktop.blendingMode = .behindWindow
      desktop.state = .active
      desktop.maskImage = Self.card
    }
    addSubview(canvas)
    if let desktop {
      addSubview(desktop)
      #if BENCH
      // A capture of one window leaves out what is behind it; this stands in for it.
      if let path = ProcessInfo.processInfo.environment["PROSPERO_BACKDROP"], let image = NSImage(contentsOfFile: path) {
        desktop.blendingMode = .withinWindow
        let paper = NSView()
        paper.wantsLayer = true
        paper.layer?.contents = image
        paper.layer?.contentsGravity = .resizeAspectFill
        paper.layer?.cornerRadius = 16
        paper.layer?.masksToBounds = true
        addSubview(paper, positioned: .below, relativeTo: desktop)
        self.paper = paper
      }
      #endif
    }
    // While it slides, the content passes under the sidebar.
    [content, sidebar.view, handle].forEach(addSubview)
  }
  #if BENCH
  private var paper: NSView?
  #endif
  /// The round shape of the sidebar, in any size.
  private static let card: NSImage = {
    let image = NSImage(size: NSSize(width: 33, height: 33), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: 16, yRadius: 16).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
    image.resizingMode = .stretch
    return image
  }()
  required init?(coder: NSCoder) { fatalError("not used") }

  // MARK: Sliding

  /// The sidebar on its way between its two widths, or out of the window for
  /// the focus mode. The rest has its final size at once, so terminals and
  /// conversations are laid out once; layers carry it from where it was.
  private struct Slide { var from: CGFloat, open: CGFloat, away: CGFloat, span: ClosedRange<CGFloat>, start: Double? }
  private var sliding: Slide?, link: CADisplayLink?
  /// What the layout goes by. AppKit lays a view out as soon as a model that
  /// its layout has read changes, and then there is no place left to start from.
  private struct Shape: Equatable {
    var rail = false, focused = false, tools = false
  }
  private var shape = Shape() { didSet { content.rail = shape.rail } }
  /// Other sessions or a page: they come at once, with all that is around them.
  private var scene: (tab: UUID?, page: Bool)?
  /// How far it is open, how wide it is drawn, and how much of it is outside.
  private var open: CGFloat = 1, shown: CGFloat = 0, away: CGFloat = 0
  #if BENCH
  /// Slow, to take pictures on the way; and how late its frames were.
  private static let time = 0.24 * (ProcessInfo.processInfo.environment["PROSPERO_SLOW"].flatMap(Double.init) ?? 1)
  private var gaps: [Double] = [], last = 0.0, began = 0.0
  #else
  private static let time = 0.24
  #endif
  private static func curve(_ x: Double) -> Double { 1 - pow(1 - min(1, max(0, x)), 3) }

  /// Call before the change is laid out, and what it returns after that.
  func slide() -> (() -> Void)? {
    let next = Shape(rail: model.rail, focused: model.focusMode, tools: model.showsTools)
    let place = (tab: model.tab?.id, page: model.page != nil)
    defer { if shape != next { shape = next; needsLayout = true }; scene = place }
    guard shape != next || scene.map({ $0 != place }) != false else { return nil }
    guard let scene, scene == place, let window, window.isVisible, !window.inLiveResize,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { stop(); return nil }
    #if BENCH
    began = CACurrentMediaTime()
    #endif
    let before = content.movers.map { ($0.view, Self.drift($0.view).map { [at = $0.at] in at + $0 } ?? $0.goal) }
    let hidden = content.bars.filter(\.isHidden)
    var span = content.span
    if let sliding, let start = sliding.start {
      let left = 1 - Self.curve((CACurrentMediaTime() - start) / Self.time), was = sliding.span
      span = span.lowerBound + (was.lowerBound - span.lowerBound) * left ... span.upperBound + (was.upperBound - span.upperBound) * left
    }
    sliding = Slide(from: shown, open: open, away: away, span: span, start: nil)
    content.isSliding = true
    return { [weak self] in
      guard let self else { return }
      window.layoutIfNeeded()
      let start = CACurrentMediaTime()
      sliding?.start = start
      let after = content.movers, left = (0...24).map { 1 - CGFloat(Self.curve(Double($0) / 24)) }, edge = content.span.lowerBound
      content.host.reveal(from: span.lowerBound - edge ... span.upperBound - edge, start: start, time: Self.time, left)
      #if BENCH
      gaps = [(start - began) * 1000]; last = start
      #endif
      before.forEach { $0.0.layer?.removeAnimation(forKey: Self.key) }
      for bar in hidden where !bar.isHidden {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = Self.time
        bar.layer?.add(fade, forKey: "fade")
      }
      for new in after {
        // Tools shown for the first time come from the edge of the window.
        let view = new.view
        guard let old = before.first(where: { $0.0 === view })?.1 ?? (view === content.panel ? bounds.width : nil), abs(old - new.goal) > 0.5 else { continue }
        let move = CAKeyframeAnimation(keyPath: "position.x")
        move.values = left.map { new.goal - new.at + (old - new.goal) * $0 }
        move.isAdditive = true
        move.duration = Self.time
        move.beginTime = view.layer?.convertTime(start, from: nil) ?? 0
        move.fillMode = .both
        move.isRemovedOnCompletion = false
        view.layer?.add(move, forKey: Self.key)
      }
      if link == nil { link = displayLink(target: self, selector: #selector(tick)); link?.add(to: .main, forMode: .common) }
      // A window that nobody sees gets no frames.
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.time + 0.1) { [weak self] in if let self, sliding?.start == start { stop() } }
    }
  }
  private static let key = "slide"
  private static func drift(_ view: NSView) -> CGFloat? {
    guard let layer = view.layer, layer.animation(forKey: key) != nil, let seen = layer.presentation() else { return nil }
    return seen.position.x - layer.position.x
  }
  private func stop() {
    link?.invalidate(); link = nil
    content.isSliding = false
    content.movers.forEach { $0.view.layer?.removeAnimation(forKey: Self.key) }
    if sliding != nil { sliding = nil; needsLayout = true }
  }
  @objc private func tick(_ link: CADisplayLink) {
    guard let start = sliding?.start else { return }
    #if BENCH
    let now = CACurrentMediaTime(); gaps.append((now - last) * 1000); last = now
    if link.targetTimestamp - start >= Self.time { print("[slide] layout and frames, ms:", gaps.map { String(Int($0.rounded())) }.joined(separator: " ")); fflush(stdout) }
    #endif
    if link.targetTimestamp - start >= Self.time { stop() } else { needsLayout = true }
  }

  private var width: CGFloat {
    shape.rail ? Self.rail : full
  }
  private var full: CGFloat {
    return min(max(200, model.app.preferences.values.sidebarWidth), 420, max(200, bounds.width - 480)).rounded()
  }
  func update() {
    // Without animation the terminal is resized once, not on every frame.
    if content.frame.minX != (shape.focused ? 0 : width) { needsLayout = true }
    handle.isHidden = shape.focused
  }
  /// Without traffic lights the strip may begin at the top.
  func refit() { needsLayout = true; content.needsLayout = true }
  override func layout() {
    super.layout()
    let final = width
    open = shape.rail ? 0 : 1
    shown = final
    away = shape.focused ? 1 : 0
    if let sliding {
      let done = sliding.start.map { Self.curve(((link?.targetTimestamp ?? $0) - $0) / Self.time) } ?? 0
      open = sliding.open + (open - sliding.open) * done
      shown = sliding.from + (final - sliding.from) * done
      away = sliding.away + (away - sliding.away) * done
    }
    let width = shown, left = -(width * away).rounded(), high = content.hasLights ? ContentView.insets.top : 8, top = high + (8 - high) * open
    sidebar.pose(open: open, full: full, top: top)
    canvas.frame = bounds
    if let desktop {
      desktop.isHidden = away == 1
      desktop.frame = NSRect(x: 8 + left, y: isFlipped ? top : 8, width: max(0, width - 8), height: max(0, bounds.height - top - 8))
      #if BENCH
      paper?.isHidden = away == 1
      paper?.frame = desktop.frame
      #endif
    }
    scrim?.frame = bounds
    sidebar.view.isHidden = away == 1
    sidebar.view.frame = NSRect(x: left, y: 0, width: width, height: bounds.height)
    let start = shape.focused ? 0 : final
    content.frame = NSRect(x: start, y: 0, width: bounds.width - start, height: bounds.height)
    handle.frame = NSRect(x: width - 6, y: isFlipped ? top + 1 : 9, width: 8, height: max(0, bounds.height - top - 10))
  }
}

/// Drag to resize, further in to collapse; a double click restores the width.
private final class SidebarHandle: Grip {
  init(_ model: WindowModel) {
    super.init(L("Resize the sidebar", "调整侧栏宽度"))
    let app = model.app
    var hidden = false
    spot = { model.rail ? 0 : app.preferences.values.sidebarWidth }
    range = { 200...420 }
    read = { $0.x }
    restore = { app.preferences.values.sidebarWidth = 240; model.setSidebar(shown: true) }
    move = { x in
      if x < 144 { if !model.rail { hidden = true; model.setSidebar(shown: false) }; return }
      if model.rail { hidden = false; model.setSidebar(shown: true) }
      let width = Double(min(max(200, x), 420).rounded())
      if app.preferences.values.sidebarWidth != width { app.preferences.values.sidebarWidth = width }
    }
    cancel = { before in
      if hidden { hidden = false; model.setSidebar(shown: true) }
      if before > 0 { app.preferences.values.sidebarWidth = before } else { model.setSidebar(shown: false) }
    }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
}

/// Tabs and tools above, panes below.
final class ContentView: NSView {
  /// From the edge of the content to a terminal.
  static let insets = NSEdgeInsets(top: 40, left: 8, bottom: 8, right: 8)
  /// Where the tabs begin when the traffic lights are in their row.
  private static let lights: CGFloat = 84 - RootView.rail
  private let model: WindowModel
  /// The sidebar is only a strip. The window's view says so, in time.
  var rail = false { didSet { if rail != oldValue { needsLayout = true } } }
  let host: PaneHost
  private let tabs: TabStrip
  private let tools: Toolbar
  let start: StartPage
  /// The way out of focus mode for whoever does not know the shortcut.
  private lazy var leave = IconButton("minimize-2", L("Exit Focus Mode (⌥⌘F)", "退出专注模式 (⌥⌘F)"), size: 14) { [model] in model.focusMode = false }
  private let request: BrowserRequestBar
  private var pageView: NSView?
  /// Made when it is first shown.
  private(set) var panel: ToolsPanel?
  private lazy var handle = ToolsHandle(model)

  init(_ model: WindowModel) {
    self.model = model
    host = PaneHost(model)
    tabs = TabStrip(model)
    tools = Toolbar(model)
    request = BrowserRequestBar(model.app.browser)
    start = StartPage(model)
    super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
    leave.isHidden = true
    start.isHidden = true
    [host, start, tabs, tools, leave, request].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override var mouseDownCanMoveWindow: Bool { true }

  private var showsTools = false
  /// Panes reach outside for a moment, and closed tools are still seen.
  var isSliding = false { didSet { if !isSliding { host.settle(); panel?.isHidden = !showsTools } } }
  /// Where the panes are, from left to right in the window.
  var span: ClosedRange<CGFloat> { let left = frame.minX + host.frame.minX; return left...left + host.frame.width }
  var bars: [NSView] { [tabs, tools] }
  var hasLights: Bool {
    #if BENCH
    if ProcessInfo.processInfo.environment["PROSPERO_FULL"] != nil { return false }
    #endif
    return window?.styleMask.contains(.fullScreen) != true
  }

  /// What moves when the sidebar or the tools change, each with the point that the eye
  /// follows: where its lines start. `goal` is where that belongs. Closed
  /// tools belong outside but stay where they are: AppKit empties views that
  /// are out of sight, and they are still seen on their way.
  var movers: [(view: NSView, at: CGFloat, goal: CGFloat)] {
    var all: [(view: NSView, at: CGFloat)] = []
    if !tabs.isHidden { all.append((tabs, frame.minX + tabs.frame.minX)) }
    if !start.isHidden { all.append((start, frame.minX + start.frame.midX)) }
    if !host.isHidden { all += host.movers.map { ($0.view, frame.minX + host.frame.minX + $0.anchor) } }
    let tools = panel.map { (view: $0 as NSView, at: frame.minX + $0.frame.minX, goal: showsTools ? frame.minX + $0.frame.minX : frame.maxX) }
    return all.map { ($0.view, $0.at, $0.at) } + (tools.map { [$0] } ?? [])
  }

  func update() {
    let page = model.page != nil, blank = model.tab == nil
    let head = model.hasHead
    tabs.isHidden = model.focusMode || page || head
    tools.isHidden = model.focusMode || page
    leave.isHidden = !model.focusMode || page
    host.update()
    tabs.update()
    tools.update()
    host.isHidden = blank || page
    let began = start.isHidden && blank && !page
    start.isHidden = !blank || page
    if began { start.appear() }
    if page, pageView == nil {
      let view = PageView.make(model)
      pageView = view
      addSubview(view)
      // The arrow keys go through the list of pages, wherever it is.
      window?.makeFirstResponder(model.rail ? view : (superview as? RootView)?.sidebar.pages ?? view)
    } else if !page, let view = pageView {
      pageView = nil
      view.removeFromSuperview()
      host.takeFocus()
    }
    let shown = model.showsTools
    if shown, panel == nil {
      let view = ToolsPanel(model)
      panel = view
      addSubview(handle, positioned: .below, relativeTo: request)
      addSubview(view, positioned: .below, relativeTo: request)
    }
    if let panel {
      if shown, !showsTools { model.tools?.refresh() }
      let closing = !shown && showsTools
      showsTools = shown
      if closing, let held = window?.firstResponder as? NSView, held.isDescendant(of: panel) { window?.makeFirstResponder(nil) }
      panel.isHidden = !shown && !isSliding
      // What is typed next belongs to the session, unless a field outside the tools has the keyboard.
      if closing, window?.firstResponder === window { host.takeFocus() }
      if shown { panel.update() }
    }
    // Every window shows it: the user may be looking at any of them.
    request.update()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let inner = Self.insets
    let page = pageView != nil, top: CGFloat = page && !rail ? 8 : inner.top
    let space = max(0, bounds.width - 16), shown = showsTools
    let fit = ToolsDock.width(model.toolsWide ? ToolsDock.most : model.app.preferences.values.toolsWidth, in: space)
    let aside = shown && !fit.over ? fit.width + ToolsDock.gap : 0, edge = bounds.width - 8 - aside
    if let panel {
      let seen = NSRect(x: bounds.width - 8 - fit.width, y: inner.top, width: fit.width, height: max(0, bounds.height - inner.top - 8))
      panel.frame = seen
      handle.frame = NSRect(x: seen.minX - 8, y: inner.top, width: 8, height: seen.height)
      handle.isHidden = !shown || fit.over
      if model.toolsOver != fit.over { DispatchQueue.main.async { [model] in model.toolsOver = fit.over } }
    }
    let wide = tools.wantedWidth
    tools.frame = NSRect(x: bounds.width - 8 - wide, y: 4, width: wide, height: 32)
    let first = rail && hasLights ? Self.lights : 8
    tabs.frame = NSRect(x: first, y: 4, width: max(0, bounds.width - 8 - first - wide - 6), height: 32)
    let over: CGFloat = model.hasHead ? 0 : inner.top
    // What the buttons at the right take from a head that is in the row of the title.
    let room = model.hasHead ? max(0, wide + 2 - aside) : 0
    if model.headRoom != room { DispatchQueue.main.async { [model] in if model.headRoom != room { model.headRoom = room } } }
    host.frame = NSRect(x: inner.left, y: over, width: max(0, edge - inner.left), height: max(0, bounds.height - over - inner.bottom))
    pageView?.frame = NSRect(x: 8, y: top, width: max(0, edge - 8), height: max(0, bounds.height - top - 8))
    // Over the panes, not beside them, so terminals keep their size; at the
    // top, because the line being typed is usually at the bottom.
    request.frame = NSRect(x: 8, y: 44, width: max(0, bounds.width - 16), height: 48)
    leave.frame = NSRect(x: bounds.width - 40, y: 6, width: 28, height: 28)
    start.frame = NSRect(x: 8, y: inner.top, width: max(0, edge - 8), height: max(0, bounds.height - inner.top - 8))
  }
}
