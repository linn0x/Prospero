import Observation
import ProsperoKit
import SwiftUI

/// What one computer knows about sign-ins and model sources, and what the page is showing of it.
@MainActor @Observable final class AccountsStore {
  enum Page { case subscriptions, sources }
  let computer: Computer
  var accounts: [Account] = []
  var sources: [ModelSource] = []
  var usage: WireUsage?
  var loaded = false
  var problem: String?
  var notice: String?
  /// What something is being done to; nothing else can be started meanwhile.
  var busy: String?
  var page = Page.subscriptions
  /// Read once a minute with the quotas, so "3 小时后重置" counts down without redrawing every second.
  var now = Date()
  var selected: String?
  var migrations: [SourceMigration]?
  var catalog: [CatalogModel] = []
  var catalogFor: String?
  var catalogLoading = false
  init(_ computer: Computer) { self.computer = computer }

  var hasSources: Bool { computer.has("model.sources.v1") }
  var subscriptions: [Account] { accounts.subscriptions }
  var legacy: [Account] { accounts.filter { $0.apiProfile != nil && $0.modelSource == nil } }
  var active: ModelSource? { sources.first { $0.id == selected } ?? sources.first }

  func load() async {
    guard computer.has("agent.accounts.v1") else { problem = "当前电脑端还不支持账号管理，请先升级并重启 Prospero daemon。"; loaded = true; return }
    problem = nil
    async let used = try? computer.usage()
    do { accounts = try await computer.account("agent.accounts.list").accounts } catch { problem = Words.error(error) }
    if hasSources { if let found = try? await computer.sources(.list).sources { sources = found } } else { sources = [] }
    usage = await used
    now = Date()
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--sample-usage") { usage = Self.sampleUsage(accounts, now: now) }
    #endif
    loaded = true
  }
  func readUsage() async {
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--sample-usage") { return }
    #endif
    now = Date(); if let used = try? await computer.usage() { usage = used }
  }

  #if DEBUG
  /// A "usage.result" as the daemon words it, read by the same decoder, for looking at quotas without any real account.
  static func sampleUsage(_ accounts: [Account], now: Date) -> WireUsage? {
    func at(_ seconds: Double) -> String { now.addingTimeInterval(seconds).formatted(.iso8601) }
    let windows = [
      #"[{"label":"5 小时","utilization":22.4,"resetsAt":"\#(at(3 * 3600 + 12 * 60 + 30))"},{"label":"本周","utilization":61,"resetsAt":"\#(at(4 * 86400))"}]"#,
      #"[{"label":"5 小时","utilization":70.2,"resetsAt":"\#(at(2 * 86400 + 4 * 3600 + 600))"}]"#,
      #"[{"label":"本周","utilization":91.6,"resetsAt":"\#(at(45))"},{"label":"5 小时","utilization":12,"resetsAt":null}]"#,
    ]
    let listed = accounts.subscriptions.prefix(4).enumerated().map { index, account in
      index < 3
        ? #"{"agent":"\#(account.agent.rawValue)","accountId":"\#(account.id)","accountName":"x","source":"subscription","available":true,"reason":null,"usageComplete":true,"subscription":\#(index == 0 ? "\"Max 20x\"" : "null"),"costUsd":1.25,"inputTokens":1200,"outputTokens":340,"lifetimeTokens":99000,"creditsUnlimited":false,"dailyUsage":[{"date":"2026-12-24","tokens":12}],"windows":\#(windows[index])}"#
        : #"{"agent":"\#(account.agent.rawValue)","accountId":"\#(account.id)","available":false,"reason":"暂时读不到账号额度，请确认 CLI 已登录并刷新。","windows":[]}"#
    }
    let text = #"{"type":"usage.result","sid":null,"available":true,"reason":null,"accounts":[\#(listed.joined(separator: ","))],"windows":[]}"#
    do { return try JSONDecoder().decode(WireUsage.self, from: Data(text.utf8)) } catch { print("sample usage did not decode: \(error)"); return nil }
  }
  #endif

