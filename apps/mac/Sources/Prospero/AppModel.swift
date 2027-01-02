import AppKit
import Observation
import ProsperoKit
import SwiftUI

/// Shared by every window: the daemon's data, this Mac's preferences, and the
/// actions that change them.
@MainActor @Observable
final class AppModel {
  let store: SessionStore
  let preferences: Preferences
  @ObservationIgnored private(set) var browser: Browser!
  @ObservationIgnored let home: URL
  @ObservationIgnored let endpoint: @Sendable () -> DaemonEndpoint?
  @ObservationIgnored private(set) var windows: [WindowController] = []
  @ObservationIgnored private var daemon: DaemonProcess!
  private(set) var daemonState = DaemonProcess.State.idle
  @ObservationIgnored private(set) var attention: Attention?
  @ObservationIgnored private var watchers: [Watcher] = []
  @ObservationIgnored private var known: [String: (open: [String], revision: Int64)] = [:]
  @ObservationIgnored private var publishing: [String: Int] = [:]

  init(home: URL) {
    let endpoint: @Sendable () -> DaemonEndpoint? = { DaemonEndpoint.read(home: home) }
    self.endpoint = endpoint
    self.home = home
    store = SessionStore(locate: endpoint)
    preferences = Preferences(home: home)
    browser = Browser(app: self, home: home)
    let bundled = ProcessInfo.processInfo.environment["PROSPERO_APP_DAEMON"].map { URL(fileURLWithPath: $0) }
      ?? Bundle.main.resourceURL?.appendingPathComponent("runtime/prosperod-rs")
    daemon = DaemonProcess(folder: home.appendingPathComponent("daemon"), binary: bundled, locate: endpoint)
    daemon.onChange = { [weak self] in self?.daemonState = $0 }
  }

  func start() {
    // Before any session starts: agents learn of the browser from its file.
    browser.start(folder: home.appendingPathComponent("daemon"))
    store.start()
    swarms.start()
    bots.start()
    attention = Attention(self)
    Task { [weak self] in
      // A daemon that is only restarting comes back by itself.
      var away = self?.endpoint() == nil ? 2 : 0
      while let self {
        if case .offline = store.link { away += 1 } else { away = 0 }
        if away > 2, preferences.values.startsDaemon, !daemon.halted { await ensureDaemon(now: false) }
        try? await Task.sleep(for: .seconds(away == 2 ? 0.2 : 1))
      }
    }
    Task { [weak self] in
      while self?.store.link != .online { try? await Task.sleep(for: .seconds(1)); if self == nil { return } }
      self?.offerUpdate()
      await self?.providers.readSources()
      // Menus tell sessions on an API from those on a subscription.
      if self?.providers.sources?.isEmpty != false { try? await Task.sleep(for: .seconds(5)) }
      // Usage follows by itself, so both are there when they are looked at.
      await self?.providers.readAccounts()
    }
    watchers = [
      Watcher { [weak self] in self?.mergeTabs() },
    ]
  }

  func stop() {
    browser.stop()
    daemon.stop()
    preferences.save()
  }

  // MARK: Background service

  private func ensureDaemon(now: Bool) async {
    await daemon.ensure(now: now)
    if daemon.state == .idle, store.link != .online, endpoint() != nil { store.stop(); store.start() }
  }
  func startDaemon() {
    if daemon.binary == nil, endpoint() == nil {
      return perform(L("Could not start the background service", "无法启动后台服务")) { _ in }
    }
    Task { await ensureDaemon(now: true) }
  }
  /// Only a service that this app started; it stays off until started again.
  var ownsDaemon: Bool { daemon.owned }
  func stopDaemon() { Task { await daemon.halt() } }
  func daemonLog() -> String { daemon.log }
  func clearDaemonLog() throws { try daemon.clearLog() }
  /// The app was replaced while the service of the one before went on.
  private func offerUpdate() {
    guard daemon.isOutdated, let window = (front ?? windows.first)?.window, window.attachedSheet == nil else { return }
    let alert = NSAlert()
    alert.messageText = L("The background service is from another version", "后台服务是另一个版本")
    alert.informativeText = L("Some features need the service that comes with this version. Terminals keep running while it restarts; a conversation that is answering right now is interrupted.", "部分功能需要此版本自带的服务。重启时终端会继续运行，正在回答的对话会被打断。")
    alert.addButton(withTitle: L("Restart Service", "重启服务"))
    alert.addButton(withTitle: L("Later", "稍后")).keyEquivalent = "\u{1b}"
    alert.beginSheetModal(for: window) { [weak self] in if $0 == .alertFirstButtonReturn { self?.restartDaemon() } }
  }
  /// Restarting it would bring the version of this app.
  var daemonIsOutdated: Bool { store.link == .online && daemon.isOutdated }
  func restartDaemon() { Task { await daemon.restart(); if store.link != .online { store.stop(); store.start() } } }

