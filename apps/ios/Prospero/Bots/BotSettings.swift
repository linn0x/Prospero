import ProsperoKit
import SwiftUI

/// What an assistant runs on, what it may do, who it is, and the other assistants.
struct BotSettingsPage: View {
  var desk: BotDesk
  var bot: Bot
  /// The session of the thread on screen: its model is changed there.
  var session: String?
  var open: (BotThread?) -> Void
  var close: () -> Void
  @Environment(AppModel.self) private var model
  @State private var sources: [ModelSource] = []
  @State private var pending: Change?
  @State private var tuning = false
  @State private var editing: Edit?
  @State private var removing: Bot?

  struct Option: Identifiable {
    var source: ModelSource
    var route: ModelSource.Route
    var agent: String
    var id: String { source.id + "/" + (route.id ?? "") }
  }
  enum Change { case agent(String), route(Option) }
  struct Edit: Identifiable { var id = UUID(); var bot: Bot? }

  /// The models of the sources that can call tools, each with the agent that would run it.
  private var options: [Option] {
    sources.flatMap { source in
      source.routes.compactMap { route in
        let agents = route.protocol.agents("structured")
        guard source.enabled, route.works, route.id != nil, let first = agents.first else { return nil }
        return Option(source: source, route: route, agent: agents.contains(bot.agent) ? bot.agent : first)
      }
    }
  }

  var body: some View {
    let options = options, bound = bot.sourceBinding.map { $0.sourceId + "/" + $0.routeId } ?? ""
    Form {
      Section {
        Picker("Harness", selection: Binding(get: { bot.agent }, set: { pending = .agent($0) })) {
          ForEach(BotWords.agents + (BotWords.agents.contains(bot.agent) ? [] : [bot.agent]), id: \.self) { Text(Agents.name($0)).tag($0) }
        }
        Picker("API 模型源", selection: Binding(get: { bound }, set: { id in pending = options.first { $0.id == id }.map(Change.route) ?? .agent(bot.agent) })) {
          Text("不使用").tag("")
          ForEach(options) { Text($0.source.name + " · " + $0.route.name).tag($0.id) }
          if !bound.isEmpty, !options.contains(where: { $0.id == bound }) { Text(bot.model ?? "API 模型源").tag(bound) }
        }
        Button { tuning = true } label: { LabeledContent("对话模型与强度", value: [bot.model.map { Words.name($0) } ?? "默认", bot.effort].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.primary) }.disabled(session == nil)
      } header: { Text("运行方式") } footer: { Text("切换 Harness 或模型源后会开一条新的主对话，记忆与任务保留；旧对话留在分支话题里。") }
      Section("能力") {
        toggle("主动长期记忆", "对话自动带入长期记忆卡片", \.autoMemory)
        toggle("后台主动提醒", "定时任务完成时标红提醒", \.proactiveNotifications)
        toggle("多 Bot 协同", "允许派发任务给专职子 Bot", \.allowCrossWorkspace)
      }
      Section {
        LabeledContent("飞书", value: bot.feishu.enabled ? [BotWords.feishu(bot.feishuStatus.state), bot.feishuStatus.botName].compactMap { $0 }.joined(separator: " · ") : "未开启")
        if bot.feishu.enabled { Button("重连飞书长连接") { desk.act("feishu.reconnect") { _ in model.say("已触发飞书重连") } } }
      } footer: {
        Text(bot.feishu.enabled && ["error", "reconnecting"].contains(bot.feishuStatus.state) ? bot.feishuStatus.lastError ?? "" : "仅作为可选外挂渠道，可在桌面端配置密钥。")
      }
      Section("人设") {
        Button { editing = Edit(bot: bot) } label: {
          VStack(alignment: .leading, spacing: 3) {
            Text(bot.avatar + " " + bot.name).foregroundStyle(.primary)
            Text(bot.systemPrompt.isEmpty ? "编辑名称、头像与系统提示词" : bot.systemPrompt).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
          }
        }
      }
      Section("助理") {
        ForEach(desk.computer.bots ?? []) { other in
          Button { if other.id != bot.id { close(); model.open(.bot(host: desk.computer.id, bot: other.id, thread: nil)) } } label: {
            HStack {
              Text(other.avatar + " " + other.name).foregroundStyle(.primary)
              Spacer()
              Text(other.isMaster ? "主控" : "子 Bot").font(.footnote).foregroundStyle(.secondary)
              if other.id == bot.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }.contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .swipeActions {
            if !other.isMaster { Button("删除", systemImage: "trash") { removing = other }.tint(.red) }
            Button("编辑", systemImage: "pencil") { editing = Edit(bot: other) }
          }
        }
        Button("新建专职子 Bot", systemImage: "plus") { editing = Edit() }
      }
    }
    .disabled(desk.busy)
    .navigationTitle("设置")
    .sheet(isPresented: $tuning) { if let session { AgentSheet(computer: desk.computer, sid: session) } }
    .sheet(item: $editing) { edit in BotEditor(computer: desk.computer, bot: edit.bot) { id in close(); model.open(.bot(host: desk.computer.id, bot: id, thread: nil)) } }
    .confirmationDialog("切换运行方式？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible) {
      Button("切换并开始新的主对话") { if let pending { apply(pending) } }
    } message: { Text("记忆与任务保留；旧对话留在分支话题里。") }
    .confirmationDialog("删除子 Bot", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
      Button("删除", role: .destructive) { if let removing { remove(removing) } }
    } message: { Text("确定要删除「\(removing?.name ?? "")」吗？相关对话与记忆将被清理。") }
    .task { sources = (try? await desk.computer.sources(.list).sources) ?? [] }
  }

  private func toggle(_ title: String, _ about: String, _ path: WritableKeyPath<BotDraft, Bool>) -> some View {
    Toggle(isOn: Binding(get: { BotDraft(bot)[keyPath: path] }, set: { value in
      var draft = BotDraft(bot)
      draft[keyPath: path] = value
      desk.act("update", ["input": draft.json])
    })) { Text(title); Text(about) }
  }

  /// The model, effort and source of before belong to what it ran on, and go with it.
  private func apply(_ change: Change) {
    var draft = BotDraft(bot)
    desk.run {
      switch change {
      case .agent(let agent):
        draft.agent = agent; draft.accountId = nil; draft.model = nil; draft.effort = nil; draft.source = nil
      case .route(let option):
        guard let route = option.route.id, let account = try await desk.computer.sources(.bind(option.source, route: route, key: nil, agent: option.agent)).accountId else { throw FeatureError(code: "", message: "电脑未返回绑定的账号，请刷新后重试。") }
        draft.agent = option.agent; draft.accountId = account; draft.model = option.route.model
        draft.effort = option.route.protocol == .chat ? nil : option.route.defaultEffort
        draft.source = BotSource(sourceId: option.source.id, routeId: route, boundAccountId: account)
      }
      try await desk.send("update", ["input": draft.json])
      model.say("已切换到 " + Agents.name(draft.agent))
      open(nil)
    }
  }

  private func remove(_ other: Bot) {
    desk.run {
      try await desk.computer.bot("delete", ["botId": .string(other.id)])
      if other.id == bot.id { close(); model.path = [] }
    }
  }
}

/// A new assistant, or the name, sign and instructions of one that there is.
struct BotEditor: View {
  var computer: Computer
  var bot: Bot?
  var made: (String) -> Void = { _ in }
  @State private var draft: BotDraft
  @State private var busy = false
  @State private var problem: String?
  @Environment(\.dismiss) private var dismiss

