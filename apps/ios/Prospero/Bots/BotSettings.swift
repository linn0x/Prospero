import ProsperoKit
import SwiftUI

/// What the assistant's bottom sheet shows. One sheet walks between these, as the old app's did.
enum BotSheetRoute: Hashable, Identifiable {
  case menu, threads, bots, capabilities, harness, models
  /// A new assistant for nil.
  case editor(String?)
  var id: String { switch self { case .editor(let id): "editor:" + (id ?? ""); default: String(describing: self) } }
}

/// The assistant's sheet: its menu, conversations, the other assistants, what it may do, who it is, and what it runs on.
struct BotSheet: View {
  var desk: BotDesk
  var thread: BotThread?
  @Binding var modelId: String?
  /// Shows a thread, or the main one for nil.
  var selectThread: (String?) -> Void
  /// What it runs on changed and a new main conversation was made: the page that is shown stays.
  var resetThread: () -> Void
  var selectBot: (String) -> Void
  @State private var route: BotSheetRoute
  @State private var busy = false
  @State private var ask: Ask?
  @State private var creating = false
  @State private var models: [AgentModel]?
  @State private var effort: String?
  @State private var sources: [ModelSource]?
  @State private var sourcesProblem: String?
  @Environment(\.dismiss) private var dismiss

  struct Ask: Identifiable { var id = UUID(); var title, message: String; var run: () -> Void }
  struct Option: Identifiable {
    var source: ModelSource
    var route: ModelSource.Route
    var agent: String
    var current: Bool
    var id: String { source.id + "/" + (route.id ?? "") }
  }

  init(desk: BotDesk, route: BotSheetRoute, thread: BotThread?, modelId: Binding<String?> = .constant(nil), resetThread: @escaping () -> Void = {}, selectThread: @escaping (String?) -> Void, selectBot: @escaping (String) -> Void) {
    self.desk = desk; self.thread = thread; _modelId = modelId; self.resetThread = resetThread; self.selectThread = selectThread; self.selectBot = selectBot
    _route = State(initialValue: route)
  }

  private var bots: [Bot] { desk.computer.bots ?? [] }
  private var title: String {
    switch route {
    case .menu: desk.bot.map { $0.avatar + " " + $0.name } ?? "个人 Bot 菜单"
    case .threads: "历史对话"
    case .bots: "切换或新建助理"
    case .capabilities: "能力与人设"
    case .editor(let id): id == nil ? "新建助理" : "编辑助理"
    case .harness: "切换 Harness"
    case .models: "切换对话模型"
    }
  }

