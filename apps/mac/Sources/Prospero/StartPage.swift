import AppKit
import ProsperoKit
import SwiftUI

/// Where a session begins: what is wanted, who does it and where. Shown when
/// no tab is, and when a new session is asked for.
final class StartPage: NSView, ComposerOwner {
  private let model: WindowModel
  private var app: AppModel { model.app }
  private let runtime: RuntimeChoice
  let composer = Composer(.init())
  private lazy var place: IconButton = IconButton("folder", L("Workspace", "工作区"), size: 18, font: .ui(ofSize: 20, weight: .medium), radius: 10, tint: Theme.text) { [weak self] in self?.choosePlace() }
  private let none = NSTextField(labelWithString: L("No session open", "没有打开的会话"))
  private let rows: NSView
  /// The workspace chosen here; without one, that of the window.
  private var picked: String?
  private var policy = "standard"
  private var watcher: Watcher?, models: Task<Void, Never>?
  /// Whose models were asked for, and what the note last said.
  private var asked = "", said: String?
  private let names = FileLookup()

  init(_ model: WindowModel) {
    self.model = model
    runtime = RuntimeChoice(model.app)
    let list = NSHostingView(rootView: StartRows(model: model))
    list.sizingOptions = []
    list.safeAreaRegions = []
    rows = list
    super.init(frame: .zero)
    composer.owner = self
    composer.keeps = true
    composer.prompt = L("What should be done? @ names a file, $ a skill", "要做什么？@ 引用文件，$ 加载 Skill")
    none.font = .ui(ofSize: 15, weight: .medium)
    none.textColor = Theme.text
    none.alignment = .center
    [none, place, rows, composer, composer.skills].forEach(addSubview)
    runtime.agent = app.preferences.values.newSessionAgent
    runtime.usesAPI = app.preferences.values.newSessionSource != nil && runtime.takesAPI
    chooseKind(); choosePolicy(); runtime.chooseAccount(); runtime.chooseSource()
    watcher = Watcher { [weak self] in self?.show() }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { true }

  // MARK: What is chosen

  private static let agents = ["claude", "codex", "agy", "pi", "opencode", "grok", "trae", "deepseek", "shell"]
  private var agent: String { runtime.agent }
  private var kind: String { runtime.kind }
  private var name: String { Session.agentNames[agent] ?? agent }
  private var kinds: [String] {
    if runtime.usesAPI, agent == "opencode" { return ["structured"] }
    return (RuntimeChoice.converse.contains(agent) ? ["structured"] : []) + (agent == "deepseek" ? [] : ["pty"])
  }
  private var project: String { picked ?? model.folder ?? "" }
  private var remote: RemoteWorkspace? { app.remotes.workspace(project) }
  var workspace: String { remote == nil ? project : "" }
  /// The agent can be told how much to ask. The others ask as they are set up to.
  private var asks: Bool { agent != "shell" && (kind == "pty" ? AgentKind(rawValue: agent).terminalPolicy : AgentKind(rawValue: agent).chatApprovals) }
  /// Among Bots nothing is begun unless it was asked for.
  private var composes: Bool { model.starting || !model.isBot }

  /// Conversations and terminals remember their own.
  private func choosePolicy() {
    let last = kind == "pty" ? app.preferences.values.newSessionTerminalPolicy : app.preferences.values.newSessionPolicy
    policy = last.flatMap { ["strict", "standard"].contains($0) ? $0 : nil } ?? "standard"
  }
  /// `again` takes what this agent was last used as.
  private func chooseKind(again: Bool = true) {
    let wanted = again ? app.preferences.values.newSessionKinds[agent] ?? (agent == "opencode" ? "pty" : "structured") : kind
    let next = kinds.contains(wanted) ? wanted : kinds[0]
    if next != kind { runtime.kind = next; choosePolicy() }
  }
  private func pick(agent id: String) {
    runtime.agent = id
    if runtime.usesAPI, !runtime.takesAPI { runtime.usesAPI = false }
    runtime.effort = ""
    chooseKind(); choosePolicy(); runtime.chooseAccount(); runtime.chooseSource()
  }
  private func pick(kind: String) { runtime.kind = kind; choosePolicy(); runtime.chooseAccount(); runtime.chooseSource() }
  private func pick(model: String, effort: String) {
    runtime.prefersSubscription = true
    if runtime.usesAPI { runtime.usesAPI = false; runtime.chooseSource(); chooseKind(again: false) }
    runtime.typing = false
    runtime.model = model
    runtime.effort = effort
  }
  private func pick(_ source: ModelSource, _ route: ModelSource.Route, effort: String) {
    guard let id = route.id else { return }
    runtime.prefersSubscription = false
    runtime.usesAPI = true
    runtime.choice = SourceChoice(sourceId: source.id, routeId: id, credentialId: runtime.choice?.sourceId == source.id ? runtime.choice?.credentialId : nil)
    runtime.effort = effort
    chooseKind(again: false)
  }

  /// Why it cannot begin yet.
  private var missing: String? {
    if remote != nil || project.isEmpty { return nil }
    if runtime.missingAgent { return L("Install \(name) or add it to this Mac’s PATH.", "这台 Mac 找不到 \(name)，请先安装或将它加入 PATH。") }
    if runtime.needsSource { return L("OpenCode conversations require a Chat Completions API model source.", "OpenCode 对话需要使用 Chat Completions API 模型源。") }
    if runtime.usesAPI, runtime.chosen == nil { return app.providers.sources == nil ? L("Reading the model sources…", "正在读取模型源…") : L("Choose a model source and model.", "请选择模型源和模型。") }
    return nil
  }
  /// What may be in its way.
  private var warning: String? {
    guard remote == nil, !runtime.usesAPI, let account = runtime.accounts.first(where: { $0.id == runtime.account }), !account.usable else { return nil }
    return account.status == "signed_out" ? L("Sign in to \(name) on this Mac.", "请先在这台 Mac 上登录 \(name)。") : L("The \(name) CLI is unavailable.", "\(name) CLI 暂不可用。")
  }
  private var modelName: String? {
    guard remote == nil, agent != "shell" else { return nil }
    let effort = runtime.effort.isEmpty ? "" : " · " + runtime.effort
    if runtime.usesAPI { return runtime.chosen.map { $0.route.name + effort } ?? L("Choose a Model", "选择模型") }
    guard runtime.choosesModel || runtime.takesAPI || runtime.accounts.count > 1 else { return nil }
    let chosen = runtime.typing ? runtime.typed.trimmingCharacters(in: .whitespaces) : runtime.catalog?.models.first { $0.id == runtime.model }?.label ?? runtime.model
    return (chosen.isEmpty ? L("Default Model", "默认模型") : chosen) + effort
  }

  private func show() {
    let remote = remote
    place.label = project.isEmpty ? L("Choose Folder…", "选择文件夹…") : app.projectName(project)
    place.icon = Icon.image(project.isEmpty ? "folder-plus" : remote == nil ? "folder" : "monitor", 18)
    place.opens = !app.places.isEmpty
    // The models are those of the agent and of the account.
    let key = [agent, runtime.account, "\(runtime.missingAgent)"].joined(separator: "\u{1}")
    if key != asked { asked = key; models?.cancel(); models = Task { [runtime] in await runtime.readModels() } }
    let terminal = kind == "pty" && agent != "shell"
    composer.setChoices(agent: remote == nil ? name + (terminal ? " · " + L("Terminal", "终端") : "") : nil, icon: Icon.agent(agent), model: modelName, options: remote == nil && asks ? ChatView.policy(policy) : nil)
    composer.opens = remote != nil ? L("Return opens a terminal on that computer", "回车打开远程终端") : kind != "pty" ? nil
      : agent == "shell" ? L("Return opens a terminal", "回车打开终端") : L("Return opens \(name) in a terminal", "回车在终端里打开 \(name)")
    let problem = missing
    composer.ready = !project.isEmpty && problem == nil && (remote != nil || runtime.isComplete)
    let words = problem ?? warning
    if words != said { said = words; composer.report(words, mild: true) }
    none.isHidden = composes
    [place, composer].forEach { $0.isHidden = !composes }
    needsLayout = true
  }

  /// A session is asked for: in this project and with this model, if they are given.
  func begin(in folder: String? = nil, source: SourceChoice? = nil) {
    // What was chosen before an account was set up is still wanted.
    if let folder { picked = folder } else if !app.draft { picked = nil }
    app.draft = false
    if let source, let route = app.providers.sources?.first(where: { $0.id == source.sourceId })?.routes.first(where: { $0.id == source.routeId }) {
      runtime.agent = route.protocol.launchAgent(preferring: agent, missing: app.providers.missingAgents)
      runtime.prefersSubscription = false
      runtime.usesAPI = true
      runtime.choice = source
      runtime.effort = ""
      chooseKind(); choosePolicy(); runtime.chooseSource()
    }
    show()
    appear()
  }
  /// It is on screen again: accounts and sources may have changed meanwhile.
  func appear() {
    Task { [weak self, runtime] in await runtime.read(); self?.chooseKind(again: false) }
    guard composes, let window, window.attachedSheet == nil else { return }
    // Whoever writes somewhere else goes on there.
    if let held = window.firstResponder as? NSView, held !== window.contentView, !held.isDescendant(of: self), held is NSText { return }
    composer.focus()
  }
  func cancel() -> Bool {
    guard model.starting, model.layout.tab != nil else { return false }
    model.starting = false
    return true
  }

  // MARK: Menus

  private func pop(_ menu: NSMenu, _ view: NSView) { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view) }

