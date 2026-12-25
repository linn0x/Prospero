import Observation
import ProsperoKit
import SwiftUI

/// What one computer knows about sign-ins and model sources, shared by the pages here.
@MainActor @Observable final class AccountsStore {
  let computer: Computer
  var accounts: [Account] = []
  var sources: [ModelSource] = []
  var usage: WireUsage?
  var loaded = false
  var problem: String?
  /// The account or source something is being done to.
  var busy: String?
  init(_ computer: Computer) { self.computer = computer }

  var hasSources: Bool { computer.has("model.sources.v1") }
  var legacy: [Account] { accounts.filter(\.isLegacyProfile) }

  func load() async {
    async let used = try? computer.usage()
    do { accounts = try await computer.account("agent.accounts.list").accounts; problem = nil } catch { problem = Words.error(error) }
    if hasSources, let found = try? await computer.sources(.list).sources { sources = found }
    if let used = await used { usage = used }
    loaded = true
  }
  func readUsage() async { if let used = try? await computer.usage() { usage = used } }

  @discardableResult func account(_ kind: String, _ body: [String: JSON?], seconds: Double = 45) async throws -> AccountResult {
    let result = try await computer.account(kind, body, seconds: seconds)
    accounts = result.accounts
    return result
  }
  @discardableResult func change(_ action: SourceAction) async throws -> SourceResult {
    let result = try await computer.sources(action)
    if let next = result.sources { sources = next } else if let next = try? await computer.sources(.list).sources { sources = next }
    return result
  }
}

/// A question before something that cannot be undone.
struct AccountAsk: Identifiable {
  var id = UUID()
  var title: String
  var message = ""
  var action: String
  var run: @MainActor () -> Void
}
extension View {
  func asking(_ ask: Binding<AccountAsk?>) -> some View {
    alert(ask.wrappedValue?.title ?? "", isPresented: Binding(get: { ask.wrappedValue != nil }, set: { if !$0 { ask.wrappedValue = nil } }), presenting: ask.wrappedValue) { asked in
      Button(asked.action, role: .destructive) { asked.run() }
      Button("取消", role: .cancel) {}
    } message: { Text($0.message) }
  }
}

struct AccountsScreen: View {
  var computer: Computer
  @Environment(AppModel.self) private var model
  @State private var store: AccountsStore?
  @State private var page = Page.subscriptions
  @State private var agent: String?
  @State private var prompt: Prompt?
  @State private var key: KeyPrompt?
  @State private var ask: AccountAsk?
  @State private var failure: Failure?
  @State private var editing: Account?
  @State private var creating = false
  @State private var tidying = false

  enum Page { case subscriptions, sources }