  /// One change to an account; what went wrong is shown on the page, as the old app did.
  func mutate(_ id: String, _ kind: String, _ body: [String: JSON?], seconds: Double = 45, then: (@MainActor (AccountResult) -> Void)? = nil) {
    guard busy == nil else { return }
    busy = id; problem = nil; notice = nil
    Task {
      defer { busy = nil }
      do {
        let result = try await computer.account(kind, body, seconds: seconds)
        accounts = result.accounts
        then?(result)
      } catch {
        Haptics.warning(); problem = Words.error(error)
        // A failed check is a refusal; what it found is kept with the account.
        if kind == "agent.account.api.test", let next = try? await computer.account("agent.accounts.list").accounts { accounts = next }
      }
    }
  }
  @discardableResult func account(_ kind: String, _ body: [String: JSON?]) async throws -> AccountResult {
    let result = try await computer.account(kind, body)
    accounts = result.accounts
    return result
  }
  @discardableResult func change(_ action: SourceAction) async throws -> SourceResult {
    let result = try await computer.sources(action)
    if let next = result.sources { sources = next } else if let next = try? await computer.sources(.list).sources { sources = next }
    if result.sources == nil || result.accountId != nil, let next = try? await computer.account("agent.accounts.list").accounts { accounts = next }
    return result
  }
  /// One change to a model source, with a word when it worked.
  func source(_ key: String, _ action: SourceAction, note: String? = nil, then: (@MainActor (SourceResult) -> Void)? = nil) {
    guard busy == nil else { return }
    busy = key; problem = nil; notice = nil
    Task {
      defer { busy = nil }
      do {
        let result = try await change(action)
        if let note { notice = note }
        then?(result)
      } catch { Haptics.warning(); problem = Words.error(error) }
    }
  }
  func previewMigrations() {
    guard busy == nil else { return }
    busy = "migration-preview"; problem = nil
    Task {
      defer { busy = nil }
      do { migrations = try await computer.sources(.migrations).migrations ?? []; page = .sources } catch { problem = Words.error(error) }
    }
  }
  func readCatalog(_ source: ModelSource) {
    guard let endpoint = source.endpoints.first, let credential = source.credentials.first else { problem = "模型源缺少可用端点或凭据。"; return }
    catalogLoading = true; problem = nil
    Task {
      defer { catalogLoading = false }
      do { catalog = try await computer.sources(.models(source, endpoint.protocol, key: credential.id)).models ?? []; catalogFor = source.id } catch { problem = Words.error(error) }
    }
  }
  func select(_ id: String) { selected = id; catalog = []; catalogFor = nil }
}

struct AccountsScreen: View {
  var computer: Computer
  @State private var store: AccountsStore?
  @State private var entry: AccountEntry?
  @State private var ask: AccountAsk?