  var daemonStatus: String {
    switch (store.link, daemonState) {
    case (.online, _): L("Connected", "已连接")
    case (_, .starting): L("Starting…", "正在启动…")
    case (_, .failed): L("Could not start", "启动失败")
    case (.connecting, _): L("Connecting…", "正在连接…")
    case (.offline, _): L("Offline", "离线")
    }
  }
  /// Asks before something that cannot be undone.
  func confirm(_ title: String, _ about: String, _ action: String, in window: NSWindow? = nil, _ done: @escaping @MainActor () -> Void) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = about
    // Return must not delete anything.
    let button = alert.addButton(withTitle: action)
    button.hasDestructiveAction = true
    button.keyEquivalent = ""
    alert.addButton(withTitle: L("Cancel", "取消")).keyEquivalent = "\u{1b}"
    guard let window = window ?? front?.window else { if alert.runModal() == .alertFirstButtonReturn { done() }; return }
    alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { done() } }
  }
  @ObservationIgnored private(set) lazy var providers = Providers(self)
  @ObservationIgnored private(set) lazy var remotes = Remotes(self)
  @ObservationIgnored private(set) lazy var swarms = Swarms(self)
  @ObservationIgnored private(set) lazy var bots = Bots(self)
  var daemonProblem: String? { if case .failed(let reason) = daemonState { reason } else { nil } }

  // MARK: Project tools

  @ObservationIgnored private var projectTools: [String: ProjectTools] = [:]
  /// Made when the panel first opens; kept, because it may hold edits.
  func tools(_ root: String) -> ProjectTools {
    projectTools[root] ?? { let new = ProjectTools(root: root, app: self); projectTools[root] = new; return new }()
  }
  var unsavedFiles: [FileDocument] { projectTools.values.flatMap(\.unsaved) }

  // MARK: Appearance

  /// Listens for the system's wish for solid surfaces.
  @ObservationIgnored private var solid: (any NSObjectProtocol)?

  func applyAppearance() {
    let values = preferences.values
    Language.set(values.language)
    Theme.set(tint: values.tint, glass: values.glass, font: values.interfaceFont)
    ChatStyle.base = values.conversationFontSize
    if solid == nil {
      solid = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { let was = Theme.glass; self?.applyAppearance(); if Theme.glass != was { self?.windows.forEach { $0.rebuild() } } }
      }
    }
    if Ghostty.fonts.isEmpty { Ghostty.fonts = values.terminalFont }
    Ghostty.mouseSelects = values.terminalMouseSelects
    Ghostty.size = values.terminalFontSize
    NSApp.appearance = values.theme == "light" ? NSAppearance(named: .aqua) : values.theme == "dark" ? NSAppearance(named: .darkAqua) : nil
  }
  func appearanceChanged(rebuild: Bool) {
    applyAppearance()
    guard rebuild else { return }
    MainMenu.install()
    windows.forEach { $0.rebuild() }
  }

  func attachments(_ session: String) -> URL { home.appendingPathComponent("desktop/terminal-attachments/\(session)") }

  // MARK: Windows

  var front: WindowController? {
    windows.first { $0.window?.isKeyWindow == true } ?? windows.first { $0.window?.isMainWindow == true } ?? windows.first
  }

  @discardableResult
  func openWindow(_ layout: WindowLayout = WindowLayout()) -> WindowController {
    let controller = WindowController(app: self, layout: layout, order: windows.count)
    windows.append(controller)
    browser.sync(windows.map(\.model.layout))
    controller.showWindow(nil)
    return controller
  }

  @discardableResult
  func showWindow() -> WindowController {
    let window = front ?? openWindow(preferences.values.windows.first ?? WindowLayout())
    NSApp.activate(ignoringOtherApps: true)
    window.window?.makeKeyAndOrderFront(nil)
    return window
  }

  func closed(_ window: WindowController) {
    windows.removeAll { $0 === window }
    // Closing the last window leaves its layout for the next launch.
    if !windows.isEmpty { saveWindows() }
  }

  func saveWindows() {
    let layouts = windows.map(\.model.layout)
    browser.sync(layouts)
    preferences.values.windows = layouts
  }

  func name(_ id: String) -> String? { store.sessions[id]?.label ?? browser.pages[id]?.name ?? swarms.pane(id)?.title ?? bots.pane(id)?.name ?? remotes.name(id) }

  /// Sessions that a swarm or a Bot runs are reached through it.
  func isInner(_ session: Session) -> Bool { swarms.owns(session) || bots.owns(session) }
  /// Who such a session is, and where.
  func inner(_ session: Session) -> (name: String, group: String)? { swarms.member(session).map { ($0.name, $0.swarm.title) } ?? bots.words(session) }

  /// A session in the front window, or any window that shows it.
  func reveal(_ id: String) {
    let controller = windows.first { $0.model.layout.tab?.tree.contains(id) == true } ?? front ?? openWindow()
    controller.window?.makeKeyAndOrderFront(nil)
    controller.model.visit(id)
  }

  // MARK: Tabs shared with the phone

  private func mergeTabs() {
    let tabs = store.tabs
    guard store.loaded else { return }
    for (workspace, entry) in tabs where publishing[workspace] == nil && shells[workspace] == nil && entry.revision > known[workspace]?.revision ?? -1 {
      for (index, window) in windows.enumerated() {
        let group = window.model.layout.groups[workspace]
        // On the first read, a restored tab missing from the daemon was closed since.
        // The terminal of the tools gets a tab only when the user opens it in one.
        // Neither do the members of a swarm.
        let open = entry.openSessionIds.filter { id in window.model.layout.sessions.contains(id) || id != preferences.values.shells[workspace] && store.sessions[id].map(isInner) != true }
        let before = known[workspace]?.open ?? group?.sessions.filter { store.sessions[$0]?.isArchived != true } ?? []
        let elsewhere = windows.contains { $0 !== window && entry.openSessionIds.allSatisfy($0.model.layout.sessions.contains) }
        window.model.layout.merge(workspace: workspace, open: open, known: before, adding: index == 0 && !elsewhere)
      }
      known[workspace] = (entry.openSessionIds, entry.revision)
    }
    // A window that shows nothing yet starts with the project used last.
    for window in windows where window.model.layout.workspace == nil {
      window.model.layout.workspace = projects.first { window.model.layout.groups[$0]?.tabs.isEmpty == false }
    }
  }

  /// Tells the daemon which tabs are open here. Rapid changes send one request.
  func publishTabs(_ workspace: String) {
    if RemoteWorkspace.isRemote(workspace) || workspace == Bot.place { return }
    let ticket = (publishing[workspace] ?? 0) + 1
    publishing[workspace] = ticket
    Task {
      try? await Task.sleep(for: .milliseconds(60))
      guard publishing[workspace] == ticket else { return }
      var seen = Set<String>()
      let open = windows.flatMap { $0.model.layout.groups[workspace]?.sessions ?? [] }.filter { !WindowLayout.isLocal($0) && seen.insert($0).inserted }
      let active = front?.model.layout.groups[workspace]?.current?.focused
      let shown = active.flatMap { WindowLayout.isLocal($0) ? nil : $0 }
      let entry = try? await store.client?.setTabs(workspace: workspace, open: open, active: shown)
      guard publishing[workspace] == ticket else { return }
      publishing[workspace] = nil
      if let entry { known[workspace] = (entry.openSessionIds, entry.revision) }
      mergeTabs()
    }
  }

  // MARK: Unread

  var visibleSessions: Set<String> {
    guard NSApp.isActive, let model = windows.first(where: { $0.window?.isKeyWindow == true })?.model,
      model.page == nil else { return [] }
    return Set(model.tab?.tree.sessions ?? [])
  }

  func isVisible(_ id: String) -> Bool { visibleSessions.contains(id) }

  func attention(for session: Session) -> SessionAttention {
    session.attention(readAt: preferences.values.sessionReadAt[session.id], visible: isVisible(session.id))
  }

  func markVisibleRead() {
    for id in visibleSessions { markRead(id) }
  }

  func markRead(_ id: String) {
    guard let session = store.sessions[id] else { return }
    let state = session.attention(readAt: preferences.values.sessionReadAt[id])
    if state.unread { preferences.values.sessionReadAt[id] = state.stamp }
  }

  /// The models a session on a model source can move to; nil on a subscription.
  func modelMenu(_ session: Session, _ done: @escaping @MainActor ((any Error)?) -> Void) -> NSMenu? {
    guard let account = providers.accounts?.first(where: { $0.id == session.accountId }), !account.isSubscription, !session.isArchived else { return nil }
    let menu = NSMenu(), kind = session.kind == .pty ? "pty" : "structured", now = account.modelSource
    var extra: [NSMenuItem] = []
    for source in providers.sources ?? [] where source.enabled {
      let routes = source.routes.filter { $0.works && !$0.protocol.agents(kind).isEmpty }
      if routes.isEmpty { continue }
      menu.addItem(.sectionHeader(title: source.name))
      func move(_ route: ModelSource.Route, key: String?, effort: String?) {
        let agents = route.protocol.agents(kind)
        Task {
          do {
            guard let client = store.client, let id = route.id else { return }
            try await client.setSource(of: session.id, source, id, key: key, agent: agents.contains(account.runs) ? account.runs : agents[0], effort: effort)
            await providers.readAccounts()
            done(nil)
          } catch { done(error) }
        }
      }
      for route in routes {
        let here = source.id == now?.sourceId && route.id == now?.routeId
        // Another key is kept only while the source stays the same.
        let key = source.id == now?.sourceId && now?.multiCredential == true ? now?.credentialId : nil
        let item = ActionItem(route.name) { move(route, key: key, effort: route.defaultEffort) }
        item.state = here ? .on : .off
        menu.addItem(item)
        guard here else { continue }
        // For the current model. An item with a menu of its own could not be clicked.
        if !route.efforts.isEmpty {
          extra.append(.sectionHeader(title: L("Reasoning effort", "推理强度")))
          for effort in route.efforts {
            let choice = ActionItem(effort) { move(route, key: key, effort: effort) }
            choice.state = session.effort == effort ? .on : .off
            extra.append(choice)
          }
        }
        if source.credentials.count > 1 {
          extra.append(.sectionHeader(title: L("Key", "密钥")))
          for credential in source.credentials {
            let choice = ActionItem(credential.name) { move(route, key: credential.id, effort: session.effort) }
            choice.state = now?.credentialId == credential.id ? .on : .off
            extra.append(choice)
          }
        }
      }
    }
    extra.forEach(menu.addItem)
    if menu.numberOfItems == 0 { menu.addItem(ActionItem(L("No models to choose from", "没有可选的模型"), enabled: false) {}) }
    return menu
  }

  // MARK: Actions

  /// Runs a request and shows its error over the window that asked for it.
  @ObservationIgnored private var shells: [String: Task<String, any Error>] = [:]

  func perform(_ title: String, in window: NSWindow? = nil, _ work: @escaping @MainActor (DaemonClient) async throws -> Void) {
    perform(title, in: window) { [store] in
      guard let client = store.client else { throw DaemonError(status: 0, code: "offline",
        message: L("The Prospero daemon is not running.", "Prospero 后台服务没有运行。"), retryable: true) }
      try await work(client)
    }
  }
  /// The same for work that does not need the daemon.
  func perform(_ title: String, in window: NSWindow? = nil, _ work: @escaping @MainActor () async throws -> Void) {
    Task {
      do { try await work() } catch {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = (error as? RemoteProblem).map(Remotes.describe) ?? error.localizedDescription
        if let window = window ?? front?.window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
      }
    }
  }

  /// `show` gets the id of the new terminal.
  func newTerminal(in workspace: String, _ show: @escaping @MainActor (String) -> Void) {
    if let remote = remotes.workspace(workspace) { return remotes.open(remote, new: true, show) }
    perform(L("Could not open a terminal", "无法打开终端")) { client in
      let session = try await client.create(NewTerminal(title: "Terminal", workspace: workspace, agent: .shell))
      self.store.adopt(session)
      show(session.id)
    }
  }

  /// The terminal in the tools of a project. It is an ordinary session, kept
  /// until the user ends it; windows that ask at once get the same one.
  func shell(in root: String) async throws -> String {
    if let known = preferences.values.shells[root], store.sessions[known].map({ !$0.isArchived }) == true { return known }
    if let making = shells[root] { return try await making.value }
    let work = Task {
      guard let client = store.client else { throw DaemonError(status: 0, code: "offline", message: L("The Prospero daemon is not running.", "Prospero 后台服务没有运行。"), retryable: true) }
      let session = try await client.create(NewTerminal(title: "Terminal", workspace: root, agent: .shell))
      store.adopt(session)
      preferences.values.shells = preferences.values.shells.filter { store.sessions[$0.value] != nil }.merging([root: session.id]) { $1 }
      shells[root] = nil
      mergeTabs()
      return session.id
    }
    shells[root] = work
    defer { if shells[root] == work { shells[root] = nil } }
    return try await work.value
  }

  /// Ends the current turn: Control-C in a terminal, a request to an agent.
  func interrupt(_ session: Session) {
    // An open terminal owns its input; the daemon refuses anyone else's.
    if session.kind == .pty, let terminal = windows.lazy.compactMap({ $0.terminal(session.id) }).first(where: \.status.acceptsInput) { return terminal.interrupt() }
    perform(L("Could not stop", "无法停止")) { client in
      guard session.kind == .pty else { return try await client.interrupt(session.id) }
      do { try await client.input(session.id, Data([3])) } catch let error as DaemonError where error.status == 409 {
        throw DaemonError(status: 409, code: error.code, message: L("Another device or window is controlling this terminal. Open it and choose Take Control first.", "另一台设备或另一个窗口正在控制这个终端。请先打开它并接管控制。"), retryable: false)
      }
    }
  }

  func openInTerminal(_ path: String) {
    guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
    NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
  }

  func setArchived(_ session: Session, _ archived: Bool) {
    guard session.needsLink, !(archived && session.hasEnded), let window = front?.window, window.attachedSheet == nil else { return archive(session, archived, nil) }
    let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    sheet.contentViewController = NSHostingController(rootView: LinkForm(app: self, session: session, archiving: archived) { [weak window, weak sheet] go, conversation in
      if let sheet { window?.endSheet(sheet) }
      if go { self.archive(session, archived, conversation) }
    })
    window.beginSheet(sheet)
  }

  /// Sessions that are being archived or resumed; doing it twice at once would fail.
  private(set) var busy: Set<String> = []
  private func archive(_ session: Session, _ archived: Bool, _ conversation: String?) {
    guard busy.insert(session.id).inserted else { return }
    perform(archived ? L("Could not archive the session", "无法归档会话") : L("Could not resume the session", "无法恢复会话")) { [self] () async throws in
      defer { busy.remove(session.id) }
      guard let client = store.client else { throw DaemonError(status: 0, code: "offline", message: L("The Prospero daemon is not running.", "Prospero 后台服务没有运行。"), retryable: true) }
      let next = if archived { try await client.archive(session.id, nativeId: conversation) } else { try await client.resume(session.id, nativeId: conversation) }
      self.store.adopt(next)
      if archived {
        self.preferences.values.pinnedSessions.remove(session.id)
        for window in self.windows { window.model.close(session.id) }
      }
    }
  }

  func rename(_ session: Session, in window: NSWindow?) {
    ask(L("Rename session", "重命名会话"), value: session.title, limit: 120, in: window) { title in
      self.perform(L("Could not rename the session", "无法重命名会话")) { self.store.adopt(try await $0.rename(session.id, to: title)) }
    }
  }

  func renameProject(_ path: String, in window: NSWindow?) {
    ask(L("Project name", "项目名称"), value: projectName(path), limit: 80, in: window) { name in
      self.preferences.values.projectNames[path.lowercased()] = name == (self.remotes.workspace(path)?.name ?? (path as NSString).lastPathComponent) ? nil : name
    }
  }

  func ask(_ title: String, value: String, limit: Int, in window: NSWindow?, _ done: @escaping (String) -> Void) {
    guard let window = window ?? front?.window else { return }
    let alert = NSAlert()
    alert.messageText = title
    let field = NSTextField(string: value)
    field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
    alert.accessoryView = field
    alert.addButton(withTitle: L("Save", "保存"))
    alert.addButton(withTitle: L("Cancel", "取消"))
    alert.window.initialFirstResponder = field
    alert.beginSheetModal(for: window) { response in
      let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      if response == .alertFirstButtonReturn, !text.isEmpty, text != value { done(String(text.prefix(limit))) }
    }
  }

  func togglePin(session id: String) { toggle(&preferences.values.pinnedSessions, id) }
  func togglePin(project path: String) { toggle(&preferences.values.pinnedProjects, path) }
  private func toggle(_ set: inout Set<String>, _ value: String) { if set.remove(value) == nil { set.insert(value) } }

  func chooseProject(in window: NSWindow?, _ done: ((String) -> Void)? = nil) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = L("Add Project", "添加项目")
    let finish = { (response: NSApplication.ModalResponse) in
      guard response == .OK, let url = panel.url else { return }
      let path = url.resolvingSymlinksInPath().path
      if !self.projects.contains(path) { self.preferences.values.projects.append(path) }
      done?(path)
    }
    if let window, window.attachedSheet == nil { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
  }

  /// A new session of the same agent, account and model, with nothing said yet.
  func duplicate(_ session: Session, _ show: @escaping @MainActor (String) -> Void) {
    perform(L("Could not copy the settings of the session", "无法按此会话的配置新建")) { [self] client in
      var model = session.model
      if let id = session.accountId {
        guard let account = try await client.accounts().first(where: { $0.id == id }) else { throw FeatureError(code: "", message: L("Its account was removed.", "它使用的账号已删除。")) }
        guard account.status != "unavailable" else { throw FeatureError(code: "", message: L("Its account cannot be used now: \(account.name)", "它使用的账号当前不可用：\(account.name)")) }
        // The model is part of an API connection.
        if !account.isSubscription { model = nil }
      }
      let title = L("\(session.label) Copy", "\(session.label) 副本"), new: Session
      if session.kind == .structured {
        var request = NewAgentSession(agent: session.agent, title: title, workspace: session.workspace, approvalPolicy: session.approvalPolicy ?? "standard")
        (request.accountId, request.model, request.effort) = (session.accountId, model, session.effort)
        new = try await client.create(request)
      } else {
        var request = NewTerminal(title: title, workspace: session.workspace, agent: session.agent)
        request.approvalPolicy = session.approvalPolicy ?? "standard"
        (request.accountId, request.model, request.effort) = (session.accountId, model, session.effort)
        new = try await client.create(request)
      }
      store.adopt(new)
      show(new.id)
    }
  }

  /// A new session put aside while the user sets up an account or a source.
  /// A session that was being begun waits while an account is set up.
  var draft = false
  // MARK: Projects

  func projectName(_ path: String) -> String {
    if path == Bot.place { return "Bots" }
    return preferences.values.projectNames[path.lowercased()] ?? remotes.workspace(path)?.name ?? (path as NSString).lastPathComponent
  }

  /// Pinned projects first, then the most recently used or by name.
  var projects: [String] { listed(remote: false) }
  /// Together with the folders of other computers.
  var places: [String] { listed(remote: true) }
  private func listed(remote: Bool) -> [String] {
    var recent: [String: Int64] = [:]
    for session in store.sessions.values { recent[session.workspace] = max(recent[session.workspace] ?? 0, session.updatedAt) }
    var seen = Set<String>()
    let others = remote ? remotes.workspaces : []
    for workspace in others { recent[workspace.id] = remotes.terminals(in: workspace).first?.createdAt }
    // The worktrees of swarm members and the folders of Bots are not projects.
    let own = Set(store.sessions.values.lazy.filter { !self.isInner($0) }.map(\.workspace)), swarming = Set(store.sessions.values.lazy.filter(isInner).map(\.workspace)).subtracting(own).subtracting(swarms.items.map(\.workspace))
    let all = (preferences.values.projects + (store.workspaces.map(\.workspace) + swarms.items.filter(\.isActive).map(\.workspace)).filter { !swarming.contains($0) && !bots.keeps($0) } + others.map(\.id)).filter { seen.insert($0.lowercased()).inserted }
    let pinned = preferences.values.pinnedProjects, byName = preferences.values.sortByName
    return all.sorted { a, b in
      if pinned.contains(a) != pinned.contains(b) { return pinned.contains(a) }
      if !byName, recent[a] ?? 0 != recent[b] ?? 0 { return recent[a] ?? 0 > recent[b] ?? 0 }
      return projectName(a).localizedStandardCompare(projectName(b)) == .orderedAscending
    }
  }

  /// Pins break ties within an attention rank.
  func sorted(_ sessions: some Sequence<Session>) -> [Session] {
    let values = preferences.values, visible = visibleSessions
    let ranked: [(rank: Int, session: Session)] = sessions.map {
      ($0.attention(readAt: values.sessionReadAt[$0.id], visible: visible.contains($0.id)).rank, $0)
    }
    return ranked.sorted { a, b in
      if a.rank != b.rank { return a.rank < b.rank }
      let pinned = values.pinnedSessions.contains(a.session.id)
      if pinned != values.pinnedSessions.contains(b.session.id) { return pinned }
      if a.session.createdAt != b.session.createdAt { return a.session.createdAt > b.session.createdAt }
      return a.session.id < b.session.id
    }.map(\.session)
  }
}

