import ProsperoKit
import SwiftUI

struct NewSessionForm: View {
  let app: AppModel
  @State private var project: String
  /// The model to start with, when the form was opened for it.
  private let source: SourceChoice?
  /// Set when the new session works for this one.
  private let parent: Session?
  private let done: (Session?) -> Void
  @State private var runtime: RuntimeChoice
  @State private var policy = "standard"
  @State private var creating = false
  @State private var task = ""
  @State private var opens = true
  @State private var error: String?

  private let draft: AppModel.Draft?

  init(app: AppModel, project: String, source: SourceChoice? = nil, parent: Session? = nil, draft: AppModel.Draft? = nil, done: @escaping (Session?) -> Void) {
    self.draft = draft
    self.app = app; self.source = source; self.parent = parent; self.done = done
    _project = State(initialValue: draft?.project ?? project)
    _runtime = State(initialValue: draft?.runtime ?? RuntimeChoice(app))
    _policy = State(initialValue: draft?.policy ?? "standard")
  }

  private static let agents = ["claude", "codex", "agy", "pi", "opencode", "grok", "trae", "deepseek", "shell"]
  private var agent: String { runtime.agent }
  private var kind: String { runtime.kind }
  private var kinds: [(String, String)] {
    if parent != nil { return [("structured", L("Conversation", "对话"))] }
    if runtime.usesAPI, agent == "opencode" { return [("structured", L("Conversation", "对话"))] }
    return (RuntimeChoice.converse.contains(agent) ? [("structured", L("Conversation", "对话"))] : []) + (agent == "deepseek" ? [] : [("pty", agent == "shell" ? L("Terminal", "终端") : L("Agent TUI · Terminal", "终端 (Agent TUI)"))])
  }

  private static let policies: [(String, String, String)] = [
    ("strict", L("Strict", "严格"), L("Asks before every action that changes something.", "每个会改变内容的操作都先请求确认。")),
    ("standard", L("Tiered", "分级"), L("Reading in the workspace is allowed; writing files, changing state, sensitive paths and dangerous commands ask first.",
      "工作区只读操作自动放行，写入文件、变更状态、敏感路径或高危命令前请求确认。")),
    ("yolo", L("Auto (YOLO)", "自动（YOLO）"), L("Runs everything without asking.", "所有操作直接执行，不再询问。")),
  ]