  init(computer: Computer, bot: Bot?, made: @escaping (String) -> Void = { _ in }) {
    self.computer = computer; self.bot = bot; self.made = made
    _draft = State(initialValue: bot.map(BotDraft.init) ?? BotDraft())
  }

  private struct Role { var sign, name, about, words: String; var shares = false }
  private static let roles = [
    Role(sign: "🔍", name: "深度调研", about: "信息搜集、技术对比与结构化简报", words: "你是一位严谨的研究分析助理。回答先给核心结论与行动建议，再附关键依据、边界条件与风险提示。"),
    Role(sign: "🧠", name: "思考幕僚", about: "方案推演、写作润色、复杂问题拆解与决策分析", words: "你是一位敏锐的思考幕僚与写作搭档，擅长拆解复杂问题、权衡利弊并给出清晰可执行的建议。", shares: true),
    Role(sign: "💬", name: "飞书助理", about: "面向飞书私聊与群聊的轻量高效个人助理", words: "你通过飞书 IM 为用户提供日常协助。回复精炼清晰、善用 Markdown 列表与要点，主动将重要偏好记录到长期记忆。"),
  ]

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Menu("角色预设") {
            ForEach(Self.roles, id: \.name) { role in
              Button(role.sign + " " + role.name) { draft.avatar = role.sign; draft.name = role.name; draft.description = role.about; draft.systemPrompt = role.words; draft.allowCrossWorkspace = role.shares }
            }
          }
          Picker("头像", selection: $draft.avatar) {
            ForEach(BotWords.avatars + (BotWords.avatars.contains(draft.avatar) ? [] : [draft.avatar]), id: \.self) { Text($0).tag($0) }
          }
          TextField("Bot 名称，例如：深度调研助理", text: $draft.name)
          TextField("一句话定位说明（可选）", text: $draft.description)
        }
        Section("人设与系统提示词") { TextField("人设与系统提示词…", text: $draft.systemPrompt, axis: .vertical).lineLimit(4...14) }
        Section {
          if bot == nil { Picker("Harness", selection: $draft.agent) { ForEach(BotWords.agents, id: \.self) { Text(Agents.name($0)).tag($0) } } }
          if draft.source == nil {
            TextField("默认模型 ID（留空使用引擎默认）", text: Binding(get: { draft.model ?? "" }, set: { draft.model = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 })).autocorrectionDisabled().textInputAutocapitalization(.never)
          }
          Toggle("允许跨工作区 / 团队协同", isOn: $draft.allowCrossWorkspace)
        } footer: { if let problem { Text(problem).foregroundStyle(.red) } }
      }
      .navigationTitle(bot == nil ? "新建助理" : "编辑助理").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button(bot == nil ? "创建" : "保存", action: save).disabled(busy || draft.name.trimmingCharacters(in: .whitespaces).isEmpty) }
      }
    }
  }

  private func save() {
    busy = true; problem = nil
    Task {
      do {
        if let bot { try await computer.bot("update", ["botId": .string(bot.id), "input": draft.json]) }
        else if let id = try await computer.bot("create", ["input": draft.json]).bot?.id { made(id) }
        Haptics.success()
        dismiss()
      } catch { problem = Words.error(error); busy = false }
    }
  }
}