/// One window's tabs, splits and focus.
@MainActor @Observable
final class WindowModel {
  @ObservationIgnored unowned let app: AppModel
  var layout: WindowLayout { didSet { if layout != oldValue { app.saveWindows() } } }
  /// The head of a Bot or swarm that is alone stands beside the window's
  /// buttons, in place of its title. This much room is theirs.
  var headRoom: CGFloat = 0
  var hasHead: Bool { !focusMode && !rail && page == nil && layout.group.tabs.count == 1 && tab?.tree.sessions.count == 1 && current.map { app.swarms.pane($0) != nil || app.bots.pane($0) != nil } == true }
  var focusMode = false { didSet {
    guard focusMode != oldValue else { return }
    // It hides the sidebar, and with it the way out of the settings.
    if focusMode { page = nil }
    app.preferences.values.focusMode = focusMode
  } }
  /// The window is too narrow for the whole sidebar.
  var narrow = false { didSet { widened = false } }
  /// The user opened the sidebar in a narrow window.
  private var widened = false
  /// Shown instead of the sessions.
  var page: Page? {
    didSet {
      guard let page, page != oldValue, !travelling else { return }
      if oldValue == nil, let current { visits.visit(current) }
      visits.visit(Self.pageMark + page.rawValue)
    }
  }
  private static let pageMark = "page:"
  /// The page is put back or reached with Back, which is no visit.
  @ObservationIgnored private var travelling = false
  private func put(_ page: Page?) { travelling = true; self.page = page; travelling = false }

