import ProsperoKit
import SwiftUI

/// Everything that can be changed about a Bot, saved together.
struct BotSettings: View {
  @Bindable var room: BotRoom
  let bot: Bot
  let model: WindowModel
  let controller: WindowController?
  @State private var probe: BotResult.Probe?
  @State private var guide = false

  private var draft: BotDraft { room.draft ?? BotDraft(bot) }
  private func edit<Value>(_ path: WritableKeyPath<BotDraft, Value>) -> Binding<Value> {
    Binding { draft[keyPath: path] } set: { value in
      var next = draft
      next[keyPath: path] = value
      if room.draft == nil { room.base = BotDraft(bot) }
      room.draft = next
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Section(L("Who it is", "身份")) {
        SettingRow(title: L("Name", "名称")) {
          HStack(spacing: 8) { SignField(app: room.app, sign: edit(\.avatar)); Field(name: L("Bot name", "Bot 名称"), text: edit(\.name), invalid: draft.name.trimmingCharacters(in: .whitespaces).isEmpty, limit: 80).frame(width: 240) }
        }
        SettingRow(title: L("Description", "简介")) { Field(name: L("Description", "简介"), text: edit(\.description), limit: 300).frame(width: 380) }
        Row {
          VStack(alignment: .leading, spacing: 8) {
            Text(L("Instructions", "角色设定")).font(.ui(size: 13))
            LongField(name: L("Instructions", "角色设定"), text: edit(\.systemPrompt), height: 130)
          }.padding(.vertical, 4)
        }
      }
      Section(L("What it runs on", "运行方式")) {
        SettingRow(title: Session.agentNames[bot.agent] ?? bot.agent, about: running) { Button(L("Change…", "更换…")) { controller?.showSheet { BotModelForm(room: room, bot: bot, close: $0) } }.buttonStyle(PillStyle(small: true)) }
      }
      Section(L("What it may do", "能力")) {
        toggle(L("Remember by itself", "自动记忆"), L("It keeps what matters from your conversations.", "自动记住对话中的重要信息。"), \.autoMemory)
        toggle(L("Speak up by itself", "主动提醒"), L("It tells you when a task has something new.", "定时任务有新结果时主动通知你。"), \.proactiveNotifications)
        toggle(L("Work with other Bots and projects", "跨项目与 Bot 协作"), L("It may use other project folders and hand work to other Bots.", "可以使用其他项目文件夹，并把任务交给其他 Bot。"), \.allowCrossWorkspace)
      }
      feishu
      if draft.feishu { BotAccess(bot: bot, policy: edit(\.accessPolicy), admins: edit(\.admins)) }
      if !bot.isMaster {
        Section {
          SettingRow(title: L("Delete this Bot", "删除这个 Bot"), about: L("Its conversations, tasks and memory are lost.", "它的对话、任务和记忆都会丢失。")) {
            Button(L("Delete…", "删除…")) {
              room.app.confirm(L("Delete \(bot.name)?", "删除 \(bot.name)？"), L("Its conversations, tasks and memory are lost.", "它的对话、任务和记忆都会丢失。"), L("Delete", "删除"), in: controller?.window) { room.act("delete", "delete") }
            }.buttonStyle(PillStyle(small: true)).disabled(room.busy != nil)
          }
        }
      }
    }
    .task { if room.app.providers.accounts == nil { await room.app.providers.readAccounts() }; if room.app.providers.sources == nil { await room.app.providers.readSources() } }
  }
  private var running: String {
    let providers = room.app.providers
    if let binding = bot.sourceBinding {
      let source = providers.sources?.first { $0.id == binding.sourceId }
      return [source?.name ?? L("Model source", "模型源"), source?.routes.first { $0.id == binding.routeId }?.name ?? bot.model, bot.effort].compactMap { $0 }.joined(separator: " · ")
    }
    let account = bot.accountId.flatMap { id in providers.accounts?.first { $0.id == id } }
    return [account.map { $0.isNative ? L("This Mac’s sign-in", "本机登录") : $0.name } ?? L("Default account", "默认账号"), bot.model ?? L("Default model", "默认模型"), bot.effort].compactMap { $0 }.joined(separator: " · ")
  }
  private func toggle(_ title: String, _ about: String, _ path: WritableKeyPath<BotDraft, Bool>) -> some View {
    SettingRow(title: title, about: about) { Toggle(title, isOn: edit(path)).toggleStyle(Switch(name: title)) }
  }

