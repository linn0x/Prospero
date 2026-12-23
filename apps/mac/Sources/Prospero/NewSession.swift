import ProsperoKit
import SwiftUI

struct NewSessionForm: View {
  let app: AppModel
  @State var project: String
  /// The model to start with, when the form was opened for it.
  var source: SourceChoice?
  /// Set when the new session works for this one.
  var parent: Session?
  var done: (Session?) -> Void

  private struct Catalog: Decodable {
    struct Model: Decodable, Identifiable { var id, label: String; var supportedEfforts: [String]; var isDefault: Bool? }
    var models: [Model]
  }
  @State private var agent = "claude"
  /// "structured" is a conversation, "pty" the agent's own terminal interface.
  @State private var kind = "pty"
  @State private var policy = "standard"
  @State private var model = ""
  @State private var effort = ""
  @State private var catalog: Catalog?
  /// Paid by use through a model source, not by a subscription.
  @State private var usesAPI = false
  @State private var choice: SourceChoice?
  @State private var account = ""
  @State private var creating = false
  @State private var task = ""
  @State private var opens = true
  @State private var error: String?

  private static let agents = ["claude", "codex", "agy", "pi", "opencode", "grok", "trae", "deepseek", "shell"]
  private static let converse = ["claude", "codex", "agy", "pi", "opencode", "deepseek"]
  private var kinds: [(String, String)] {
    if parent != nil { return [("structured", L("Conversation", "对话"))] }
    if usesAPI, agent == "opencode" { return [("structured", L("Conversation", "对话"))] }
    return (Self.converse.contains(agent) ? [("structured", L("Conversation", "对话"))] : []) + (agent == "deepseek" ? [] : [("pty", agent == "shell" ? L("Terminal", "终端") : L("Agent TUI · Terminal", "终端 (Agent TUI)"))])
  }
  /// These accept a model and effort at launch.
  private var choosesModel: Bool { ["claude", "codex", "agy", "pi", "deepseek"].contains(agent) }
  private var choices: [Account] { app.providers.subscriptions.filter { $0.runs == agent && $0.opens(kind) } }
  private var sources: [ModelSource] { (app.providers.sources ?? []).filter { !$0.routes(for: agent, kind).isEmpty } }
  /// Offered as soon as there is a source, even one for other agents.
  private var takesAPI: Bool { app.providers.sources?.isEmpty == false && ["claude", "codex", "opencode", "pi", "agy"].contains(agent) }
  private var chosen: (source: ModelSource, route: ModelSource.Route)? { usesAPI ? choice?.find(in: app.providers.sources ?? [], for: agent, kind) : nil }
  private var efforts: [String] { usesAPI ? (["opencode", "agy"].contains(agent) ? [] : chosen?.route.efforts ?? []) : catalog?.models.first { $0.id == model }?.supportedEfforts ?? [] }

  private static let policies: [(String, String, String)] = [
    ("strict", L("Strict", "严格"), L("Asks before every action that changes something.", "每个会改变内容的操作都先请求确认。")),
    ("standard", L("Tiered", "分级"), L("Reading in the workspace is allowed; writing files, changing state, sensitive paths and dangerous commands ask first.",
      "工作区只读操作自动放行，写入文件、变更状态、敏感路径或高危命令前请求确认。")),
    ("yolo", L("Auto (YOLO)", "自动（YOLO）"), L("Runs everything without asking.", "所有操作直接执行，不再询问。")),
  ]