  /// The sidebar shows only its buttons.
  var rail: Bool { app.preferences.values.sidebarHidden || narrow && !widened }
  func setSidebar(shown: Bool) {
    focusMode = false
    app.preferences.values.sidebarHidden = !shown
    if narrow { widened = shown }
  }

  init(app: AppModel, layout: WindowLayout) { self.app = app; self.layout = layout; focusMode = app.preferences.values.focusMode && layout.tab != nil }

  /// The page where a session begins is shown in place of the tab.
  var starting = false
  func start() { page = nil; starting = true }
  /// The tab that is shown.
  var tab: SessionTab? { starting ? nil : layout.tab }
  var current: String? { tab?.focused }
  var session: Session? { current.flatMap { app.store.sessions[$0] } }
  /// Where a new session goes when nothing else is said.
  var workspace: String? { layout.workspace.flatMap { $0 == Bot.place ? nil : $0 } ?? app.projects.first }
  /// Bots are in no project, so nothing of one is shown beside them.
  var isBot: Bool { layout.workspace == Bot.place }
  /// The same, but never on another computer.
  /// Signing in runs in the home folder, which is no project unless the user added it.
  var folder: String? {
    workspace.flatMap { RemoteWorkspace.isRemote($0) || $0 == NSHomeDirectory() && !app.preferences.values.projects.contains($0) ? nil : $0 } ?? app.projects.first
  }

