import ProsperoKit
import SwiftUI

/// Starts a session: where, which agent, signed in how, with which model.
struct NewSessionSheet: View {
  var cwd: String?
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var folder = ""
  @State private var agent = "claude"
  @State private var terminal = false
  @State private var plan = false
  @State private var policy = "standard"
  @State private var accounts: [Account] = []
  @State private var sources: [ModelSource] = []
  @State private var auth = Auth.standard
  @State private var models: Computer.Models?
  @State private var chosenModel = ""
  @State private var effort = ""
  @State private var preset = ""
  @State private var goal = ""
  @State private var resume: ResumableConversation?
  @State private var picking = false
  @State private var resuming = false
  @State private var confirmYolo = false
  @State private var started: Date?
  @State private var failure: Failure?
  @State private var conflict: String?
  /// The sign-in a link asked for, kept over the change of agent that comes with it.
  @State private var wanted: Auth?

  enum Auth: Hashable { case standard, account(String), route(source: String, route: String) }

  private var computer: Computer? { model.computer }
  private var isChat: Bool { Agents.chat.contains(agent) && !terminal }
  private var kind: String { terminal || !Agents.chat.contains(agent) ? "pty" : "structured" }

  var body: some View {
    NavigationStack {
      Form {
        Section("工作区") {
          Menu {
            ForEach(known, id: \.self) { path in Button(Words.short(path)) { folder = path } }
            Divider()
            Button("浏览电脑上的文件夹…", systemImage: "folder") { picking = true }
          } label: {
            HStack {
              Image(systemName: "folder").foregroundStyle(.tint)
              Text(folder.isEmpty ? "选择文件夹" : Words.short(folder)).foregroundStyle(folder.isEmpty ? .secondary : .primary).lineLimit(1).truncationMode(.head)
              Spacer()
              Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(.tertiary)
            }
          }.accessibilityIdentifier("workspace")
        }
        Section("Agent") {
          Chips(options: Agents.all, selection: $agent) { name in
            HStack(spacing: 6) { AgentGlyph(agent: name, size: 15); Text(Agents.name(name)) }
          }
        }
        if agent != "shell" {
          Section {
            let logins: [Auth] = [.standard] + accounts.subscriptions.filter { $0.agent.rawValue == agent }.map { Auth.account($0.id) } + routes.map(\.tag)
            if logins.count > 1 {
              ChipRow(title: "登录") {
                Chips(logins, selection: $auth) { login in
                  switch login {
                  case .standard: "默认"
                  case .account(let id): accounts.subscriptions.first { $0.id == id }?.name ?? "订阅"
                  default: routes.first { $0.tag == login }.map { "\($0.source.name) · \($0.route.name)" } ?? "API"
                  }
                }
              }
            }
            if isChat, let models, !models.models.isEmpty, !isRoute {
              ChipRow(title: "模型") { Chips([""] + models.models.map(\.id), selection: $chosenModel) { id in id.isEmpty ? "默认" : models.models.first { $0.id == id }?.label ?? id } }
              let efforts = models.models.first { $0.id == chosenModel }?.supportedEfforts ?? models.models.first { $0.isDefault == true }?.supportedEfforts ?? []
              if !efforts.isEmpty { ChipRow(title: "强度") { Chips([""] + efforts, selection: $effort) { $0.isEmpty ? "默认" : $0 } } }
            }
            if isChat, let presets = models?.presets, !presets.isEmpty {
              ChipRow(title: "预设") { Chips([""] + presets.map(\.id), selection: $preset) { id in id.isEmpty ? "默认" : presets.first { $0.id == id }?.name ?? id } }
            }
          } header: { Text("账号与模型") } footer: { if let error = models?.error, !error.isEmpty { Text(error) } }
          Section("更多") {
            if Agents.chat.contains(agent) { Toggle("在终端里运行", isOn: $terminal) }
            if isChat { Toggle("Plan 模式（先计划，不改文件）", isOn: $plan) }
            ChipRow(title: "审批") {
              Chips(["strict", "standard", "yolo"], selection: Binding(get: { policy }, set: { if $0 == "yolo" { confirmYolo = true } else { policy = $0 } })) { ["strict": "严格", "standard": "标准", "yolo": "YOLO"][$0] ?? $0 }
            }
            if isChat, ["claude", "codex", "deepseek", "pi", "agy"].contains(agent) {
              Button { resuming = true } label: {
                HStack { Text("接回本机对话").foregroundStyle(.primary); Spacer(); Text(resume?.title ?? "不接回").foregroundStyle(.secondary).lineLimit(1) }
              }
            }
            if isChat, resume == nil { TextField("Goal：让它一直做到完成的目标（可选）", text: $goal, axis: .vertical).lineLimit(1...4) }
          }
        }
        if let conflict { Section { Label(conflict, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }
      }
      .navigationTitle("新建会话").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button(started == nil ? "取消" : "停止等待") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          if let started { TimelineView(.periodic(from: started, by: 1)) { now in
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("\(Int(now.date.timeIntervalSince(started))) 秒").monospacedDigit().font(.footnote) }
          } } else { Button("创建", action: create).disabled(folder.isEmpty || computer?.isOnline != true) }
        }
      }
      .safeAreaInset(edge: .bottom) {
        if let started { TimelineView(.periodic(from: started, by: 1)) { now in
          if now.date.timeIntervalSince(started) >= 12 { Text("电脑正在启动 agent，可能还要一会儿。停止等待不会取消电脑上的创建。").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding() }
        } }
      }
      .sheet(isPresented: $picking) { if let computer { FolderPicker(computer: computer) { folder = $0 } } }
      .sheet(isPresented: $resuming) { if let computer { ConversationPicker(computer: computer, agent: agent, account: accountId) { resume = $0; if let cwd = $0?.cwd { folder = cwd } } } }
      .confirmationDialog("YOLO 模式", isPresented: $confirmYolo, titleVisibility: .visible) {
        Button("不再询问，直接执行", role: .destructive) { policy = "yolo" }
      } message: { Text("agent 会不经询问地执行命令和改文件。只在你信任这个文件夹里的内容时使用。") }
      .failure($failure)
    }
    .interactiveDismissDisabled(started != nil)
    .task {
      folder = cwd ?? known.first ?? ""
      guard let computer else { return }
      let launch = model.launch
      model.launch = nil
      if launch?.browse == true { picking = true }
      if let name = launch?.agent, Agents.all.contains(name) { agent = name }
      accounts = (try? await computer.account("agent.accounts.list").accounts) ?? []
      sources = (try? await computer.sources(.list).sources) ?? []
      if let launch { apply(launch) }
    }
    .task(id: agent + "\(auth)") { await loadModels() }
    .onChange(of: agent) { auth = wanted ?? .standard; wanted = nil; chosenModel = ""; effort = ""; preset = ""; resume = nil; conflict = nil; if !Agents.chat.contains(agent) { terminal = false } }
  }

  /// Folders used before on this computer, the latest first.
  private var known: [String] {
    guard let computer else { return [] }
    let prefs = model.prefs(computer.id)
    var seen = Set<String>()
    return (computer.sessions.values.sorted { $0.createdAt > $1.createdAt }.map(\.cwd) + prefs.workspaces).filter { !prefs.hidden.contains($0) && seen.insert($0).inserted }.prefix(12).map { $0 }
  }
  private var routes: [(source: ModelSource, route: ModelSource.Route, tag: Auth)] {
    sources.flatMap { source in source.routes(for: agent, kind).compactMap { route in route.id.map { (source, route, Auth.route(source: source.id, route: $0)) } } }
  }
  private var isRoute: Bool { if case .route = auth { true } else { false } }
  private var accountId: String? { if case .account(let id) = auth { id } else { nil } }

  /// The account a link named decides the agent and how it signs in; without
  /// one, `authMode=source` takes the first model source that fits.
  private func apply(_ launch: AppModel.Launch) {
    var name = agent, next: Auth?
    if let account = accounts.first(where: { $0.id == launch.account }) {
      if let bound = account.modelSource { name = account.runs; next = .route(source: bound.sourceId, route: bound.routeId) }
      else if account.isSubscription { name = account.agent.rawValue; next = .account(account.id) }
    } else if launch.auth == "source" {
      next = sources.flatMap { source in source.routes(for: agent, kind).compactMap { route in route.id.map { Auth.route(source: source.id, route: $0) } } }.first
    }
    guard let next, Agents.all.contains(name) else { return }
    if name == agent { auth = next } else { wanted = next; agent = name }
  }

  private func loadModels() async {
    models = nil
    guard let computer, Agents.chat.contains(agent), !isRoute else { return }
    models = try? await computer.launchModels(agent: agent, account: accountId)
  }

  private func create() {
    guard let computer else { return }
    started = Date(); conflict = nil
    Task {
      defer { started = nil }
      do {
        var new = Computer.NewSession(agent: agent, cwd: folder)
        new.kind = kind == "pty" ? .pty : .structured
        new.approvalPolicy = policy
        switch auth {
        case .standard: break
        case .account(let id): new.accountId = id
        case .route(let sourceId, let routeId):
          // A model source becomes an account of the agent, made for this source and model.
          guard let source = sources.first(where: { $0.id == sourceId }) else { break }
          new.accountId = try await computer.sources(.bind(source, route: routeId, key: nil, agent: agent)).accountId
        }
        if isChat {
          if plan { new.mode = "plan" }
          if !chosenModel.isEmpty, !isRoute { new.model = chosenModel }
          if !effort.isEmpty, !isRoute { new.effort = effort }
          if !preset.isEmpty { new.agentPreset = preset }
          if let resume { new.resume = (resume.id, resume.title, false) }
          let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
          if !text.isEmpty, resume == nil { new.goal = text }
        }
        let session = try await computer.create(new)
        Haptics.success()
        model.change(computer.id) { $0.hidden.remove(session.cwd) }
        model.tab = session.agent == .shell ? .terminals : .sessions
        model.opened(computer.id, session.id)
        model.open(session.kind == .pty ? .terminal(host: computer.id, sid: session.id) : .session(host: computer.id, sid: session.id))
        if let text = new.goal, session.kind == .structured { computer.send(session.id, text) }
        dismiss()
      } catch let error as WireFailure where error.reason == "conversation_active_writer" || error.code == "conflict" {
        conflict = "这段对话正在电脑上使用。请先在电脑上结束它，或不接回、新开一段对话。"
      } catch { failure = Failure(text: Words.error(error)) }
    }
  }
}