  var body: some View {
    LinkGate(computer: computer) {
      if let store { page(store) } else { ProgressView().tint(Theme.accent).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bg) }
    }
    .navigationTitle("账号与模型源").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button { if let store { store.loaded = false; Task { await store.load() } } } label: { Image(systemName: "arrow.clockwise").font(.system(size: 14.5)).foregroundStyle(Theme.accent) }
          .accessibilityLabel("刷新账号与模型源")
      }
    }
    .task {
      let store = store ?? AccountsStore(computer)
      self.store = store
      await store.load()
      // Quotas move while the page is open.
      while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)); await store.readUsage() }
    }
    .entering($entry)
    .asking($ask)
  }

  private func page(_ store: AccountsStore) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Theme.Space.md) {
        explainer(store)
        if let problem = store.problem { Text(problem).lines(13, 18).foregroundStyle(Theme.danger).padding(.horizontal, Theme.Space.xs) }
        if let notice = store.notice { Text(notice).lines(13, 18).foregroundStyle(Theme.success).padding(.horizontal, Theme.Space.xs) }
        if !store.loaded, store.accounts.isEmpty, store.sources.isEmpty { ProgressView().tint(Theme.accent).frame(maxWidth: .infinity).padding(.vertical, Theme.Space.xl) }
        if store.page == .subscriptions { SubscriptionsPane(store: store, entry: $entry, ask: $ask) } else { SourcesPane(store: store, entry: $entry, ask: $ask) }
      }
      .padding(Theme.Space.lg).padding(.bottom, 32)
      .frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
    .background(Theme.bg)
    .scrollDismissesKeyboard(.interactively)
    .refreshable { await store.load() }
  }

  private func explainer(_ store: AccountsStore) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.sm) {
      Text("官方订阅登录态与 API 模型源分开管理").font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.text)
      Text("分开维护「多份官方 CLI 订阅登录态」与「第三方 / 自建共享模型源」；新建会话时可在两者间一键切换，共享同一工作区。")
        .lines(13, 19).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 4) {
        tab(store, .subscriptions, "订阅管理 (\(store.subscriptions.count))")
        tab(store, .sources, "API 模型源 (\(store.sources.count))")
      }
      .padding(3).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).padding(.top, 4)
      .accessibilityElement(children: .contain).accessibilityLabel("管理维度")
    }
    .padding(Theme.Space.lg).frame(maxWidth: .infinity, alignment: .leading).card(Theme.Radius.lg)
  }

  private func tab(_ store: AccountsStore, _ page: AccountsStore.Page, _ title: String) -> some View {
    let on = store.page == page
    return Button { if !on { Haptics.select(); store.page = page } } label: {
      Text(title).font(.system(size: 14.5, weight: on ? .bold : .semibold)).foregroundStyle(on ? Theme.text : Theme.textDim).lineLimit(1).minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, minHeight: 38)
        .background(on ? Theme.surface : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityAddTraits(on ? [.isSelected] : [])
  }
}

// MARK: Subscriptions

struct SubscriptionsPane: View {
  var store: AccountsStore
  @Binding var entry: AccountEntry?
  @Binding var ask: AccountAsk?
  @Environment(AppModel.self) private var model
  @State private var filter: String?
  @State private var showLegacy = false