  // MARK: Tools

  /// A session remembers its own tools. One that has none yet takes those used
  /// last in its project.
  private var dockKey: String? { current ?? workspace.map { "project:" + $0 } }
  var dock: ToolsDock {
    get { dockKey.flatMap { app.preferences.values.docks[$0] } ?? root.flatMap { app.preferences.values.docks["project:" + $0] } ?? ToolsDock() }
    set {
      guard let key = dockKey, newValue != dock else { return }
      var docks = app.preferences.values.docks
      docks[key] = newValue
      if let root { docks["project:" + root] = newValue }
      if docks.count > 100 { docks = docks.filter { $0.key == key || $0.key.hasPrefix("project:") || app.store.sessions[$0.key] != nil } }
      app.preferences.values.docks = docks
    }
  }
  var toolsWide = false
  /// Set by the layout: the panel lies over the session; the list is beside the file.
  var toolsOver = false
  var toolsBeside = false
  var root: String? { isBot && app.store.sessions[current ?? ""] == nil ? nil : (session?.workspace ?? current.flatMap(workspace(of:)) ?? workspace).flatMap { RemoteWorkspace.isRemote($0) ? nil : $0 } }
  var isRemote: Bool { workspace.map(RemoteWorkspace.isRemote) == true }
  var tools: ProjectTools? { root.map(app.tools) }
  var showsTools: Bool { dock.visible && !focusMode && page == nil && !isRemote && root != nil }
  func widened(_ on: Bool) { toolsWide = on }
  func toggleTools() { if focusMode { focusMode = false; dock.visible = true } else { dock.visible.toggle() } }
  func showTool(_ tool: ToolsDock.Tool) {
    focusMode = false
    page = nil
    dock.show(tool)
    tools?.showsList = true
    if !toolsBeside { tools?.showsFile = false }
  }
  func closeTool(_ tool: ToolsDock.Tool) { dock.close(tool) }
  func openFile(_ path: String, line: Int? = nil) {
    guard let tools else { return }
    focusMode = false
    page = nil
    if dock.active == nil { dock.show(.files) } else { dock.visible = true }
    tools.open(path, line: line)
  }