  @ViewBuilder private var feishu: some View {
    Section(title: L("Feishu", "飞书"), about: "") {
      toggle(L("Answer in Feishu", "接入飞书"), bot.feishu.enabled ? [BotWords.feishu(bot.feishuStatus.state), bot.feishuStatus.botName, bot.feishuStatus.state == "error" || bot.feishuStatus.state == "reconnecting" ? bot.feishuStatus.lastError : nil].compactMap { $0 }.joined(separator: " · ") : L("People can talk to this Bot in Feishu or Lark.", "可以在飞书或 Lark 里与这个 Bot 对话。"), \.feishu)
      if draft.feishu {
        SettingRow(title: L("Service", "服务")) { Segments(value: edit(\.domain), options: [("feishu", "飞书"), ("lark", "Lark")]).frame(width: 160) }
        SettingRow(title: "App ID") { Field(name: "App ID", text: edit(\.appId), prompt: "cli_…", mono: true, limit: 120).frame(width: 280) }
        SettingRow(title: "App Secret") { Field(name: "App Secret", text: edit(\.secret), prompt: bot.feishu.hasAppSecret ? L("Saved; leave empty to keep it", "已保存，留空则不变") : "", secret: true, limit: 200).frame(width: 280) }
        SettingRow(title: L("In groups", "群聊中")) { Choice(value: edit(\.groupTrigger), options: [("mention", L("Answer when mentioned", "被 @ 时回复")), ("all", L("Answer every message", "回复所有消息"))], width: 200, name: L("In groups", "群聊中")) }
        toggle(L("Show answers as they are written", "实时显示回答"), "", \.streamingCard)
        Row {
          VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
              Button { test() } label: { IconLabel(L("Test Connection", "测试连接"), "plug") }.disabled(draft.appId.trimmingCharacters(in: .whitespaces).isEmpty)
              if bot.feishu.enabled { Button(L("Reconnect", "重新连接")) { room.act("feishu", "feishu.reconnect") } }
              Spacer()
              Button(guide ? L("Hide Guide", "收起指南") : L("How to Set Up", "如何配置")) { guide.toggle() }
            }.buttonStyle(PillStyle(small: true)).disabled(room.busy != nil)
            if let probe { Notice(kind: probe.ok ? .done : .error, text: probe.message) { self.probe = nil } }
            if guide {
              ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in Text("\(index + 1). \(step)").font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
          }
        }
      }
    } actions: {}
  }
  private static var steps: [String] { [
    L("In the Feishu developer console, create a custom app, add the Bot capability and copy its App ID and App Secret.", "在飞书开放平台创建企业自建应用，启用「机器人」能力，复制 App ID 与 App Secret。"),
    L("Grant im:message, im:message.p2p_msg:readonly, im:message.group_at_msg:readonly and im:chat:readonly; contact:user.base:readonly also shows names.", "在「权限管理」开通 im:message、im:message.p2p_msg:readonly、im:message.group_at_msg:readonly、im:chat:readonly；开通 contact:user.base:readonly 可显示成员姓名。"),
    L("Under Events & Callbacks choose the long connection, add im.message.receive_v1 and publish a version.", "在「事件与回调」选择「使用长连接接收事件」，添加 im.message.receive_v1 并发布版本。"),
  ] }
  private func test() {
    let secret = draft.secret.trimmingCharacters(in: .whitespaces), draft = draft
    probe = nil
    room.run("feishu") { [room, bot] in
      probe = try await room.app.bots.act("feishu.test", bot.id, ["domain": .string(draft.domain), "appId": .string(draft.appId.trimmingCharacters(in: .whitespaces)), "appSecret": secret.isEmpty ? nil : .string(secret)]).probe
    }
  }
}

/// A sign for the Bot.
private struct SignField: View {
  let app: AppModel
  @Binding var sign: String
  static let signs = ["⚡", "🤖", "🔍", "🛠️", "📊", "💬", "🧠", "🚀"]
  var body: some View {
    Menu {
      ForEach(Self.signs, id: \.self) { item in Button(item) { sign = item } }
      Divider()
      Button(L("Other…", "其他…")) { app.ask(L("An emoji or up to eight letters", "输入一个表情或最多 8 个字符"), value: sign, limit: 8, in: NSApp.keyWindow) { sign = $0 } }
    } label: { Image(nsImage: Icon.sign(sign, 18)).frame(width: 32, height: 32).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(Theme.secondary))).contentShape(Rectangle()) }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("Sign", "头像"))
  }
}