  private func choosePlace() {
    guard !app.places.isEmpty else { return app.chooseProject(in: window) { [weak self] in self?.picked = $0; self?.show() } }
    let menu = NSMenu(), now = project
    for path in app.projects {
      let item = ActionItem(app.projectName(path), icon: "folder") { [weak self] in self?.picked = path; self?.show() }
      item.state = path == now ? .on : .off
      item.toolTip = (path as NSString).abbreviatingWithTildeInPath
      menu.addItem(item)
    }
    let far = app.remotes.workspaces
    if !far.isEmpty { menu.addItem(.sectionHeader(title: L("On Other Computers", "其他电脑"))) }
    for place in far {
      let item = ActionItem(app.projectName(place.id), icon: "monitor") { [weak self] in self?.picked = place.id; self?.show() }
      item.state = place.id == now ? .on : .off
      item.toolTip = (app.remotes.host(place.host)?.name ?? "") + " · " + place.cwd
      menu.addItem(item)
    }
    menu.addItem(.separator())
    menu.addItem(ActionItem(L("Add Workspace…", "新增工作区…"), icon: "folder-plus") { [weak self] in self?.app.chooseProject(in: self?.window) { self?.picked = $0; self?.show() } })
    pop(menu, place)
  }

  func chooseAgent(from view: IconButton) {
    let menu = NSMenu()
    for id in Self.agents {
      let item = ActionItem(runtime.agentOption(id).1) { [weak self] in self?.pick(agent: id) }
      item.image = Icon.agent(id)
      item.state = id == agent ? .on : .off
      menu.addItem(item)
    }
    if kinds.count > 1 {
      menu.addItem(.sectionHeader(title: L("Session type", "会话类型")))
      for (id, title) in [("structured", L("Conversation", "对话")), ("pty", L("Agent TUI · Terminal", "终端 (Agent TUI)"))] {
        let item = ActionItem(title) { [weak self] in self?.pick(kind: id) }
        item.state = id == kind ? .on : .off
        menu.addItem(item)
      }
    }
    pop(menu, view)
  }