  func workspace(of id: String) -> String? { layout.groups.first { $0.value.sessions.contains(id) }?.key }

  @ObservationIgnored private var visits = Visits()
  private func exists(_ id: String) -> Bool { id.hasPrefix(Self.pageMark) || app.store.sessions[id] != nil || app.browser.pages[id] != nil || app.swarms.pane(id) != nil || app.bots.pane(id) != nil || RemoteSession.parse(id) != nil && workspace(of: id) != nil }
  func canGo(_ step: Int) -> Bool { visits.peek(step, where: exists) != nil }
  func go(_ step: Int) {
    if let here = page.map({ Self.pageMark + $0.rawValue }) ?? current { visits.visit(here) }
    guard let id = visits.go(step, where: exists) else { return }
    if id.hasPrefix(Self.pageMark) { focusMode = false; return put(Page(rawValue: String(id.dropFirst(Self.pageMark.count)))) }
    if let workspace = home(of: id) { change { $0.open(id, in: workspace) } }
  }

  /// `staying` keeps the page where a session begins: what changes is not what is shown.
  private func change(staying: Bool = false, _ edit: (inout WindowLayout) -> Void) {
    page = nil
    let before = current
    if !staying { starting = false }
    var next = layout
    edit(&next)
    guard next != layout else { return }
    let touched = Set(layout.groups.keys).union(next.groups.keys).filter { layout.groups[$0]?.sessions != next.groups[$0]?.sessions
      || layout.groups[$0]?.current?.focused != next.groups[$0]?.current?.focused }
    layout = next
    if let current {
      // `go` has already moved to the place it opens.
      if let before, visits.current != current { visits.visit(before) }
      visits.visit(current)
      app.markVisibleRead()
      if WindowLayout.isPage(current) { app.browser.active = current }
    }
    touched.forEach(app.publishTabs)
  }