/// Conversations the agent had on the computer itself, to go on with here.
struct ConversationPicker: View {
  var computer: Computer
  var agent: String
  var account: String?
  var chosen: (ResumableConversation?) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var found: [ResumableConversation]?
  @State private var problem: String?

  var body: some View {
    NavigationStack {
      List {
        Button("不接回，新开一段对话") { chosen(nil); dismiss() }
        if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        else if let found {
          if found.isEmpty { Text("没有找到对话").foregroundStyle(.secondary) }
          ForEach(found) { item in
            Button { chosen(item); dismiss() } label: {
              VStack(alignment: .leading, spacing: 3) {
                Text(item.title).foregroundStyle(.primary).lineLimit(2)
                Text("\(Words.short(item.cwd)) · \(Words.ago(item.updatedAt))").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
              }
            }
          }
        } else { HStack { Spacer(); ProgressView(); Spacer() } }
      }
      .navigationTitle("本机对话").navigationBarTitleDisplayMode(.inline)
      .searchable(text: $query, prompt: "搜索对话")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }
    .task(id: query) {
      try? await Task.sleep(for: .milliseconds(query.isEmpty ? 0 : 300))
      guard !Task.isCancelled else { return }
      do { found = try await computer.conversations(agent: agent, account: account, query: query); problem = nil } catch { if !Task.isCancelled { problem = Words.error(error) } }
    }
  }
}