  func chooseModel(from view: PillButton) {
    let menu = NSMenu()
    /// An item with a menu of its own cannot be clicked: the first of its menu stands for it.
    func efforts(_ all: [String], chosen: Bool, _ pick: @escaping (String) -> Void) -> NSMenu? {
      if all.isEmpty { return nil }
      let menu = NSMenu()
      for effort in [""] + all {
        let item = ActionItem(effort.isEmpty ? L("Default effort", "默认强度") : effort) { pick(effort) }
        item.state = chosen && runtime.effort == effort ? .on : .off
        menu.addItem(item)
        if effort.isEmpty { menu.addItem(.separator()) }
      }
      return menu
    }
    if runtime.choosesModel {
      if runtime.takesAPI { menu.addItem(.sectionHeader(title: L("Subscription", "订阅账号"))) }
      let listed = runtime.catalog?.models ?? []
      for (id, label, levels) in [("", L("Default Model", "默认模型"), [String]())] + listed.map({ ($0.id, $0.label, $0.supportedEfforts) }) {
        let chosen = !runtime.usesAPI && !runtime.typing && runtime.model == id
        let item = ActionItem(label) { [weak self] in self?.pick(model: id, effort: "") }
        item.state = chosen ? .on : .off
        item.submenu = efforts(levels, chosen: chosen) { [weak self] in self?.pick(model: id, effort: $0) }
        menu.addItem(item)
      }
      if runtime.loading { menu.addItem(ActionItem(L("Reading the models…", "正在读取模型列表…"), enabled: false) {}) }
      if let problem = runtime.problem {
        let item = ActionItem(L("The models could not be read. Try Again", "无法读取模型列表，点此重试")) { [weak self] in self?.asked = ""; self?.show() }
        item.toolTip = problem
        menu.addItem(item)
      }
      let typed = runtime.typing ? runtime.typed.trimmingCharacters(in: .whitespaces) : ""
      let other = ActionItem(typed.isEmpty ? L("Another Model…", "其他模型…") : L("Another Model: \(typed)…", "其他模型：\(typed)…")) { [weak self] in
        guard let self else { return }
        app.ask(L("The id of the model", "模型 ID"), value: typed, limit: 200, in: window) { id in
          self.pick(model: "", effort: "")
          self.runtime.typed = id
          self.runtime.typing = !id.trimmingCharacters(in: .whitespaces).isEmpty
        }
      }
      other.state = !runtime.usesAPI && !typed.isEmpty ? .on : .off
      menu.addItem(other)
    }
    let accounts = runtime.accounts
    if accounts.count > 1 {
      menu.addItem(.sectionHeader(title: L("Account", "账号")))
      for account in accounts {
        let title = account.isNative ? L("This Mac’s sign-in", "本机登录") : account.name
        let item = ActionItem(account.usable ? title : title + L(" (not signed in)", "（未登录）")) { [weak self] in
          guard let self else { return }
          runtime.prefersSubscription = true
          if runtime.usesAPI { runtime.usesAPI = false; runtime.chooseSource(); chooseKind(again: false) }
          runtime.account = account.id
        }
        item.state = !runtime.usesAPI && account.id == runtime.account ? .on : .off
        menu.addItem(item)
      }
    }
    if runtime.takesAPI {
      for source in runtime.sources {
        menu.addItem(.sectionHeader(title: source.name))
        for route in source.routes(for: agent, kind) {
          let chosen = runtime.usesAPI && runtime.choice?.sourceId == source.id && runtime.choice?.routeId == route.id
          let item = ActionItem(route.name) { [weak self] in self?.pick(source, route, effort: "") }
          item.state = chosen ? .on : .off
          item.submenu = efforts(["opencode", "agy"].contains(agent) ? [] : route.efforts, chosen: chosen) { [weak self] in self?.pick(source, route, effort: $0) }
          menu.addItem(item)
        }
      }
      if let chosen = runtime.chosen, chosen.source.credentials.count > 1 {
        let keys = NSMenu(), own = chosen.source.credentials.first { $0.id == chosen.route.credentialId }?.name ?? ""
        for (id, title) in [(String?.none, L("Default", "默认") + " · " + own)] + chosen.source.credentials.map({ (String?.some($0.id), $0.name) }) {
          let item = ActionItem(title) { [weak self] in self?.runtime.choice?.credentialId = id }
          item.state = runtime.choice?.credentialId == id ? .on : .off
          keys.addItem(item)
        }
        let item = NSMenuItem(title: L("Key", "密钥"), action: nil, keyEquivalent: "")
        item.submenu = keys
        menu.addItem(item)
      }
    }
    if !menu.items.isEmpty { menu.addItem(.separator()) }
    menu.addItem(ActionItem(L("Set Up Accounts…", "管理账号…"), icon: Page.accounts.icon) { [weak self] in self?.manage(.accounts) })
    menu.addItem(ActionItem(L("Set Up Sources…", "管理模型源…"), icon: Page.sources.icon) { [weak self] in self?.manage(.sources) })
    pop(menu, view)
  }
  /// What is chosen here waits for the account.
  private func manage(_ page: Page) { app.draft = true; model.show(page) }