  /// The tabs that something belongs to: those that have it, or its folder. A
  /// member of a swarm may work in a folder that is no project.
  private func home(of id: String) -> String? {
    if let session = app.store.sessions[id] { return app.swarms.of(id)?.workspace ?? (app.bots.owns(session) ? Bot.place : session.workspace) }
    if app.bots.pane(id) != nil { return Bot.place }
    return app.swarms.pane(id)?.workspace ?? app.remotes.workspace(of: id) ?? workspace(of: id)
  }

  /// A member of a swarm is shown there, unless it has a tab.
  func visit(_ id: String) {
    if !layout.sessions.contains(id), let place = app.bots.of(id) { return show(bot: place.bot.id, place.thread?.sessionId) }
    guard !layout.sessions.contains(id), let session = app.store.sessions[id], let (name, swarm) = app.swarms.member(session) else { return open(id) }
    app.swarms.room(swarm.id).person = .init(name: name, session: id)
    open(swarm.pane)
  }

  func visitBot(_ session: String) { if let place = app.bots.of(session) { show(bot: place.bot.id, place.thread?.sessionId) } }
  func show(bot id: String, _ session: String? = nil) {
    let room = app.bots.room(id)
    if let session { room.session = session; room.tab = .chat }
    open(Bot.pane(id))
  }