  var body: some View {
    SheetScaffold(title: title) {
      switch route {
      case .bots: botList
      case .editor(let id): BotEditorForm(desk: desk, editing: id.flatMap { id in bots.first { $0.id == id } }, back: { route = id == nil ? .bots : .capabilities }) { made in dismiss(); selectBot(made) }.id(id)
      default:
        if let bot = desk.bot {
          switch route {
          case .menu: menu(bot)
          case .threads: threads(bot)
          case .capabilities: capabilities(bot)
          case .harness: harness(bot)
          default: modelList(bot)
          }
        }
      }
    }
    .alert(ask?.title ?? "", isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } }), presenting: ask) { ask in
      Button("取消", role: .cancel) {}
      Button("删除", role: .destructive, action: ask.run)
    } message: { Text($0.message) }
    .task(id: route) {
      if route == .harness { await loadSources() }
      if route == .models { await loadModels() }
    }
  }

  private func work(_ job: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    Task { do { try await job() } catch { desk.model.say(Words.error(error)) }; busy = false }
  }

  // MARK: Menu

  @ViewBuilder private func menu(_ bot: Bot) -> some View {
    BotAction(label: "切换或新建助理", detail: "\(bot.avatar) \(bot.name) · 共 \(bots.count) 个", symbol: "square.stack.3d.up") { route = .bots }
    BotAction(label: "历史对话", detail: thread?.isPrimary != false ? "当前：主对话 · 共 \(bot.threads.count) 个话题" : "当前：" + (thread.map(BotWords.title) ?? "话题"), symbol: "arrow.triangle.branch") { route = .threads }
    BotAction(label: "Harness 与模型源", detail: BotWords.harness(bot), symbol: "arrow.up.arrow.down") { route = .harness }
    BotAction(label: "切换对话模型", detail: modelId ?? bot.model ?? bot.agent, symbol: "command") {
      if thread == nil { desk.model.say("请先建立对话后再切换模型") } else { route = .models }
    }
    BotAction(label: "能力与人设", detail: "自动记忆\(bot.autoMemory ? "已开" : "已关") · 飞书\(bot.feishu.enabled ? "已开启" : "未开启")", symbol: "gearshape.fill") { route = .capabilities }
  }

  // MARK: Conversations

  @ViewBuilder private func threads(_ bot: Bot) -> some View {
    BotAction(label: creating ? "正在创建对话…" : "新建对话", symbol: "plus") {
      guard !creating else { return }
      creating = true
      Task {
        do {
          let made = try await desk.send("thread.create")
          let id = made.thread?.id ?? desk.bot?.threads.first { $0.sessionId == made.sessionId }?.id
          dismiss()
          if let id { selectThread(id) }
        } catch { desk.model.say(Words.error(error)) }
        creating = false
      }
    }
    ForEach(bot.conversations) { item in
      let on = item.id == thread?.id, name = item.isPrimary ? "主对话" : item.chatName ?? item.title
      HStack(spacing: 6) {
        VStack(alignment: .leading, spacing: 2) {
          BotAction(label: (on ? "✓ " : "") + name, detail: BotWords.preview(item).replacingOccurrences(of: "\n", with: " "), symbol: item.isPrimary ? "pin.fill" : "bubble.left.and.text.bubble.right") {
            dismiss(); selectThread(item.isPrimary ? nil : item.id)
          }
          HStack(spacing: 6) {
            Text(BotWords.channel(item)).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textDim)
              .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
              .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
            if item.unreadCount > 0 {
              Text("\(item.unreadCount) 未读").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 1).background(Theme.danger, in: Capsule())
            }
          }.padding(.horizontal, 14)
        }.frame(maxWidth: .infinity, alignment: .leading)
        if !item.isPrimary {
          Button {
            ask = Ask(title: "删除对话", message: "确定删除「\(name)」吗？") {
              work {
                try await desk.send("thread.archive", ["threadId": .string(item.id)])
                if on { selectThread(nil) }
                desk.model.say("已删除对话")
              }
            }
          } label: { Image(systemName: "trash").font(.system(size: 16.5)).foregroundStyle(Theme.danger).padding(10).contentShape(Rectangle()) }
            .buttonStyle(PressFade(to: 0.72)).disabled(busy).accessibilityLabel("删除对话 \(item.title)")
        }
      }
    }
  }

  // MARK: The other assistants

  @ViewBuilder private var botList: some View {
    BotAction(label: "新建专职子 Bot", detail: "设定角色人设与专属引擎", symbol: "plus") { route = .editor(nil) }
    ForEach(bots) { bot in
      BotAction(label: (bot.id == desk.id ? "✓ " : "") + bot.avatar + " " + bot.name,
                detail: (bot.isMaster ? "主控" : "子 Bot") + " · " + bot.agent + (bot.unreadProactiveCount > 0 ? " · \(bot.unreadProactiveCount) 条提醒" : ""),
                symbol: "bubble.left.and.text.bubble.right") { dismiss(); selectBot(bot.id) }
    }
  }

  // MARK: What it may do

  private func capabilities(_ bot: Bot) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      BotBack(title: "返回菜单") { route = .menu }
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Text(bot.avatar).font(.system(size: 28))
          VStack(alignment: .leading, spacing: 0) {
            Text(bot.name).font(.system(size: 15.5, weight: .bold)).foregroundStyle(Theme.text)
            Text(bot.agent + (bot.model.map { " · " + $0 } ?? "")).botMeta()
          }.frame(maxWidth: .infinity, alignment: .leading)
          Button { route = .editor(bot.id) } label: { Text("编辑").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(BotTheme.accent).padding(.vertical, 4).padding(.horizontal, 6) }.buttonStyle(PressFade(to: 0.72))
        }
        if !bot.description.isEmpty { Text(bot.description).font(.system(size: 14.5)).lineSpacing(3.5).padding(.vertical, 1.75).foregroundStyle(Theme.text) }
      }.botCard()

      VStack(spacing: 6) {
        toggle(bot, "主动长期记忆", "对话自动带入长期记忆卡片", \.autoMemory, line: false)
        toggle(bot, "后台主动提醒", "定时任务完成时标红提醒", \.proactiveNotifications)
        toggle(bot, "多 Bot 协同", "允许派发任务给专职子 Bot", \.allowCrossWorkspace)
      }.botCard()

      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Text("飞书外挂").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
          Text(bot.feishu.enabled ? "已开启" : "未开启").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(BotTheme.accent)
        }
        if bot.feishu.enabled {
          Button { desk.act("feishu.reconnect") { _ in desk.model.say("已触发飞书重连") } } label: {
            Text("重连飞书长连接").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(BotTheme.accent).padding(.vertical, 4).padding(.horizontal, 6)
          }.buttonStyle(PressFade(to: 0.72))
        } else { Text("仅作为可选外挂渠道，可在桌面端配置密钥。").botMeta() }
      }.botCard()

      if !bot.isMaster {
        Button {
          ask = Ask(title: "删除子 Bot", message: "确定要删除「\(bot.name)」吗？相关对话与记忆将被清理。") {
            work {
              try await desk.computer.bot("delete", ["botId": .string(bot.id)])
              dismiss(); selectBot("master")
              desk.model.say("已删除「\(bot.name)」")
            }
          }
        } label: {
          Text("删除子 Bot").font(.system(size: 14.5, weight: .bold)).foregroundStyle(Theme.danger).frame(maxWidth: .infinity).padding(.vertical, 11)
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.danger, lineWidth: Theme.hairline) }
            .contentShape(Rectangle())
        }.buttonStyle(PressFade(to: 0.72)).disabled(busy)
      }
    }.padding(.bottom, 14)
  }

  private func toggle(_ bot: Bot, _ title: String, _ about: String, _ path: WritableKeyPath<BotDraft, Bool>, line: Bool = true) -> some View {
    BotSwitchRow(title: title, detail: about, line: line, isOn: Binding(get: { BotDraft(bot)[keyPath: path] }, set: { value in
      var draft = BotDraft(bot)
      draft[keyPath: path] = value
      work { try await desk.send("update", ["input": draft.json]) }
    })).disabled(busy)
  }

  // MARK: What it runs on

  private func options(_ bot: Bot) -> [Option] {
    (sources ?? []).flatMap { source in
      source.routes.compactMap { route in
        let agents = route.protocol.agents("structured")
        guard source.enabled, route.works, let id = route.id, let first = agents.first else { return nil }
        return Option(source: source, route: route, agent: agents.contains(bot.agent) ? bot.agent : first, current: bot.sourceBinding?.sourceId == source.id && bot.sourceBinding?.routeId == id)
      }
    }
  }
  private func loadSources() async {
    guard sources == nil else { return }
    do { sources = try await desk.computer.sources(.list).sources ?? []; sourcesProblem = nil } catch { sourcesProblem = "模型源读取失败：" + Words.error(error) }
  }
  private func label(_ text: String) -> some View {
    Text(text).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.textFaint).padding(.horizontal, 4).padding(.top, 14).padding(.bottom, 4)
  }
  private func hint(_ text: String) -> some View {
    Text(text).font(.system(size: 14.5)).lineSpacing(2).foregroundStyle(Theme.textFaint).padding(.horizontal, 4).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
  }
  /// The model, effort and source of before belong to what it ran on, and go with it.
  private func change(_ bot: Bot, said: String, _ edit: @escaping @MainActor (inout BotDraft) async throws -> Void) {
    work {
      var draft = BotDraft(bot)
      try await edit(&draft)
      try await desk.send("update", ["input": draft.json])
      resetThread()
      desk.model.say(said)
      dismiss()
    }
  }

  @ViewBuilder private func harness(_ bot: Bot) -> some View {
    let onSource = bot.sourceBinding != nil, options = options(bot)
    BotBack(title: "返回菜单") { route = .menu }
    label("Harness（订阅账号）")
    ForEach(BotWords.agents, id: \.self) { agent in
      let current = agent == bot.agent && !onSource
      BotAction(label: (current ? "✓ " : "") + BotWords.agent(agent), detail: current ? "当前使用" : "用这个 Harness 的订阅账号和默认模型", symbol: "command", disabled: busy) {
        if current { return dismiss() }
        change(bot, said: "已切换到 " + BotWords.agent(agent)) { draft in draft.agent = agent; draft.accountId = nil; draft.model = nil; draft.effort = nil; draft.source = nil }
      }
    }
    label("API 模型源")
    if let sourcesProblem { hint(sourcesProblem) }
    else if sources == nil { ProgressView().tint(BotTheme.accent).frame(maxWidth: .infinity).padding(.vertical, 14) }
    else if options.isEmpty { hint("电脑上还没有可用的模型源。在电脑端「账号与模型源」里添加并启用模型后，这里就能选。") }
    else {
      ForEach(options) { option in
        let runner = BotWords.agent(option.agent)
        BotAction(label: (option.current ? "✓ " : "") + option.source.name + " · " + option.route.name,
                  detail: option.current ? "当前使用 · 由 \(runner) 运行" : "\(option.route.model) · 由 \(runner) 运行", symbol: "point.3.connected.trianglepath.dotted", disabled: busy) {
          if option.current { return dismiss() }
          change(bot, said: "已切换到 \(option.source.name) · \(option.route.name)") { draft in
            guard let id = option.route.id, let account = try await desk.computer.sources(.bind(option.source, route: id, key: nil, agent: option.agent)).accountId else { throw FeatureError(code: "", message: "电脑未返回绑定的账号，请刷新后重试。") }
            draft.agent = option.agent; draft.accountId = account; draft.model = option.route.model
            draft.effort = option.route.protocol == .chat ? nil : option.route.defaultEffort
            draft.source = BotSource(sourceId: option.source.id, routeId: id, boundAccountId: account)
          }
        }
      }
    }
    hint("切换后会开一条新的主对话，记忆与任务保留；旧对话留在分支话题里。")
  }

  // MARK: The model of this conversation

  private func loadModels() async {
    guard let thread else { models = []; return }
    models = nil
    do {
      let found = try await desk.computer.models(thread.sessionId)
      models = found.models
      modelId = found.currentModel ?? desk.bot?.model
      effort = found.currentEffort ?? desk.bot?.effort
    } catch { models = []; desk.model.say(Words.error(error)) }
  }
  private func choose(_ model: AgentModel, _ level: String?) {
    guard let thread else { return }
    work {
      let done = try await desk.computer.setModel(thread.sessionId, model.id, effort: level ?? model.defaultEffort)
      guard done.ok else { throw FeatureError(code: "", message: done.message ?? "切换模型失败") }
      modelId = done.currentModel ?? model.id
      effort = done.currentEffort ?? level ?? model.defaultEffort
      dismiss()
      desk.model.say(done.message ?? "已切换至 \(model.label)")
    }
  }
  private func modelList(_ bot: Bot) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      BotBack(title: "返回菜单") { route = .menu }
      if let models, !busy {
        if models.isEmpty { Text("当前会话未返回可选模型列表，将沿用 Bot 默认引擎配置。").botEmptySub().botEmptyCard() }
        ForEach(models) { model in
          let on = model.id == modelId || (modelId == nil && model.isDefault == true)
          VStack(alignment: .leading, spacing: 6) {
            BotAction(label: (on ? "✓ " : "") + model.label, detail: model.description.flatMap { $0.isEmpty ? nil : $0 } ?? model.id, symbol: "command") { choose(model, model.defaultEffort) }
            if !model.supportedEfforts.isEmpty {
              BotChipRow { ForEach(model.supportedEfforts, id: \.self) { level in BotChip(level, on: on && effort == level) { choose(model, level) } } }
            }
          }.botCard()
        }
      } else { ProgressView().tint(BotTheme.accent).frame(maxWidth: .infinity).padding(.vertical, 24) }
    }.padding(.bottom, 14)
  }
}