  func chooseOptions(from view: IconButton) {
    let menu = NSMenu()
    menu.addItem(.sectionHeader(title: L("Approvals", "审批")))
    let notes = ["strict": L("Asks before every action that changes something.", "每个会改变内容的操作都先请求确认。"),
      "standard": L("Reading in the workspace is allowed; writing, sensitive paths and dangerous commands ask first.", "工作区只读操作自动放行，写入、敏感路径或高危命令前请求确认。"),
      "yolo": L("Runs everything without asking.", "所有操作直接执行，不再询问。")]
    for id in ["strict", "standard", "yolo"] {
      let item = ActionItem(ChatView.policy(id)) { [weak self] in self?.policy = id; self?.show() }
      item.state = id == policy ? .on : .off
      item.toolTip = notes[id]
      menu.addItem(item)
    }
    pop(menu, view)
  }

  // MARK: The message field

  func files(_ query: String) async -> [SkillSuggestion] {
    let folder = workspace
    if folder.isEmpty { return [] }
    return await names.find(query, in: folder) { [weak self] in self?.app.store.client.map { ProjectAccess($0, folder: folder) } }
  }
  func skills(_ query: String) async -> [SkillSuggestion] {
    guard !workspace.isEmpty, let client = app.store.client, let all = try? await client.skills(in: workspace) else { return [] }
    return all.filter { $0.matches(query) }.prefix(30).map { SkillSuggestion(value: $0.name, detail: $0.description) }
  }
  func composerResized() { needsLayout = true }