/// Stays in view while something is not saved.
struct SaveBar: View {
  let room: BotRoom
  let bot: Bot
  let draft: BotDraft
  var body: some View {
    let ready = !draft.name.trimmingCharacters(in: .whitespaces).isEmpty
    VStack(spacing: 0) {
      Rectangle().fill(Color(Theme.hairline)).frame(height: 1)
      HStack(spacing: 8) {
        Text(ready ? L("Not saved yet", "有未保存的修改") : L("The Bot needs a name.", "请填写名称。")).font(.ui(size: 13)).foregroundStyle(Color(ready ? Theme.muted : Theme.red))
        Spacer()
        Button(L("Discard", "放弃")) { room.draft = nil; room.base = nil }.buttonStyle(PillStyle())
        Button(L("Save", "保存")) { room.save(draft) }.keyboardShortcut("s").buttonStyle(PillStyle(prominent: true)).disabled(!ready)
      }.disabled(room.busy != nil).padding(.horizontal, 16).frame(height: 52)
    }.background(Color(Theme.raised))
  }
}
extension BotRoom {
  /// Only what was changed here; the rest may have changed elsewhere since.
  func save(_ draft: BotDraft, _ done: @escaping @MainActor () -> Void = {}) {
    guard let base else { return }
    run("save") { [self] in
      let live = BotDraft(try await app.bots.fresh(id))
      try await app.bots.act("update", id, ["input": draft.rebased(from: base, on: live).json])
      say(L("Saved.", "已保存。"))
      if self.draft == draft { self.draft = nil; self.base = nil }
      done()
    }
  }
}

private struct BotAccess: View {
  let bot: Bot
  @Binding var policy: String
  @Binding var admins: [BotAdmin]
  @State private var id = ""
  @State private var name = ""
  @State private var problem: String?

  var body: some View {
    let policies = [("admins_only", L("Admins only", "仅管理员")), ("admins_dm_all_groups", L("Admins directly, all in groups", "私聊仅管理员，群聊全员")), ("everyone", L("Everyone", "所有人"))]
    Section(title: L("Who may use it in Feishu", "谁可以在飞书里使用"), about: L("Commands, group rules and shared memory are always for admins only. An Open ID is what the Bot answers to /whoami.", "管理指令、群规和共享记忆始终只对管理员开放。在飞书中向 Bot 发送 /whoami 可以查看 Open ID。")) {
      SettingRow(title: L("Allowed", "允许使用"), about: admins.isEmpty && policy != "everyone" ? L("Nobody can use it until there is an admin.", "还没有管理员，目前没有人可以使用。") : "") { Choice(value: $policy, options: policies, width: 250, name: L("Allowed", "允许使用")) }
      ForEach(admins) { admin in
        SettingRow(title: admin.name ?? L("Admin", "管理员"), about: admin.openId) { Button(L("Remove", "移除")) { admins.removeAll { $0.id == admin.id } }.buttonStyle(PillStyle(small: true)).accessibilityLabel(L("Remove ", "移除 ") + (admin.name ?? admin.openId)) }
      }
      Row {
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) {
            Field(name: L("Admin’s Open ID", "管理员 Open ID"), text: $id, prompt: "ou_…", mono: true, limit: 120)
            Field(name: L("Admin’s name", "管理员姓名"), text: $name, prompt: L("Name", "姓名"), limit: 80).frame(width: 140)
            Button(L("Add", "添加")) { add(id, name) }.buttonStyle(PillStyle())
          }
          FormError(text: problem)
        }
      }
      ForEach(bot.feishuStatus.recentSenders.filter { sender in !admins.contains { $0.openId == sender.openId } }.prefix(10)) { sender in
        SettingRow(title: sender.name ?? BotText.short(sender.openId), about: [sender.denied ? L("Was turned away", "已被拦截") : L("Wrote", "来访"), BotWords.ago(sender.lastSeenAt), sender.lastChatName].compactMap { $0 }.joined(separator: " · ")) {
          Button(L("Make Admin", "设为管理员")) { add(sender.openId, sender.name ?? "") }.buttonStyle(PillStyle(small: true))
        }
      }
    } actions: {}
  }
  private func add(_ raw: String, _ called: String) {
    let raw = raw.trimmingCharacters(in: .whitespaces), called = called.trimmingCharacters(in: .whitespaces)
    guard !raw.isEmpty, raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { problem = L("An Open ID has only letters, digits, _ and -.", "Open ID 只能包含字母、数字、_ 和 -。"); return }
    let admin = BotAdmin(openId: raw, name: called.isEmpty ? nil : called)
    if let place = admins.firstIndex(where: { $0.openId == raw }) { if !called.isEmpty { admins[place] = admin } }
    else if admins.count >= 50 { problem = L("There can be 50 admins at most.", "最多 50 位管理员。"); return }
    else { admins.append(admin) }
    id = ""; name = ""; problem = nil
  }
}