  private var remote: RemoteWorkspace? { app.remotes.workspace(project) }
  private var confirmationNote: String? {
    if kind != "pty" { return Self.policies.first { $0.0 == policy }?.2 }
    if policy == "yolo" { return Self.policies.last?.2 }
    if agent == "codex" {
      return policy == "strict" ? L("Read-only sandbox. Codex asks before untrusted commands.", "只读沙箱，执行不受信任的命令前请求确认。")
        : L("Codex can write in the workspace and request additional access.", "Codex 可写入工作区，需要额外权限时请求确认。")
    }
    return policy == "strict" ? L("Uses the CLI’s default approval mode.", "使用 CLI 默认的操作确认模式。") : L("The CLI accepts file edits automatically.", "CLI 自动接受文件编辑。")
  }
  /// Why it cannot begin yet.
  private var missing: String? {
    if remote != nil { return nil }
    if project.isEmpty { return L("Choose a workspace first.", "请先选择工作区。") }
    if parent != nil, task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L("Describe the task first.", "请先填写任务。") }
    if runtime.usesAPI, runtime.chosen == nil { return app.providers.sources == nil ? L("Reading the model sources…", "正在读取模型源…") : L("Choose a model source and model.", "请选择模型源和模型。") }
    return nil
  }
  private func manage(_ page: Page) {
    runtime.first = (runtime.modelID ?? "", runtime.effort)
    runtime.prefersSubscription = !runtime.usesAPI
    app.draft = .init(runtime: runtime, project: project, policy: policy)
    let window = app.front
    done(nil)
    window?.model.show(page)
  }
  private var action: String { remote != nil ? L("Open Remote Terminal", "打开远程终端") : parent == nil ? L("Create Session", "创建会话") : L("Start", "派发") }
  private var swarm: (name: String, go: () -> Void)? {
    if parent != nil || remote != nil { return nil }
    return (L("New Swarm…", "新建 Swarm…"), { startSwarm() })
  }
  private func startSwarm() {
    let window = app.front, folder = project
    done(nil)
    DispatchQueue.main.async { if let window { if folder.isEmpty { window.newSwarm(nil) } else { SwarmForms.create(in: folder, window) } } }
  }

  @ViewBuilder private var fields: some View {
    HStack(alignment: .top, spacing: 16) {
      FormField("Agent") { Choice(value: $runtime.agent, options: (parent == nil ? Self.agents : RuntimeChoice.converse).map(runtime.agentOption), name: "Agent") }
      if parent == nil { FormField(L("Session type", "会话类型")) { Choice(value: $runtime.kind, options: kinds, name: L("Session type", "会话类型")).disabled(kinds.count < 2) } }
    }
    RuntimeFields(runtime: runtime)
    if agent != "shell", parent == nil {
      let choice = AgentKind(rawValue: agent)
      if kind == "pty", !choice.terminalPolicy {
        Text(L("This agent asks as its own configuration says.", "此终端的操作确认由 CLI 自身的配置决定。")).font(.callout).foregroundStyle(.secondary)
      } else if kind != "pty", !choice.chatApprovals {
        Text(L("Antigravity runs tools without asking outside Plan mode. Use its terminal for interactive approval.", "Antigravity 对话在执行模式下直接调用工具。如需交互确认，请使用终端。")).font(.callout).foregroundStyle(.orange)
      } else {
        FormField(L("Approval", "操作确认"), note: confirmationNote) {
          Choice(value: $policy, options: Self.policies.map { ($0.0, $0.1) }, name: L("Approval", "操作确认"))
        }
      }
    }
  }

  var body: some View {
    FormSheet(title: parent == nil ? L("New Session", "新建会话") : L("Start a Child Session", "派发子会话"), action: action,
      aside: swarm, busy: creating, ready: missing == nil && (remote != nil || runtime.isComplete), cancel: { done(nil) }, go: create) {
      if parent != nil {
        FormField(L("Task", "任务"), note: L("It works on its own and reports back to this conversation. It runs everything without asking.", "子会话独立工作，完成后把结果带回当前对话。它的所有操作都直接执行，不再询问。")) { LongField(name: L("Task", "任务"), text: $task) }
      }
      ProjectField(app: app, project: $project, remote: parent == nil)
      if remote == nil { fields }
      FormError(text: error)
    } extra: {
      if parent != nil { Toggle(L("Open it now", "派发后打开"), isOn: $opens).toggleStyle(.checkbox).font(.ui(size: 13)) }
      if let missing { Text(missing).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) }
    }
    .onAppear {
      if parent == nil { runtime.manage = manage }
      app.draft = nil
      if draft != nil { return }
      runtime.wanted = source
      runtime.agent = app.preferences.values.newSessionAgent
      if parent != nil, !RuntimeChoice.converse.contains(agent) { runtime.agent = "claude" }
      runtime.usesAPI = app.preferences.values.newSessionSource != nil && runtime.takesAPI
      if let source, let route = app.providers.sources?.first(where: { $0.id == source.sourceId })?.routes.first(where: { $0.id == source.routeId }) {
        runtime.usesAPI = true
        runtime.agent = route.protocol.launchAgent(preferring: agent, missing: app.providers.missingAgents)
      }
      chooseKind(); choosePolicy(); runtime.chooseSource()
    }
    .onChange(of: runtime.kind) { choosePolicy() }
    .onChange(of: runtime.usesAPI) { chooseKind() }
    .onChange(of: runtime.agent) { chooseKind() }
  }

  /// Conversations and terminals remember their own.
  private func choosePolicy() {
    let last = kind == "pty" ? app.preferences.values.newSessionTerminalPolicy : app.preferences.values.newSessionPolicy
    policy = last.flatMap { last in last != "yolo" && Self.policies.contains { $0.0 == last } ? last : nil } ?? "standard"
  }
  private func chooseKind() {
    if parent != nil { return runtime.kind = "structured" }
    let wanted = app.preferences.values.newSessionKinds[agent] ?? (agent == "opencode" ? "pty" : "structured")
    runtime.kind = kinds.first { $0.0 == wanted }?.0 ?? kinds[0].0
  }

  private func startChild(of parent: Session) {
    Task {
      do {
        guard let client = app.store.client else { throw URLError(.cannotConnectToHost) }
        var child = NewChild(agent: AgentKind(rawValue: agent), task: task.trimmingCharacters(in: .whitespacesAndNewlines))
        if project != parent.workspace { child.workspace = project }
        if let chosen = runtime.chosen, let choice = runtime.choice {
          (child.sourceId, child.routeId, child.credentialId, child.revision) = (choice.sourceId, choice.routeId, choice.credentialId, chosen.source.revision)
        } else {
          (child.accountId, child.model) = (runtime.account.isEmpty ? nil : runtime.account, runtime.modelID)
        }
        child.effort = runtime.effort.isEmpty ? nil : runtime.effort
        let id = try await client.create(child, of: parent.id)
        let session = try await client.session(id)
        app.store.adopt(session)
        done(opens ? session : nil)
      } catch { self.error = describe(error); creating = false }
    }
  }

  private func create() {
    if remote != nil {
      let window = app.front
      done(nil)
      return app.newTerminal(in: project) { window?.model.open($0) }
    }
    creating = true
    error = nil
    if let parent { return startChild(of: parent) }
    app.preferences.values.newSessionAgent = agent
    app.preferences.values.newSessionKinds[agent] = kind
    // Never asking again is chosen each time.
    if policy != "yolo" { if kind == "pty" { app.preferences.values.newSessionTerminalPolicy = policy } else { app.preferences.values.newSessionPolicy = policy } }
    Task {
      do {
        guard let client = app.store.client else { throw URLError(.cannotConnectToHost) }
        var account = runtime.account.isEmpty ? nil : runtime.account, model = runtime.choosesModel ? runtime.modelID : nil, effort = runtime.effort.isEmpty ? nil : runtime.effort
        if runtime.usesAPI {
          guard let chosen = runtime.chosen, let choice = runtime.choice else { return creating = false }
          // The daemon keeps the connection this session starts with, whatever happens to the source.
          account = try await app.providers.change(client, .bind(chosen.source, route: choice.routeId, key: choice.credentialId, agent: agent)).boundAccount()
          Task { await app.providers.readAccounts() }
          effort = effort ?? (["opencode", "agy"].contains(agent) ? nil : chosen.route.defaultEffort)
          // The terminal validates effort before resolving the bound account's model.
          model = kind == "pty" && effort != nil ? chosen.route.model : nil
        }
        app.preferences.values.newSessionSource = runtime.usesAPI ? runtime.choice : ["shell", "deepseek", "grok", "trae"].contains(agent) ? app.preferences.values.newSessionSource : nil
        let name = Session.agentNames[agent] ?? agent
        let title = agent == "shell" ? "Terminal" : "\(name) · \((project as NSString).lastPathComponent)"
        let session: Session
        if kind == "structured" {
          var request = NewAgentSession(agent: AgentKind(rawValue: agent), title: title, workspace: project, approvalPolicy: policy)
          (request.accountId, request.model, request.effort) = (account, model, effort)
          session = try await client.create(request)
        } else {
          var request = NewTerminal(title: title, workspace: project, agent: AgentKind(rawValue: agent))
          request.approvalPolicy = policy
          (request.accountId, request.model, request.effort) = (account, model, effort)
          session = try await client.create(request)
        }
        app.store.adopt(session)
        done(session)
      } catch {
        self.error = describe(error)
        creating = false
      }
    }
  }
}