  /// Begins the session, and tells it what was written.
  func say(_ draft: Composer.Draft, steer: Bool) async throws {
    let project = project, agent = agent, kind = kind, policy = policy, window = model
    if remote != nil { return app.newTerminal(in: project) { window.open($0) } }
    guard let client = app.store.client else { throw URLError(.cannotConnectToHost) }
    app.preferences.values.newSessionAgent = agent
    app.preferences.values.newSessionKinds[agent] = kind
    // Never asking again is chosen each time.
    if policy != "yolo" { if kind == "pty" { app.preferences.values.newSessionTerminalPolicy = policy } else { app.preferences.values.newSessionPolicy = policy } }
    var account = runtime.account.isEmpty ? nil : runtime.account, model = runtime.choosesModel ? runtime.modelID : nil, effort = runtime.effort.isEmpty ? nil : runtime.effort
    if runtime.usesAPI {
      guard let chosen = runtime.chosen, let choice = runtime.choice else { return }
      // The daemon keeps the connection this session starts with, whatever happens to the source.
      account = try await app.providers.change(client, .bind(chosen.source, route: choice.routeId, key: choice.credentialId, agent: agent)).boundAccount()
      Task { await app.providers.readAccounts() }
      effort = effort ?? (["opencode", "agy"].contains(agent) ? nil : chosen.route.defaultEffort)
      // The terminal validates effort before resolving the bound account's model.
      model = kind == "pty" && effort != nil ? chosen.route.model : nil
    }
    app.preferences.values.newSessionSource = runtime.usesAPI ? runtime.choice : ["shell", "deepseek", "grok", "trae"].contains(agent) ? app.preferences.values.newSessionSource : nil
    let title = agent == "shell" ? "Terminal" : "\(name) · \((project as NSString).lastPathComponent)"
    if kind == "structured" {
      var request = NewAgentSession(agent: AgentKind(rawValue: agent), title: title, workspace: project, approvalPolicy: policy)
      (request.accountId, request.model, request.effort) = (account, model, effort)
      let session = try await client.create(request)
      app.store.adopt(session)
      window.open(session.id)
      do { try await client.say(session.id, draft.text, attachments: draft.pictures) } catch {
        // It is open by now: what was written goes on there, with what went wrong.
        guard let chat = (self.window?.windowController as? WindowController)?.chat(session.id) else { throw error }
        chat.composer.takeBack(draft.text)
        chat.composer.report(describe(error))
      }
    } else {
      var request = NewTerminal(title: title, workspace: project, agent: AgentKind(rawValue: agent))
      request.approvalPolicy = policy
      (request.accountId, request.model, request.effort) = (account, model, effort)
      let session = try await client.create(request)
      app.store.adopt(session)
      window.open(session.id)
    }
  }

  // MARK: Layout