  var body: some View {
    let subs = store.subscriptions, legacy = store.legacy
    let all = showLegacy ? subs + legacy : subs
    let shown = all.filter { filter == nil || $0.runs == filter }
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        AccountPill(label: "全部订阅 (\(subs.count))", on: filter == nil) { filter = nil }
        AccountPill(label: "Codex (\(count(subs, "codex")))", on: filter == "codex") { filter = "codex" }
        AccountPill(label: "Claude (\(count(subs, "claude")))", on: filter == "claude") { filter = "claude" }
        if count(subs, "agy") > 0 { AccountPill(label: "Antigravity (\(count(subs, "agy")))", on: filter == "agy") { filter = "agy" } }
        if count(subs, "pi") > 0 { AccountPill(label: "Pi (\(count(subs, "pi")))", on: filter == "pi") { filter = "pi" } }
        if !legacy.isEmpty { AccountPill(label: "旧版独立 API (\(legacy.count))", on: showLegacy) { showLegacy.toggle() } }
      }.padding(.vertical, 2)
    }.scrollIndicators(.hidden)

    if !legacy.isEmpty, store.hasSources {
      VStack(alignment: .leading, spacing: Theme.Space.sm) {
        Text("检测到 \(legacy.count) 个旧版独立 API Profile。所有第三方 API 现已统一在「API 模型源」中管理，可一键归并。").lines(12.5, 18).foregroundStyle(Theme.warn)
        Button { store.previewMigrations() } label: {
          Text("前往 API 模型源整理").font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.text).padding(.horizontal, 12).padding(.vertical, 6).background(Theme.surface, in: Capsule())
        }.buttonStyle(PressFade(to: 0.72)).disabled(store.busy != nil)
      }
      .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading)
      .background(Theme.warnBg, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    }

    ViewThatFits(in: .horizontal) {
      HStack(spacing: Theme.Space.sm) { createTitle; Spacer(minLength: 0); createButtons }
      VStack(alignment: .leading, spacing: Theme.Space.sm) { createTitle; createButtons }
    }

    ForEach(shown) { account in AccountCard(store: store, account: account, entry: $entry, ask: $ask).padding(.top, account.id == shown.first?.id ? 0 : -4) }
    if shown.isEmpty { AccountNote(text: "当前筛选下没有订阅账号，可在上方创建隔离的官方 CLI 订阅登录态，或切换到「API 模型源」。") }

    if store.computer.has("agent.deepseek-harness.v1") {
      HStack(spacing: Theme.Space.sm) {
        AgentGlyph(agent: "deepseek", size: 20)
        Text("DeepSeek Harness").font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.text)
      }
      VStack(alignment: .leading, spacing: 5) {
        Text("本机 Harness").font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.text)
        HStack(spacing: 5) { StatusDot(color: Theme.success, size: 7); Text("已接入").font(Theme.meta).foregroundStyle(Theme.textDim) }
        Text("模型与 API Key 由 DeepSeek Harness（dsh）管理").lines(11.5, 16).foregroundStyle(Theme.textFaint)
      }
      .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading).card().padding(.top, -4)
    }
  }

  private func count(_ accounts: [Account], _ engine: String) -> Int { accounts.filter { $0.runs == engine }.count }

  private var createTitle: some View { Text("新增订阅登录态").font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.text).fixedSize() }
  private var createButtons: some View {
    HStack(spacing: 6) {
      ForEach(["codex", "claude", "pi"], id: \.self) { agent in
        Button { create(agent) } label: {
          HStack(spacing: 4) {
            Image(systemName: "plus").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.accent)
            Text(Agents.name(agent)).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
          }
          .fixedSize().padding(.horizontal, 10).padding(.vertical, 7).background(Theme.surface, in: Capsule())
          .overlay { Capsule().strokeBorder(Theme.border, lineWidth: Theme.hairline) }
        }.buttonStyle(PressFade(to: 0.72)).accessibilityLabel("新增 \(Agents.name(agent))")
      }
    }
  }

  private func create(_ agent: String) {
    entry = AccountEntry(steps: [.init(title: "新增 \(Agents.name(agent)) 订阅登录态", message: agent == "claude" ? "创建后先生成令牌，再把令牌导入电脑端的独立安全存储。" : "创建后会得到独立环境，下一步在官方 CLI 终端完成登录。", action: "创建", check: AccountEntry.name)]) { values in
      do { try await store.account("agent.account.create", ["agent": .string(agent), "name": .string(values[0])]); Haptics.success(); return nil } catch { return Words.error(error) }
    }
  }
}

/// One sign-in: what it is, how it is doing, how much of its quota is left, and what can be done to it.
struct AccountCard: View {
  var store: AccountsStore
  var account: Account
  @Binding var entry: AccountEntry?
  @Binding var ask: AccountAsk?
  @Environment(AppModel.self) private var model

  private var computer: Computer { store.computer }