/// A new assistant, or the name, sign and instructions of one that there is.
struct BotEditorForm: View {
  var desk: BotDesk
  var editing: Bot?
  var back: () -> Void
  var made: (String) -> Void
  @State private var name = ""
  @State private var avatar = "🤖"
  @State private var about = ""
  @State private var prompt = ""
  @State private var agent = "codex"
  @State private var model = ""
  @State private var shares = false
  @State private var saving = false

  private struct Role { var sign, name, about, words: String; var shares = false }
  private static let roles = [
    Role(sign: "🔍", name: "深度调研", about: "信息搜集、技术对比与结构化简报", words: "你是一位严谨的研究分析助理。回答先给核心结论与行动建议，再附关键依据、边界条件与风险提示。"),
    Role(sign: "🧠", name: "思考幕僚", about: "方案推演、写作润色、复杂问题拆解与决策分析", words: "你是一位敏锐的思考幕僚与写作搭档，擅长拆解复杂问题、权衡利弊并给出清晰可执行的建议。", shares: true),
    Role(sign: "💬", name: "飞书助理", about: "面向飞书私聊与群聊的轻量高效个人助理", words: "你通过飞书 IM 为用户提供日常协助。回复精炼清晰、善用 Markdown 列表与要点，主动将重要偏好记录到长期记忆。"),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      BotBack(title: "返回", action: back)
      if editing == nil {
        BotChipRow {
          ForEach(Self.roles, id: \.name) { role in
            BotPreset(title: role.sign + " " + role.name) {
              if name.trimmingCharacters(in: .whitespaces).isEmpty { name = role.name }
              avatar = role.sign; about = role.about; prompt = role.words; shares = role.shares
            }
          }
        }
      }
      BotChipRow { ForEach(BotWords.avatars, id: \.self) { sign in BotChip(on: avatar == sign) { avatar = sign } label: { Text(sign).font(.system(size: 17.5)) } } }
      BotField(hint: "Bot 名称，例如：深度调研助理", text: $name)
      BotField(hint: "一句话定位说明（可选）", text: $about)
      BotTextBox(hint: "人设与系统提示词…", text: $prompt, minHeight: 84)
      BotChipRow { ForEach(BotWords.agents, id: \.self) { id in BotChip(BotWords.agent(id), on: agent == id) { agent = id } } }
      BotField(hint: "默认模型 ID（留空使用引擎默认）", text: $model).autocorrectionDisabled().textInputAutocapitalization(.never)
      BotSwitchRow(title: "允许跨工作区 / 团队协同", isOn: $shares)
      Button(action: save) { BotPrimaryLabel(text: saving ? "保存中…" : editing == nil ? "创建 Bot" : "保存配置", wide: true) }.buttonStyle(PressFade(to: 0.72)).disabled(saving)
    }
    .padding(.bottom, 14)
    .onAppear {
      if let editing {
        name = editing.name; avatar = editing.avatar; about = editing.description; prompt = editing.systemPrompt
        agent = editing.agent; model = editing.model ?? ""; shares = editing.allowCrossWorkspace
      } else {
        let role = Self.roles[0]
        avatar = role.sign; about = role.about; prompt = role.words; shares = role.shares
      }
    }
  }

  private func save() {
    guard !saving else { return }
    let title = name.trimmingCharacters(in: .whitespaces)
    guard !title.isEmpty else { return desk.model.say("请填写 Bot 名称") }
    var draft = editing.map(BotDraft.init) ?? BotDraft()
    draft.name = title; draft.avatar = avatar.trimmingCharacters(in: .whitespaces).isEmpty ? "🤖" : avatar; draft.description = about; draft.systemPrompt = prompt
    draft.agent = agent; draft.allowCrossWorkspace = shares
    draft.model = model.trimmingCharacters(in: .whitespaces).isEmpty ? nil : model.trimmingCharacters(in: .whitespaces)
    saving = true
    Task {
      do {
        if let editing {
          try await desk.computer.bot("update", ["botId": .string(editing.id), "input": draft.json])
          desk.model.say("已保存 Bot 配置")
          back()
        } else {
          let id = try await desk.computer.bot("create", ["input": draft.json]).bot?.id
          desk.model.say("已创建子 Bot「\(title)」")
          if let id { made(id) } else { back() }
        }
      } catch { desk.model.say(Words.error(error)) }
      saving = false
    }
  }
}