  private func field(_ title: String, note: String? = nil, @ViewBuilder _ control: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.ui(size: 14, weight: .medium))
      control()
      if let note { Text(note).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(parent == nil ? L("New Session", "新建会话") : L("Start a Child Session", "派发子会话")).font(.ui(size: 16, weight: .semibold)).padding(18)
      VStack(alignment: .leading, spacing: 20) {
        if parent != nil {
          field(L("Task", "任务"), note: L("It works on its own and reports back to this conversation. It runs everything without asking.", "子会话独立工作，完成后把结果带回当前对话。它的所有操作都直接执行，不再询问。")) {
            TextEditor(text: $task).font(.ui(size: 14)).scrollContentBackground(.hidden).padding(8).frame(height: 96)
              .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(Theme.content))).overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(Theme.borderStrong)))
              .accessibilityLabel(L("Task", "任务"))
          }
        }
        field(L("Workspace", "工作区"), note: project.isEmpty ? nil : (project as NSString).abbreviatingWithTildeInPath) {
          HStack(spacing: 8) {
            Choice(value: $project, options: (app.projects.contains(project) || project.isEmpty ? app.projects : [project] + app.projects).map { ($0, app.projectName($0)) }, name: L("Workspace", "工作区"))
            Button { app.chooseProject(in: nil) { project = $0 } } label: {
              Image(nsImage: Icon.image("folder-plus", 16)).frame(width: 32, height: 32).overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(Theme.borderStrong))).contentShape(Rectangle())
            }.buttonStyle(.plain).help(L("Add Workspace", "新增工作区")).accessibilityLabel(L("Add Workspace", "新增工作区"))
          }
        }
        HStack(alignment: .top, spacing: 16) {
          field("Agent") { Choice(value: $agent, options: (parent == nil ? Self.agents : Self.converse).map { ($0, Session.agentNames[$0] ?? $0) }, name: "Agent") }
          if parent == nil { field(L("Session type", "会话类型")) { Choice(value: $kind, options: kinds, name: L("Session type", "会话类型")).disabled(kinds.count < 2) } }
        }
        if takesAPI || choosesModel || choices.count > 1 {
          VStack(alignment: .leading, spacing: 14) {
            if takesAPI {
              Segments(value: $usesAPI, options: [(false, L("Subscription", "订阅账号")), (true, L("API", "API 模型源"))])
            }
            if usesAPI { apiModel } else { subscriptionModel }
          }
          .padding(14).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(Theme.content).opacity(0.6)))
          .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(Theme.border)))
        }
        if agent != "shell", parent == nil {
          field(L("Approval", "操作确认"), note: Self.policies.first { $0.0 == policy }?.2) { Choice(value: $policy, options: Self.policies.map { ($0.0, $0.1) }, name: L("Approval", "操作确认")) }
        }
        if !usesAPI, !choices.isEmpty, !choices.contains(where: \.usable) {
          Text(L("\(Session.agentNames[agent] ?? agent) is not installed or not signed in on this Mac.", "这台 Mac 上没有安装或没有登录 \(Session.agentNames[agent] ?? agent)。"))
            .foregroundStyle(Color(Theme.yellow)).font(.ui(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
        if let error { Text(error).foregroundStyle(Color(Theme.red)).font(.ui(size: 13)).fixedSize(horizontal: false, vertical: true) }
      }.padding(.horizontal, 18).padding(.bottom, 20)
      Rectangle().fill(Color(Theme.border)).frame(height: 1)
      HStack(spacing: 8) {
        if parent != nil { Toggle(L("Open it now", "派发后打开"), isOn: $opens).toggleStyle(.checkbox).font(.ui(size: 13)) }
        Spacer()
        if creating { ProgressView().controlSize(.small) }
        Button(L("Cancel", "取消")) { done(nil) }.keyboardShortcut(.cancelAction).buttonStyle(PillStyle())
        Button { create() } label: { HStack(spacing: 6) { Image(nsImage: Icon.image("plus", 15)); Text(parent == nil ? L("Create Session", "创建会话") : L("Start", "派发")) } }
          .keyboardShortcut(.defaultAction).buttonStyle(PillStyle(prominent: true)).disabled(project.isEmpty || usesAPI && chosen == nil || parent != nil && task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }.padding(.horizontal, 16).padding(.vertical, 13)
    }
    .foregroundStyle(Color(Theme.text)).tint(Color(Theme.accent))
    .frame(width: 600).background(Color(Theme.popover))
    .disabled(creating)
    .onAppear {
      agent = app.preferences.values.newSessionAgent
      if parent != nil, !Self.converse.contains(agent) { agent = "claude" }
      usesAPI = app.preferences.values.newSessionSource != nil && takesAPI
      if let source, let route = app.providers.sources?.first(where: { $0.id == source.sourceId })?.routes.first(where: { $0.id == source.routeId }) {
        usesAPI = true
        if !route.protocol.agents("structured").contains(agent) { agent = route.protocol.agents("structured")[0] }
      }
      chooseKind(); chooseSource()
    }
    .onChange(of: kind) { chooseAccount(); chooseSource() }
    .onChange(of: model) { effort = "" }
    .onChange(of: choice) { effort = "" }
    .onChange(of: usesAPI) { effort = ""; chooseKind(); chooseSource() }
    .task {
      await app.providers.readSources()
      if source == nil, app.preferences.values.newSessionSource != nil, takesAPI { usesAPI = true }
      chooseSource()
      await app.providers.readAccounts()
      chooseAccount()
    }
    .onChange(of: agent) { if usesAPI, !takesAPI { usesAPI = false }; chooseKind(); chooseAccount(); chooseSource() }
    .task(id: agent + account) {
      model = ""; catalog = nil
      guard choosesModel, let client = app.store.client else { return }
      catalog = try? await client.get("/v1/launch/models", ["agent": agent, "accountId": account.isEmpty ? nil : account], timeout: 30)
    }
  }

  @ViewBuilder private var subscriptionModel: some View {
    if choices.count > 1 {
      field(L("Account", "订阅账号")) { Choice(value: $account, options: choices.map { let name = $0.isNative ? L("This Mac’s sign-in", "本机登录") : $0.name; return ($0.id, $0.usable ? name : name + L(" (not signed in)", "（未登录）")) }, name: L("Account", "订阅账号")) }
    }
    if choosesModel {
      HStack(alignment: .top, spacing: 16) {
        field(L("Model", "模型")) { Choice(value: $model, options: [("", L("Default", "默认"))] + (catalog?.models ?? []).map { ($0.id, $0.label) }, name: L("Model", "模型")) }
        effortField
      }
    }
  }
  private var effortField: some View {
    field(L("Effort", "推理强度")) {
      Choice(value: $effort, options: [("", L("Default", "默认"))] + efforts.map { ($0, $0) }, name: L("Effort", "推理强度")).disabled(efforts.isEmpty).opacity(efforts.isEmpty ? 0.5 : 1)
    }
  }
  @ViewBuilder private var apiModel: some View {
    if let choice, let chosen {
      HStack(alignment: .top, spacing: 16) {
        field(L("Source", "模型源")) {
          Choice(value: Binding { choice.sourceId } set: { id in if let source = sources.first(where: { $0.id == id }) { self.choice = .first(in: [source], for: agent, kind, preferred: nil) } }, options: sources.map { ($0.id, $0.name) }, name: L("Source", "模型源"))
        }
        field(L("Model", "模型")) {
          Choice(value: Binding { choice.routeId } set: { self.choice = SourceChoice(sourceId: choice.sourceId, routeId: $0) }, options: chosen.source.routes(for: agent, kind).map { ($0.id ?? "", $0.name) }, name: L("API model", "API 模型"))
        }
      }
      if chosen.source.credentials.count > 1 || !efforts.isEmpty {
        HStack(alignment: .top, spacing: 16) {
          if chosen.source.credentials.count > 1 {
            field(L("Key", "密钥")) {
              Choice(value: Binding { choice.credentialId ?? "" } set: { self.choice?.credentialId = $0.isEmpty ? nil : $0 }, options: [("", L("Default", "默认") + " · " + (chosen.source.credentials.first { $0.id == chosen.route.credentialId }?.name ?? ""))] + chosen.source.credentials.filter { $0.id != chosen.route.credentialId }.map { ($0.id, $0.name) }, name: L("Key", "密钥"))
            }
          }
          if !efforts.isEmpty { effortField }
        }
      }
    } else {
      Text(L("No model source has a model that \(Session.agentNames[agent] ?? agent) can use here. Add one in Settings, under Model Sources.", "没有 \(Session.agentNames[agent] ?? agent) 可用的 API 模型，请到“设置 › 模型源”添加。"))
        .font(.ui(size: 13)).foregroundStyle(Color(Theme.yellow)).fixedSize(horizontal: false, vertical: true)
    }
  }

  private func chooseKind() {
    if parent != nil { return kind = "structured" }
    let wanted = app.preferences.values.newSessionKinds[agent] ?? (agent == "opencode" ? "pty" : "structured")
    kind = kinds.first { $0.0 == wanted }?.0 ?? kinds[0].0
  }
  private func chooseAccount() { account = (choices.first { $0.isDefault } ?? choices.first)?.id ?? "" }

  private func chooseSource() {
    choice = usesAPI ? .first(in: app.providers.sources ?? [], for: agent, kind, preferred: choice ?? source ?? app.preferences.values.newSessionSource) : nil
  }

  private func startChild(of parent: Session) {
    Task {
      do {
        guard let client = app.store.client else { throw URLError(.cannotConnectToHost) }
        var child = NewChild(agent: AgentKind(rawValue: agent), task: task.trimmingCharacters(in: .whitespacesAndNewlines))
        if project != parent.workspace { child.workspace = project }
        if usesAPI, let chosen, let choice {
          (child.sourceId, child.routeId, child.credentialId, child.revision) = (choice.sourceId, choice.routeId, choice.credentialId, chosen.source.revision)
        } else {
          (child.accountId, child.model) = (account.isEmpty ? nil : account, model.isEmpty ? nil : model)
        }
        child.effort = effort.isEmpty ? nil : effort
        let id = try await client.create(child, of: parent.id)
        let session = try await client.session(id)
        app.store.adopt(session)
        done(opens ? session : nil)
      } catch { self.error = describe(error); creating = false }
    }
  }

  private func create() {
    creating = true
    error = nil
    if let parent { return startChild(of: parent) }
    app.preferences.values.newSessionAgent = agent
    app.preferences.values.newSessionKinds[agent] = kind
    Task {
      do {
        guard let client = app.store.client else { throw URLError(.cannotConnectToHost) }
        var account = account.isEmpty ? nil : account, model = model.isEmpty ? nil : model, effort = effort.isEmpty ? nil : effort
        if usesAPI {
          guard let chosen, let choice else { return creating = false }
          // The daemon keeps the connection this session starts with, whatever happens to the source.
          account = try await client.sources(.bind(chosen.source, route: choice.routeId, key: choice.credentialId, agent: agent)).accountId
          model = nil
          effort = effort ?? (["opencode", "agy"].contains(agent) ? nil : chosen.route.defaultEffort)
        }
        app.preferences.values.newSessionSource = usesAPI ? choice : ["shell", "deepseek", "grok", "trae"].contains(agent) ? app.preferences.values.newSessionSource : nil
        let name = Session.agentNames[agent] ?? agent
        let title = agent == "shell" ? "Terminal" : "\(name) · \((project as NSString).lastPathComponent)"
        if kind == "structured" {
          var request = NewAgentSession(agent: AgentKind(rawValue: agent), title: title, workspace: project, approvalPolicy: policy)
          request.accountId = account
          request.model = model
          request.effort = effort
          let session = try await client.create(request)
          app.store.adopt(session)
          return done(session)
        }
        var request = NewTerminal(title: title,
          workspace: project, agent: AgentKind(rawValue: agent))
        request.approvalPolicy = policy
        request.accountId = account
        request.model = model
        request.effort = effort
        let session = try await client.create(request)
        app.store.adopt(session)
        done(session)
      } catch {
        self.error = describe(error)
        creating = false
      }
    }
  }
}