  override func layout() {
    super.layout()
    let gutter = min(64, max(28, bounds.width * 0.05)), width = max(120, min(760, bounds.width - 2 * gutter)).rounded(.down), x = ((bounds.width - width) / 2).rounded(.down)
    let list = NSSize(width: min(width, 460), height: CGFloat(StartRows.count(model)) * 32)
    guard composes else {
      let top = max(40, ((bounds.height - 34 - list.height) * 0.42).rounded())
      none.frame = NSRect(x: x, y: top, width: width, height: 22)
      rows.frame = NSRect(x: ((bounds.width - list.width) / 2).rounded(), y: top + 34, width: list.width, height: min(list.height, max(0, bounds.height - top - 42)))
      return
    }
    if composer.frame.width != width { composer.setFrameSize(NSSize(width: width, height: composer.frame.height)); composer.layoutSubtreeIfNeeded() }
    let height = min(composer.wantedHeight, max(115, bounds.height - 150))
    // A little above the middle, where the eye rests. The sessions below do not move it.
    let top = max(70, ((bounds.height - height) * 0.38).rounded())
    let wide = min(width, place.wantedWidth + 10)
    place.frame = NSRect(x: ((bounds.width - wide) / 2).rounded(), y: top - 56, width: wide, height: 36)
    composer.frame = NSRect(x: x, y: top, width: width, height: height)
    composer.needsLayout = true
    let under = top + height + 8, choices = min(composer.skills.wantedHeight, max(0, bounds.height - under - 8))
    composer.skills.frame = NSRect(x: x, y: under, width: width, height: choices)
    rows.frame = NSRect(x: ((bounds.width - list.width) / 2).rounded(), y: under + 14, width: list.width, height: min(list.height, max(0, bounds.height - under - 22)))
  }
}

/// The sessions to go back to: those that wait first, then the latest.
struct StartRows: View {
  let model: WindowModel
  private var app: AppModel { model.app }
  @MainActor private static func found(_ model: WindowModel) -> (offline: Bool, sessions: [Session]) {
    let app = model.app
    let live = app.sorted(app.store.sessions.values.filter { !$0.isArchived && (!app.isInner($0) || $0.needsAttention) })
    let offline = app.store.link != .online && app.store.link != .connecting || app.daemonState == .starting
    return (offline, Array(live.filter(\.needsAttention).prefix(4)) + live.filter { !$0.needsAttention }.prefix(4))
  }
  @MainActor static func count(_ model: WindowModel) -> Int { let all = found(model); return all.sessions.count + (all.offline ? 1 : 0) }

  var body: some View {
    // Laid out only while it is on screen.
    if model.tab == nil, model.page == nil {
      let all = Self.found(model)
      VStack(spacing: 2) {
        if all.offline {
          StartRow(title: app.daemonState == .starting ? L("Starting the background service…", "正在启动后台服务…") : L("The background service is not running", "后台服务没有运行"),
            detail: app.daemonProblem ?? (app.daemonState == .starting ? "" : L("Click to start it", "点击启动")), icon: Icon.image("server", 15), mark: app.daemonState == .starting ? .working : .failed) { app.startDaemon() }
            .disabled(app.daemonState == .starting)
        }
        ForEach(all.sessions) { session in row(session) }
      }
      .foregroundStyle(Color(Theme.text)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
  }

  private func row(_ session: Session) -> some View {
    let member = app.inner(session), state = app.attention(for: session)
    let detail = !state.waiting ? member?.group ?? app.projectName(session.workspace)
      : session.status == .waitingPermission || session.status == .waitingApproval ? L("Needs your approval", "等你批准") : L("Waiting for an answer", "等你回答")
    return StartRow(title: member?.name ?? session.label, detail: detail, icon: Icon.agent(session.agent.rawValue), mark: Mark(session, state)) { model.visit(session.id) }
  }
}

private struct StartRow: View {
  let title, detail: String
  let icon: NSImage
  let mark: Mark
  let action: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 9) {
        Image(nsImage: icon).foregroundStyle(Color(Theme.muted))
        Text(title).font(.ui(size: 13)).lineLimit(1)
        Spacer(minLength: 8)
        Text(detail).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1).truncationMode(.middle)
        if mark.isNews { Circle().fill(Color(mark.color)).frame(width: 7, height: 7) }
      }
      .padding(.horizontal, 10).frame(height: 30)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(hovering ? Theme.hover : .clear)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).onHover { hovering = $0 }
    .accessibilityElement(children: .ignore).accessibilityLabel([title, detail, mark.spoken].filter { !$0.isEmpty }.joined(separator: ", ")).accessibilityAddTraits(.isButton).accessibilityAction { action() }
  }
}