/// Where the work happens, with a way to add a folder.
struct ProjectField: View {
  let app: AppModel
  @Binding var project: String
  /// Folders of other computers can be chosen too.
  var remote = false
  private var far: [(String, String)] { remote ? app.remotes.workspaces.map { ($0.id, app.projectName($0.id)) } : [] }
  private var note: String? {
    if let place = app.remotes.workspace(project) { return (app.remotes.host(place.host)?.name ?? "") + " · " + place.cwd + " · " + app.remotes.describe(place.host) }
    return project.isEmpty ? nil : (project as NSString).abbreviatingWithTildeInPath
  }
  var body: some View {
    let near = (app.projects.contains(project) || project.isEmpty || RemoteWorkspace.isRemote(project) ? app.projects : [project] + app.projects).map { ($0, app.projectName($0)) }
    FormField(L("Workspace", "工作区"), note: note) {
      if near.isEmpty, far.isEmpty {
        Button { app.chooseProject(in: nil) { project = $0 } } label: { IconLabel(L("Add Your First Workspace…", "添加第一个工作区…"), "folder-plus") }.buttonStyle(PillStyle())
      } else { HStack(spacing: 8) {
        Choice(value: $project, options: near, more: far.isEmpty ? nil : (L("On Other Computers", "其他电脑"), far), name: L("Workspace", "工作区"))
        Button { app.chooseProject(in: nil) { project = $0 } } label: {
          Image(nsImage: Icon.image("folder-plus", 16)).frame(width: 32, height: 32).overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(Theme.borderStrong))).contentShape(Rectangle())
        }.buttonStyle(.plain).help(L("Add Workspace", "新增工作区")).accessibilityLabel(L("Add Workspace", "新增工作区"))
      } }
    }
  }
}