// MARK: Sheets

@MainActor
enum BotForms {
  static func create(_ controller: WindowController) { controller.showSheet { NewBotForm(app: controller.model.app, model: controller.model, close: $0) } }

  /// Puts what was chosen into a Bot; a model source is bound first.
  static func apply(_ runtime: RuntimeChoice, custom: String, to draft: inout BotDraft) async throws {
    guard let client = runtime.app.store.client else { throw URLError(.cannotConnectToHost) }
    draft.agent = runtime.agent
    draft.effort = runtime.effort.isEmpty ? nil : runtime.effort
    if runtime.usesAPI, let chosen = runtime.chosen, let choice = runtime.choice {
      guard let account = try await runtime.app.providers.change(client, .bind(chosen.source, route: choice.routeId, key: choice.credentialId, agent: runtime.agent)).accountId else { throw FeatureError(code: "", message: L("The model source could not be used.", "无法使用这个模型源。")) }
      draft.accountId = account
      draft.model = chosen.route.model
      draft.effort = draft.effort ?? chosen.route.defaultEffort
      draft.source = BotSource(sourceId: choice.sourceId, routeId: choice.routeId, boundAccountId: account)
    } else {
      let typed = custom.trimmingCharacters(in: .whitespaces)
      draft.accountId = runtime.account.isEmpty ? nil : runtime.account
      draft.model = !typed.isEmpty ? typed : runtime.model.isEmpty ? nil : runtime.model
      draft.source = nil
    }
  }
}

private struct BotRuntimeFields: View {
  @Bindable var runtime: RuntimeChoice
  @Binding var custom: String
  var body: some View {
    FormField("Agent") { Choice(value: $runtime.agent, options: RuntimeChoice.converse.map { ($0, Session.agentNames[$0] ?? $0) }, name: "Agent") }
    RuntimeFields(runtime: runtime).onAppear { runtime.offersTyping = false }
    if !runtime.usesAPI { OtherModelField(id: $custom) }
  }
}

private struct BotModelForm: View {
  let room: BotRoom
  let bot: Bot
  let close: () -> Void
  @State private var runtime: RuntimeChoice
  @State private var custom = ""
  @State private var busy = false
  @State private var error: String?
  init(room: BotRoom, bot: Bot, close: @escaping () -> Void) {
    self.room = room; self.bot = bot; self.close = close
    let runtime = RuntimeChoice(room.app)
    runtime.agent = bot.agent
    if let source = bot.sourceBinding { runtime.usesAPI = true; runtime.wanted = SourceChoice(sourceId: source.sourceId, routeId: source.routeId) }
    else { runtime.account = bot.accountId ?? ""; runtime.prefersSubscription = true; runtime.first = (bot.model ?? "", bot.effort ?? "") }
    _runtime = State(initialValue: runtime)
  }
  var body: some View {
    FormSheet(title: L("What \(bot.name) Runs On", "\(bot.name) 的运行方式"), action: L("Change", "更换"), icon: "check", busy: busy, ready: runtime.isComplete, cancel: close, go: go) {
      BotRuntimeFields(runtime: runtime, custom: $custom)
      Notice(kind: .info, text: L("New conversations use it. Those that there are keep what they run on.", "新对话会使用新的设置，已有的对话保持不变。"))
      FormError(text: error)
    } extra: {}
    .onChange(of: runtime.unlisted) { if let model = runtime.unlisted, custom.isEmpty { custom = model } }
  }
  private func go() {
    busy = true; error = nil
    Task {
      do {
        var next = BotDraft(try await room.app.bots.fresh(bot.id))
        try await BotForms.apply(runtime, custom: custom, to: &next)
        try await room.app.bots.act("update", bot.id, ["input": next.json])
        // Other changes that are not saved yet stay as they are.
        if var draft = room.draft, var base = room.base { for path in BotDraft.runtime { path.copy(next, &draft); path.copy(next, &base) }; room.draft = draft; room.base = base }
        await room.app.providers.readAccounts()
        close()
      } catch { self.error = describe(error); busy = false }
    }
  }
}