  var body: some View {
    let api = account.apiProfile != nil, busy = store.busy != nil, active = account.activeSessions ?? 0
    VStack(alignment: .leading, spacing: Theme.Space.md) {
      HStack(spacing: Theme.Space.sm) {
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 6) {
            AgentGlyph(agent: account.runs, size: 17)
            Text(account.name).font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
            if account.isDefault { AccountBadge(text: "默认", color: Theme.accent, fill: Theme.accentBg) }
            if api { AccountBadge(text: "旧版 API", color: Theme.warn, fill: Theme.warnBg) }
          }
          HStack(spacing: 5) {
            StatusDot(color: Self.color(account.status), size: 7)
            Text(api ? Self.apiStatus(account) : Self.status(account.status)).font(Theme.meta).foregroundStyle(Theme.textDim)
            if let method = account.authMethod, !method.isEmpty { Text("· \(method)").font(Theme.meta).foregroundStyle(Theme.textDim).lineLimit(1) }
          }
          if !api, let detail = account.detail, !detail.isEmpty { line(detail) }
          line(environment + (active > 0 ? " · \(active) 个活动会话" : ""))
          if api { details }
          AccountUsage(account: account, usage: store.usage?.accounts?.first { $0.accountId == account.id }, now: store.now)
        }.frame(maxWidth: .infinity, alignment: .leading)
        if store.busy == account.id { ProgressView().controlSize(.small).tint(Theme.accent) }
      }
      Flow(spacing: Theme.Space.sm) {
        if api {
          let keyed = account.status != "signed_out"
          if computer.has("agent.api-validation.v1") { AccountAction(label: "测试 API 连接", disabled: busy || !keyed) { store.mutate(account.id, "agent.account.api.test", ["accountId": .string(account.id)], seconds: 50) } }
          if computer.has("agent.api-engine-validation.v1") { AccountAction(label: "验证 Agent 执行", disabled: busy || !keyed) { store.mutate(account.id, "agent.account.api.test", ["accountId": .string(account.id), "scope": "engine"], seconds: 95) } }
          AccountAction(label: active > 0 ? "结束会话后配置" : "重新配置", disabled: busy || active > 0, action: configure)
          AccountAction(label: active > 0 ? "结束会话后换 Key" : "替换 API Key", disabled: busy || active > 0) { credential("api_key") }
        } else {
          let claude = account.agent.rawValue == "claude" && account.managed == true
          AccountAction(label: claude ? "生成令牌" : account.status == "signed_in" ? "重新登录" : "登录", disabled: busy, action: logIn)
          if claude { AccountAction(label: "导入凭据", disabled: busy, action: chooseCredential) }
        }
        if !account.isDefault { AccountAction(label: "设为默认", disabled: busy) { store.mutate(account.id, "agent.account.default", ["accountId": .string(account.id)]) } }
        if account.managed == true { AccountAction(label: "重命名", disabled: busy, action: rename) }
        if account.status == "signed_in" {
          AccountAction(label: api && active > 0 ? "结束会话后移除密钥" : api ? "移除密钥" : "注销", disabled: busy || (api && active > 0), danger: true, action: signOut)
        }
        if account.managed == true { AccountAction(label: active > 0 ? "结束会话后删除" : "删除", disabled: busy || active > 0, danger: true, action: delete) }
      }
    }
    .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading).card()
  }

  private func line(_ text: String, color: Color = Theme.textFaint) -> some View {
    Text(text).lines(11.5, 16).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
  }

  private var environment: String {
    if let profile = account.apiProfile { return "\(account.runs) · \(Self.label(protocolOf(account))) · \(profile.model)\n\(profile.baseUrl)" }
    return account.managed == true ? "Prospero 独立订阅登录态" : "本机订阅环境"
  }

  @ViewBuilder private var details: some View {
    VStack(alignment: .leading, spacing: 3) {
      line("API 协议 · \(Self.apiStatus(account))")
      if let found = account.apiValidation {
        line([("runtime", "运行环境"), ("streaming", "流式响应"), ("tools", "工具调用")].map { key, name in
          "\(name)：\(found.checks?[key] == "passed" ? "通过" : found.checks?[key] == "failed" ? "失败" : "未测试")"
        }.joined(separator: " · "))
        line("\(found.detail)\n\(Date(timeIntervalSince1970: Double(found.checkedAt) / 1000).formatted(date: .numeric, time: .standard))")
      }
      if computer.has("agent.api-engine-validation.v1") || account.apiEngineValidation != nil {
        let state = account.apiEngineValidation?.status
        line(state == "passed" ? "Agent 执行验证通过" : state == "failed" ? "Agent 执行验证失败" : "Agent 执行未验证", color: state == "failed" ? Theme.danger : Theme.textFaint)
      }
    }
  }

  static func status(_ status: String) -> String { ["signed_in": "已登录", "signed_out": "未登录", "unavailable": "CLI 未安装", "error": "状态读取失败"][status] ?? status }
  static func color(_ status: String) -> Color {
    switch status { case "signed_in": Theme.success; case "unavailable": Theme.warn; case "error": Theme.danger; default: Theme.textFaint }
  }
  static func apiStatus(_ account: Account) -> String {
    account.status == "signed_out" ? "未配置密钥" : account.status == "unavailable" ? "运行环境不可用"
      : account.apiValidation?.status == "passed" ? "API 检查通过" : account.apiValidation?.status == "failed" ? "API 检查失败" : "已配置 · 未验证"
  }
  /// The old app names the agent each protocol belongs to.
  static func label(_ kind: APIProtocol) -> String {
    switch kind { case .responses: "OpenAI Responses（Codex）"; case .chat: "OpenAI Chat Completions（OpenCode）"; case .anthropic: "Anthropic Messages（Claude）" }
  }
  private func protocolOf(_ account: Account) -> APIProtocol {
    if let known = account.apiProfile?.protocol.flatMap(APIProtocol.init) { return known }
    return account.agent.rawValue == "claude" ? .anthropic : ["opencode", "agy"].contains(account.agent.rawValue) ? .chat : .responses
  }

  // MARK: Actions

  private func logIn() {
    store.mutate(account.id, "agent.account.login", ["accountId": .string(account.id), "cols": 80, "rows": 24]) { result in
      if let sid = result.sessionId { model.push(.terminal(host: computer.id, sid: sid)) } else { store.problem = "电脑端没有返回登录终端" }
    }
  }
  private func chooseCredential() {
    ask = AccountAsk(title: "导入 Claude 凭据", message: "选择这个独立环境使用的认证方式。", choices: [
      .init(label: "订阅账号令牌") { credential("oauth_token") },
      .init(label: "Console API Key") { credential("api_key") },
    ])
  }
  private func credential(_ kind: String) {
    let api = account.apiProfile != nil
    let title = api ? "保存 API Key" : kind == "oauth_token" ? "导入订阅账号令牌" : "导入 Anthropic API Key"
    let message = api ? "粘贴此独立 API Profile 的新 Key。原有 Key 不会显示或回传。"
      : kind == "oauth_token" ? "先点“生成令牌”完成 claude setup-token，再粘贴终端最后显示的令牌。" : "粘贴该账号自己的 Anthropic Console API Key。"
    entry = AccountEntry(steps: [.init(title: title, message: message, action: "安全保存", secure: true) { value in
      if value.isEmpty { return "请粘贴凭据" }
      if value.count < (api ? 1 : 20) { return "凭据长度不正确" }
      return AccountEntry.secret(value)
    }]) { values in
      do {
        try await store.account("agent.account.credential.set", ["accountId": .string(account.id), "credentialKind": .string(kind), "credential": .string(values[0])])
        Haptics.success(); return nil
      } catch { return Words.error(error) }
    }
  }
  private func rename() {
    entry = AccountEntry(steps: [.init(title: "重命名账号", text: account.name, action: "保存", check: AccountEntry.name)]) { values in
      do { try await store.account("agent.account.rename", ["accountId": .string(account.id), "name": .string(values[0])]); return nil } catch { return Words.error(error) }
    }
  }
  /// The address, model and key of an API profile made before there were model sources, one after the other.
  private func configure() {
    guard let profile = account.apiProfile else { return }
    let kind = protocolOf(account)
    entry = AccountEntry(steps: [
      .init(title: "API Base URL", message: kind == .anthropic ? "输入 API 根地址，例如 https://api.anthropic.com，不要包含 /v1/messages。" : "输入 API 前缀，例如 https://gateway.example.com/v1，不要包含 \(kind == .responses ? "/responses" : "/chat/completions")。",
        text: profile.baseUrl, action: "下一步") { $0.isEmpty ? "请输入内容" : $0.count > 2000 || AccountEntry.broken($0) ? "API 地址格式不正确" : nil },
      .init(title: "默认模型", message: "输入该服务中要作为默认模型使用的精确模型 ID。", text: profile.model, action: "下一步") { $0.isEmpty ? "请输入内容" : $0.count > 300 || AccountEntry.broken($0) ? "模型名称格式不正确" : nil },
      .init(title: "API Key（可选）", message: "留空会保留现有 Key；新 Key 仅写入电脑端安全存储。", action: "保存配置", secure: true) { $0.isEmpty ? nil : AccountEntry.secret($0) },
    ]) { values in
      do {
        try await store.account("agent.account.api.configure", ["accountId": .string(account.id), "provider": kind == .anthropic ? "anthropic_compatible" : "openai_compatible", "protocol": .string(kind.rawValue),
          "baseUrl": .string(values[0]), "model": .string(values[1]), "apiKey": values[2].isEmpty ? nil : .string(values[2])])
        Haptics.success(); return nil
      } catch { return Words.error(error) }
    }
  }
  private func signOut() {
    let api = account.apiProfile != nil
    ask = AccountAsk(title: api ? "移除 API Key" : "注销账号", message: api ? "移除 \(account.name) 的 API Key？该独立配置与会话历史会保留。" : "从 \(account.name) 的独立环境注销 \(Agents.name(account.agent.rawValue))？",
      action: api ? "移除" : "注销") { store.mutate(account.id, "agent.account.logout", ["accountId": .string(account.id)]) }
  }
  private func delete() {
    ask = AccountAsk(title: "删除独立账号环境", message: "会注销 \(account.name)，并删除它的本机配置、会话历史和插件状态。工作区文件不会删除。", action: "删除") {
      store.mutate(account.id, "agent.account.delete", ["accountId": .string(account.id)])
    }
  }
}