  /// Also a session that is not among the loaded ones, such as an archived one.
  func find(_ id: String) {
    if app.store.sessions[id] != nil { return open(id) }
    app.perform(L("Could not open the session", "无法打开会话")) { client in
      self.app.store.adopt(try await client.session(id))
      self.open(id)
    }
  }
  func open(_ id: String) {
    guard let workspace = home(of: id) else { return }
    change { $0.open(id, in: workspace) }
  }
  /// A folder on another computer: its open tabs, its newest terminal, or a new one.
  func open(_ remote: RemoteWorkspace) {
    if let last = layout.groups[remote.id]?.current?.focused { return open(last) }
    app.remotes.open(remote) { id in self.change { $0.open(id, in: remote.id) } }
  }
  func leave(_ workspace: String) { let shown = page; change { $0.leave(workspace) }; put(shown) }
  func close(_ id: String) { change(staying: true) { $0.close(id) } }
  func closeTab(_ tab: SessionTab) { change(staying: true) { layout in tab.tree.sessions.forEach { layout.close($0) } } }
  func focus(_ id: String) { if current != id { change { $0.focus(id) } } }
  func focus(_ edge: PaneTree.Edge) { change { $0.focus(edge) } }
  func step(_ offset: Int) { change { $0.step(offset) } }
  func select(_ id: UUID) { change { $0.select(id) } }
  func select(index: Int) {
    let tabs = layout.group.tabs
    if let tab = index == 8 ? tabs.last : tabs.indices.contains(index) ? tabs[index] : nil { select(tab.id) }
  }
  func move(_ id: UUID, to index: Int) { change { $0.move(id, to: index) } }
  /// Where the tab is afterwards, counted from 1; nil when it is at the end already.
  func moveTab(_ id: UUID, by step: Int) -> Int? {
    let tabs = layout.group.tabs
    guard let index = tabs.firstIndex(where: { $0.id == id }), tabs.indices.contains(index + step) else { return nil }
    move(id, to: index + step)
    return index + step + 1
  }
  func closeOthers(_ id: UUID) { change(staying: true) { layout in layout.group.tabs.filter { $0.id != id }.flatMap(\.tree.sessions).forEach { layout.close($0) } } }
  func setRatio(_ ratio: Double, at path: [Bool]) { layout.setRatio(ratio, at: path) }

  func split(_ edge: PaneTree.Edge) {
    guard tab != nil, let workspace = isBot ? folder : session?.workspace ?? layout.workspace else { return }
    app.newTerminal(in: workspace) { new in self.change { $0.split(new, at: edge) } }
  }
  /// An open or closed session of the same project, beside the one that is shown.
  func canPlace(_ id: String) -> Bool {
    page == nil && !isBot && current != nil && current != id && app.store.sessions[id].map { !$0.isArchived && home(of: id) == layout.workspace } == true
  }
  func place(_ id: String, _ edge: PaneTree.Edge) { change { $0.split(id, at: edge) } }
  var isSplit: Bool { (tab?.tree.sessions.count ?? 0) > 1 }
  /// The focused half of a split gets a tab of its own.
  func detach() {
    guard isSplit, let id = current, let workspace = layout.workspace else { return }
    change { $0.close(id); $0.open(id, in: workspace) }
  }
  func show(page id: String, in workspace: String) { change { $0.open(id, in: workspace) } }
  func place(page id: String, beside other: String?, in workspace: String, focus: Bool) {
    let shown = page
    defer { if !focus { put(shown) } }
    change { layout in
      if focus { layout.open(id, in: workspace) } else { layout.add(id, beside: other, in: workspace) }
    }
  }
  func newPage() {
    guard workspace != nil else { return app.chooseProject(in: nil) { path in self.layout.workspace = path; self.newPage() } }
    app.browser.open(nil, focus: true)
  }
  func newTerminal() {
    guard let workspace else { return app.chooseProject(in: nil) { path in self.app.newTerminal(in: path) { self.open($0) } } }
    app.newTerminal(in: workspace) { self.open($0) }
  }
}