private struct NewBotForm: View {
  let app: AppModel
  let model: WindowModel
  let close: () -> Void
  @State private var draft = BotDraft()
  @State private var runtime: RuntimeChoice
  @State private var custom = ""
  @State private var busy = false
  @State private var error: String?
  init(app: AppModel, model: WindowModel, close: @escaping () -> Void) { self.app = app; self.model = model; self.close = close; _runtime = State(initialValue: RuntimeChoice(app)) }

  private struct Template { var sign, name, about, words: String; var shares = false }
  private static var templates: [Template] { [
    .init(sign: "🔍", name: L("Researcher", "深度调研"), about: L("Research, comparisons and short reports", "信息搜集、技术对比与结构化简报"), words: L("You are a careful research assistant. Give the conclusion and what to do first, then the evidence, limits and risks.", "你是一位严谨的研究分析助理。回答先给核心结论与行动建议，再附关键依据、边界条件与风险提示。")),
    .init(sign: "🧠", name: L("Advisor", "思考幕僚"), about: L("Plans, decisions and better writing", "方案推演、写作润色与决策分析"), words: L("You are a sharp advisor and writing partner. Take hard questions apart, weigh the options and give clear advice that can be followed.", "你是一位敏锐的思考幕僚与写作搭档，擅长拆解复杂问题、权衡利弊并给出清晰可执行的建议。"), shares: true),
    .init(sign: "💬", name: L("Feishu Assistant", "飞书助理"), about: L("Short, helpful answers in Feishu", "面向飞书私聊与群聊的高效助理"), words: L("You help people in Feishu every day. Answer briefly and clearly, use Markdown lists, and remember what matters to them.", "你通过飞书 IM 为用户提供日常协助。回复精炼清晰、善用 Markdown 列表与要点，主动将重要偏好记录到长期记忆。")),
  ] }
  var body: some View {
    FormSheet(title: L("New Bot", "新建 Bot"), action: L("Create", "创建"), busy: busy, ready: !draft.name.trimmingCharacters(in: .whitespaces).isEmpty && runtime.isComplete, cancel: close, go: go) {
      HStack(spacing: 8) {
        ForEach(Array(Self.templates.enumerated()), id: \.offset) { _, item in
          Button("\(item.sign) \(item.name)") { draft.avatar = item.sign; draft.name = item.name; draft.description = item.about; draft.systemPrompt = item.words; draft.allowCrossWorkspace = item.shares }.buttonStyle(PillStyle())
        }
      }
      FormField(L("Name", "名称")) { HStack(spacing: 8) { SignField(app: app, sign: $draft.avatar); Field(name: L("Bot name", "Bot 名称"), text: $draft.name, limit: 80) } }
      FormField(L("Instructions", "角色设定")) { LongField(name: L("Instructions", "角色设定"), text: $draft.systemPrompt, height: 80) }
      BotRuntimeFields(runtime: runtime, custom: $custom)
      FormError(text: error)
    } extra: {}
    .onAppear { let agent = app.preferences.values.newSessionAgent; runtime.agent = RuntimeChoice.converse.contains(agent) ? agent : "claude" }
  }
  private func go() {
    busy = true; error = nil
    Task {
      do {
        var next = draft
        try await BotForms.apply(runtime, custom: custom, to: &next)
        let made = try await app.bots.act("create", nil, ["input": next.json])
        if let id = made.bot?.id { model.show(bot: id) }
        close()
      } catch { self.error = describe(error); busy = false }
    }
  }
}