  var body: some View {
    LinkGate(computer: computer) {
      if !computer.has("agent.accounts.v1") { Empty(title: "需要升级电脑端", symbol: "arrow.up.circle", text: "当前电脑端还不支持账号管理，请先升级并重启 Prospero。") }
      else if let store { list(store) }
      else { ProgressView() }
    }
    .navigationTitle("账号与模型源").navigationBarTitleDisplayMode(.inline)
    .task {
      let store = store ?? AccountsStore(computer)
      self.store = store
      await store.load()
      // Quotas move while the page is open.
      while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)); await store.readUsage() }
    }
    .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    .sheet(item: $key) { KeySheet(prompt: $0) }
    .sheet(item: $editing) { account in if let store { LegacyEditor(store: store, account: account) } }
    .sheet(isPresented: $creating) { if let store { SourceCreator(store: store) } }
    .sheet(isPresented: $tidying) { if let store { MigrationsSheet(store: store) } }
    .asking($ask)
    .failure($failure)
  }

  private func list(_ store: AccountsStore) -> some View {
    List {
      Picker("管理", selection: $page) {
        Text("订阅管理 (\(store.accounts.subscriptions.count))").tag(Page.subscriptions)
        Text("API 模型源 (\(store.sources.count))").tag(Page.sources)
      }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
      if let problem = store.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
      if !store.loaded { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
      else if page == .subscriptions { subscriptions(store) }
      else { sources(store) }
    }
    .refreshable { await store.load() }
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        if page == .subscriptions {
          Menu("筛选", systemImage: agent == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") {
            Picker("筛选", selection: $agent) {
              Text("全部订阅 (\(store.accounts.subscriptions.count))").tag(String?.none)
              ForEach(engines(store), id: \.self) { name in Text("\(Agents.name(name)) (\(store.accounts.subscriptions.filter { $0.runs == name }.count))").tag(String?.some(name)) }
            }
          }
        }
        Menu("添加", systemImage: "plus") {
          Section("新增订阅登录态") { ForEach(["codex", "claude", "pi"], id: \.self) { name in Button(Agents.name(name)) { create(store, name) } } }
          if store.hasSources { Button("添加模型源", systemImage: "server.rack") { creating = true } }
        }
      }
    }
  }

  private func engines(_ store: AccountsStore) -> [String] {
    let found = Set(store.accounts.subscriptions.map(\.runs))
    return Agents.all.filter { found.contains($0) || ["codex", "claude"].contains($0) }
  }

  // MARK: Subscriptions

  @ViewBuilder private func subscriptions(_ store: AccountsStore) -> some View {
    let shown = store.accounts.subscriptions.filter { agent == nil || $0.runs == agent }
    Section {
      if shown.isEmpty { Text("当前筛选下没有订阅账号。点右上角 + 新增一个独立的订阅登录态。").foregroundStyle(.secondary) }
      ForEach(shown) { account in
        row(store, account) { subscriptionMenu(store, account) }
          .swipeActions(edge: .trailing) { if account.managed == true { Button("删除", systemImage: "trash", role: .destructive) { delete(store, account) } } }
          .swipeActions(edge: .leading) { if !account.isDefault { Button("设为默认", systemImage: "star") { setDefault(store, account) }.tint(.accent) } }
      }
    }
    let old = store.legacy.filter { agent == nil || $0.runs == agent }
    if !old.isEmpty {
      Section {
        ForEach(old) { account in row(store, account) { legacyMenu(store, account) } }
        if store.hasSources { Button("整理到 API 模型源…") { tidying = true } }
      } header: { Text("旧版独立 API") } footer: { if store.hasSources { Text("第三方 API 现在统一在「API 模型源」中管理，旧版 Profile 可以归并过去。") } }
    }
  }

  private func row<Actions: View>(_ store: AccountsStore, _ account: Account, @ViewBuilder actions: () -> Actions) -> some View {
    let used = store.usage?.accounts?.first { $0.accountId == account.id }
    return HStack(alignment: .top, spacing: 12) {
      AgentMark(agent: account.runs)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(account.name).lineLimit(1)
          if account.isDefault { Text("默认").font(.caption2.weight(.medium)).foregroundStyle(.tint) }
        }
        Text(summary(account, plan: used?.subscription)).font(.footnote).foregroundStyle(.secondary)
        if let profile = account.apiProfile { Text("\(profile.model)\n\(profile.baseUrl)").font(.caption).foregroundStyle(.tertiary).lineLimit(2).truncationMode(.middle) }
        else if let detail = account.detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.tertiary).lineLimit(2) }
        if let validation = account.apiValidation, !validation.passed, !validation.detail.isEmpty { Text(validation.detail).font(.caption).foregroundStyle(.red).lineLimit(3) }
        ForEach(used?.windows ?? [], id: \.label) { UsageBar(window: $0) }
      }
      Spacer(minLength: 0)
      if store.busy == account.id { ProgressView() } else { Menu(content: actions) { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 32, height: 32) }.disabled(store.busy != nil).accessibilityLabel("操作：\(account.name)") }
    }
  }

  private func summary(_ account: Account, plan: String?) -> String {
    var parts: [String] = []
    if account.isLegacyProfile {
      parts.append(account.status == "signed_out" ? "未配置密钥" : account.status == "unavailable" ? "运行环境不可用"
        : account.apiValidation?.status == "passed" ? "API 检查通过" : account.apiValidation?.status == "failed" ? "API 检查失败" : "已配置 · 未验证")
      if let engine = account.apiEngineValidation { parts.append(engine.passed ? "Agent 执行验证通过" : "Agent 执行验证失败") }
    } else {
      parts.append(["signed_in": "已登录", "signed_out": "未登录", "unavailable": "CLI 未安装", "error": "状态读取失败"][account.status] ?? account.status)
      if let plan, !plan.isEmpty { parts.append(plan) }
      parts.append(account.managed == true ? "独立登录态" : "本机环境")
    }
    if let active = account.activeSessions, active > 0 { parts.append("\(active) 个活动会话") }
    return parts.joined(separator: " · ")
  }

  @ViewBuilder private func subscriptionMenu(_ store: AccountsStore, _ account: Account) -> some View {
    let claude = account.agent.rawValue == "claude" && account.managed == true
    Button(claude ? "生成令牌" : account.status == "signed_in" ? "重新登录" : "登录", systemImage: "terminal") { logIn(store, account) }
    if claude {
      Menu("导入凭据", systemImage: "key") {
        Button("订阅账号令牌") { credential(store, account, "oauth_token") }
        Button("Console API Key") { credential(store, account, "api_key") }
      }
    }
    if !account.isDefault { Button("设为默认", systemImage: "star") { setDefault(store, account) } }
    if account.managed == true { Button("重命名", systemImage: "pencil") { rename(store, account) } }
    Divider()
    if account.status == "signed_in" { Button("注销", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { signOut(store, account) } }
    if account.managed == true { Button("删除", systemImage: "trash", role: .destructive) { delete(store, account) } }
  }

  @ViewBuilder private func legacyMenu(_ store: AccountsStore, _ account: Account) -> some View {
    let idle = (account.activeSessions ?? 0) == 0, keyed = account.status != "signed_out"
    if computer.has("agent.api-validation.v1") { Button("测试 API 连接", systemImage: "network") { test(store, account, engine: false) }.disabled(!keyed) }
    if computer.has("agent.api-engine-validation.v1") { Button("验证 Agent 执行", systemImage: "checkmark.seal") { test(store, account, engine: true) }.disabled(!keyed) }
    Button(idle ? "重新配置" : "结束会话后配置", systemImage: "slider.horizontal.3") { editing = account }.disabled(!idle)
    Button(idle ? "替换 API Key" : "结束会话后换 Key", systemImage: "key") { credential(store, account, "api_key") }.disabled(!idle)
    if account.managed == true { Button("重命名", systemImage: "pencil") { rename(store, account) } }
    Divider()
    if keyed { Button(idle ? "移除密钥" : "结束会话后移除密钥", systemImage: "key.slash", role: .destructive) { signOut(store, account) }.disabled(!idle) }
    if account.managed == true { Button("删除", systemImage: "trash", role: .destructive) { delete(store, account) } }
  }

  // MARK: Actions

  private func run(_ store: AccountsStore, _ id: String, _ work: @escaping @MainActor () async throws -> Void) {
    guard store.busy == nil else { return }
    store.busy = id
    Task {
      defer { store.busy = nil }
      do { try await work() } catch { Haptics.warning(); failure = Failure(text: Words.error(error)) }
    }
  }

  private func create(_ store: AccountsStore, _ agent: String) {
    prompt = Prompt(title: "新增 \(Agents.name(agent)) 订阅登录态", message: agent == "claude" ? "创建后先生成令牌，再把令牌导入电脑端的独立安全存储。" : "创建后会得到独立环境，下一步在官方 CLI 终端完成登录。", placeholder: "名称", action: "创建") { name in
      guard !name.isEmpty else { return "请输入内容" }
      do { try await store.account("agent.account.create", ["agent": .string(agent), "name": .string(name)]); Haptics.success(); return nil } catch { return Words.error(error) }
    }
  }
  private func rename(_ store: AccountsStore, _ account: Account) {
    prompt = Prompt(title: "重命名账号", placeholder: "名称", text: account.name, action: "保存") { name in
      guard !name.isEmpty else { return "请输入内容" }
      do { try await store.account("agent.account.rename", ["accountId": .string(account.id), "name": .string(name)]); return nil } catch { return Words.error(error) }
    }
  }
  private func logIn(_ store: AccountsStore, _ account: Account) {
    run(store, account.id) {
      let result = try await store.account("agent.account.login", ["accountId": .string(account.id), "cols": 80, "rows": 24])
      guard let sid = result.sessionId else { throw WireFailure(message: "电脑端没有返回登录终端") }
      model.push(.terminal(host: computer.id, sid: sid))
    }
  }
  private func credential(_ store: AccountsStore, _ account: Account, _ kind: String) {
    let title = account.apiProfile != nil ? "保存 API Key" : kind == "oauth_token" ? "导入订阅账号令牌" : "导入 Anthropic API Key"
    let message = account.apiProfile != nil ? "粘贴此独立 API Profile 的新 Key。原有 Key 不会显示或回传。"
      : kind == "oauth_token" ? "先点“生成令牌”完成 claude setup-token，再粘贴终端最后显示的令牌。" : "粘贴该账号自己的 Anthropic Console API Key。"
    key = KeyPrompt(title: title, message: message) { _, secret in
      do {
        try await store.account("agent.account.credential.set", ["accountId": .string(account.id), "credentialKind": .string(kind), "credential": .string(secret)])
        Haptics.success(); model.say("已保存到电脑")
        return nil
      } catch { return Words.error(error) }
    }
  }
  private func setDefault(_ store: AccountsStore, _ account: Account) {
    run(store, account.id) { try await store.account("agent.account.default", ["accountId": .string(account.id)]); Haptics.success() }
  }
  private func signOut(_ store: AccountsStore, _ account: Account) {
    let api = account.apiProfile != nil
    ask = AccountAsk(title: api ? "移除 API Key" : "注销账号", message: api ? "移除 \(account.name) 的 API Key？该独立配置与会话历史会保留。" : "从 \(account.name) 的独立环境注销 \(Agents.name(account.agent.rawValue))？",
      action: api ? "移除" : "注销") { run(store, account.id) { try await store.account("agent.account.logout", ["accountId": .string(account.id)]) } }
  }
  private func delete(_ store: AccountsStore, _ account: Account) {
    if let active = account.activeSessions, active > 0 { failure = Failure(text: "这个账号仍有 \(active) 个活动会话，请先结束它们。"); return }
    ask = AccountAsk(title: "删除独立账号环境", message: "会注销 \(account.name)，并删除它的本机配置、会话历史和插件状态。工作区文件不会删除。", action: "删除") {
      run(store, account.id) { try await store.account("agent.account.delete", ["accountId": .string(account.id)]) }
    }
  }
  /// Sends small requests that may cost credits; the engine check also starts the agent.
  private func test(_ store: AccountsStore, _ account: Account, engine: Bool) {
    run(store, account.id) {
      do {
        let result = try await store.account("agent.account.api.test", ["accountId": .string(account.id), "scope": engine ? "engine" : nil], seconds: engine ? 95 : 50)
        guard let found = engine ? result.engineValidation : result.validation else { return }
        if found.passed { Haptics.success(); model.say(engine ? "Agent 执行验证通过" : "API 检查通过") }
        else { failure = Failure(text: found.detail.isEmpty ? (engine ? "Agent 执行验证失败" : "API 检查失败") : found.detail) }
      } catch {
        // A failed check is a refusal; what it found is kept with the account.
        if let next = try? await computer.account("agent.accounts.list").accounts { store.accounts = next }
        throw error
      }
    }
  }

  // MARK: Model sources

  @ViewBuilder private func sources(_ store: AccountsStore) -> some View {
    if !store.hasSources { Text("升级并重启电脑端 Prospero 后即可管理共享 API 模型源。").foregroundStyle(.secondary) }
    else {
      Section {
        if store.sources.isEmpty { Text("电脑端暂无 API 模型源。同一服务地址只需配置一次，即可启用多个模型供各个 agent 共享。").foregroundStyle(.secondary) }
        ForEach(store.sources) { source in
          NavigationLink { SourceScreen(store: store, id: source.id) } label: {
            VStack(alignment: .leading, spacing: 3) {
              Text(source.name).lineLimit(1)
              Text("\(source.routes.filter(\.enabled).count) 个模型 · \(source.endpoints.map(\.protocol.name).joined(separator: "、"))\(source.enabled ? "" : " · 已停用")").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
          }
          .swipeActions(edge: .trailing) {
            Button("删除", systemImage: "trash", role: .destructive) {
              ask = AccountAsk(title: "删除模型源", message: "删除「\(source.name)」和它保存在电脑上的 Key？已有会话不受影响。", action: "删除") { run(store, source.id) { try await store.change(.delete(source)) } }
            }
            Button(source.enabled ? "停用" : "启用", systemImage: source.enabled ? "pause" : "play") { run(store, source.id) { try await store.change(.update(source, enabled: !source.enabled)) } }.tint(.gray)
          }
        }
        Button("添加模型源", systemImage: "plus") { creating = true }
        if !store.legacy.isEmpty { Button("整理旧版 API…", systemImage: "tray.and.arrow.down") { tidying = true } }
      }
    }
  }
}