/// Where the account's quota comes from, how much is left of the window that is nearest its end, and when it starts over.
struct AccountUsage: View {
  var account: Account
  var usage: UsageAccount?
  var now: Date

  var body: some View {
    let window = usage?.windows.max { $0.utilization < $1.utilization }
    let api = account.apiProfile != nil || usage?.source == "api"
    let left = window.map { max(0, min(100, Int((100 - $0.utilization).rounded()))) }
    VStack(alignment: .leading, spacing: 5) {
      Flow(spacing: Theme.Space.sm) {
        Text(source).font(Theme.meta).foregroundStyle(Theme.accent).padding(.horizontal, 7).padding(.vertical, 3)
          .background(Theme.accentBg, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        Text(left.map { "\(window?.label ?? "额度")剩余 \($0)%" } ?? (api ? "由 API 服务商计费" : usage?.reason ?? "额度暂不可用"))
          .font(Theme.meta).monospacedDigit().foregroundStyle(left.map(Self.color) ?? Theme.textDim).padding(.vertical, 3)
      }
      if let window, let left {
        GeometryReader { space in
          Capsule().fill(Self.color(left)).frame(width: space.size.width * Double(left) / 100)
        }
        .frame(height: 4).background(Theme.surfaceRaised, in: Capsule())
        .accessibilityLabel("\(window.label)剩余 \(left)%")
        if let resets = Self.until(window.resetsAt, now: now) { Text(resets).font(Theme.meta).monospacedDigit().foregroundStyle(Theme.textFaint) }
      }
    }
    .padding(.top, 3)
  }

  private var source: String {
    let method = account.authMethod ?? ""
    if account.apiProfile != nil || usage?.source == "api" || method.localizedCaseInsensitiveContains("api") { return "API 模型" }
    if let plan = usage?.subscription, !plan.isEmpty { return "\(plan) 订阅" }
    if method.localizedCaseInsensitiveContains("chatgpt") { return "ChatGPT 订阅" }
    return account.status == "signed_in" ? "官方订阅账号" : "来源待登录"
  }
  static func color(_ left: Int) -> Color { left < 15 ? Theme.danger : left < 35 ? Theme.warn : Theme.accent }
  /// "3 小时 12 分后重置": the two largest units, as the old app wrote it.
  static func until(_ iso: String?, now: Date) -> String? {
    guard let iso, let date = (try? Date(iso, strategy: .iso8601)) ?? (try? Date(iso, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) else { return nil }
    let seconds = Int(date.timeIntervalSince(now))
    if seconds <= 0 { return "即将重置" }
    if seconds < 60 { return "\(seconds) 秒后重置" }
    let days = seconds / 86400, hours = seconds % 86400 / 3600, minutes = seconds % 3600 / 60
    var parts: [String] = []
    if days > 0 { parts.append("\(days) 天") }
    if hours > 0 { parts.append("\(hours) 小时") }
    if minutes > 0, days == 0 { parts.append("\(minutes) 分") }
    return parts.prefix(2).joined(separator: " ") + "后重置"
  }
}
