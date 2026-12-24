import ProsperoKit
import SwiftUI

/// Subscriptions: each agent's own sign-in, and more of them side by side.
struct AccountsPage: View {
  let window: WindowModel
  private var app: AppModel { window.app }
  private var providers: Providers { app.providers }
  @State private var work: Work
  @State private var adding = false
  @State private var agent = "claude"
  @State private var name = ""
  @State private var renaming: Account?
  @State private var newName = ""
  @State private var settings: Account?
  init(window: WindowModel) { self.window = window; _work = State(initialValue: Work(window.app)) }

  var body: some View {
    if let settings { AccountSettings(app: app, account: settings) { self.settings = nil } } else { list }
  }

  private var list: some View {
    VStack(alignment: .leading, spacing: 0) {
      PageHeader(title: L("Accounts", "账号"), about: L("Subscriptions the agents sign in to themselves. For API keys, use Model Sources.", "各 Agent 自己登录的订阅。使用 API Key 请到“模型源”。")) {
        PlainIcon(icon: "refresh-cw", name: L("Refresh accounts", "刷新账号")) { work.run("refresh") { _ in await providers.readAccounts(); await providers.readUsage(now: true); return nil } }.disabled(work.busy != nil)
        if !adding { Button { adding = true; name = "" } label: { IconLabel(L("Add Subscription", "添加订阅"), "plus") }.buttonStyle(PillStyle(prominent: true)).disabled(app.store.link != .online) }
      }
      Outcome(work: work, elsewhere: providers.subscriptions.map(\.id))
      if app.store.link != .online { Notice(kind: .warning, text: L("The background service is offline.", "后台服务离线。")).padding(.bottom, 16) }
      if let problem = providers.problem { Notice(kind: .error, text: problem, retry: { Task { await providers.readAccounts() } }).padding(.bottom, 16) }
      if adding { Section(L("New subscription", "新订阅"), about: L("It is kept apart from the others. The agent’s own tool opens in a terminal and asks you to sign in.", "与其他账号互相隔离。接下来会打开终端，由官方命令行工具引导登录。")) { form } }
      if providers.accounts == nil, app.store.link == .online, providers.problem == nil {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L("Asking the agents…", "正在读取账号状态…")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) }.padding(.vertical, 20)
      }
      ForEach(groups, id: \.0) { agent, accounts in
        Section(Session.agentNames[agent] ?? agent, icon: Icon.agent(agent)) { ForEach(accounts) { row($0) } }
      }
    }
    .task(id: app.store.link) { await providers.readAccounts(); await providers.readUsage() }
    // Signing in happens in a browser or a terminal.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await providers.readAccounts() } }
  }

  private var groups: [(String, [Account])] {
    let all = Dictionary(grouping: providers.subscriptions.filter { $0.hasSettings || $0.status != "unavailable" }, by: \.agent.rawValue), order = ["claude", "codex", "agy", "pi"]
    return all.sorted { (order.firstIndex(of: $0.key) ?? 9, $0.key) < (order.firstIndex(of: $1.key) ?? 9, $1.key) }.map { ($0.key, $0.value) }
  }

  @ViewBuilder private var form: some View {
    SettingRow(title: "Agent") { Choice(value: $agent, options: [("claude", "Claude (Pro / Max / Team)"), ("codex", "Codex (ChatGPT Plus / Pro / Team)")], width: 280, name: "Agent") }
    SettingRow(title: L("Name", "名称")) { Field(name: L("Account name", "账号名称"), text: $name, prompt: L("Work", "工作账号"), limit: 80).frame(width: 280) }
    Row {
      Buttons(save: L("Create and Sign In", "创建并登录"), ready: !name.trimmingCharacters(in: .whitespaces).isEmpty, busy: work.busy != nil) { adding = false } done: { create() }
    }
  }
  private func create() {
    work.run("create") { client in
      let result = try await client.createAccount(agent, name: name.trimmingCharacters(in: .whitespaces))
      adding = false
      await providers.readAccounts()
      guard let id = result.accountId else { return L("The account was created. Sign in from its row.", "账号已创建，请从列表中登录。") }
      do { try await logIn(client, id) } catch { throw FeatureError(code: "", message: L("The account was created, but signing in did not start: ", "账号已创建，但登录没有启动：") + describe(error)) }
      return nil
    }
  }
  private func logIn(_ client: DaemonClient, _ id: String) async throws {
    let session = try await client.session(client.logIn(id))
    app.store.adopt(session)
    window.open(session.id)
  }

  private func row(_ account: Account) -> some View {
    let usage = providers.usage(of: account), signedOut = account.status == "signed_out"
    return Row {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
              if renaming?.id == account.id {
                Field(name: L("New name", "新名称"), text: $newName, limit: 80, autofocus: true, cancel: { renaming = nil }) { rename(account) }.frame(width: 220)
              } else {
                Text(account.isNative ? L("This Mac’s sign-in", "本机登录") : account.name).font(.ui(size: 13, weight: .medium)).lineLimit(1)
              }
              if account.isDefault, ["claude", "codex"].contains(account.agent.rawValue) { Tag(text: L("Default", "默认")) }
              if let plan = usage?.subscription, !plan.isEmpty { Tag(text: plan.capitalized) }
            }
            HStack(spacing: 6) {
              Circle().fill(Color(account.status == "signed_in" ? Theme.green : signedOut ? Theme.yellow : Theme.red)).frame(width: 6, height: 6)
              Text(status(account)).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1).truncationMode(.middle).help(account.detail ?? "")
            }
          }
          Spacer(minLength: 0)
          if account.managed == true, signedOut {
            Button(L("Sign In", "登录")) { work.run(account.id) { try await logIn($0, account.id); return nil } }.buttonStyle(PillStyle(small: true))
          }
          if account.hasSettings { more(account) }
        }
        RowError(work: work, name: account.id)
        if !signedOut, account.status != "unavailable" { UsageMeters(agent: account.agent.rawValue, usage: usage, loaded: providers.usage != nil, failed: providers.usageFailed) }
      }
    }
    .disabled(work.busy != nil || app.store.link != .online)
  }

  private func status(_ account: Account) -> String {
    let state = switch account.status {
    case "signed_in": L("Signed in", "已登录"); case "signed_out": L("Not signed in", "未登录")
    case "unavailable": L("Not installed", "未安装"); default: L("Its state is unknown", "状态未知")
    }
    let sessions = account.activeSessions.flatMap { $0 > 0 ? L("\($0.of("active session"))", "\($0) 个活动会话") : nil }
    return ([state, sessions] + [account.status == "unavailable" ? nil : account.detail]).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
  }

  private func more(_ account: Account) -> some View {
    MoreMenu(name: L("More for ", "更多操作：") + (account.isNative ? Session.agentNames[account.agent.rawValue] ?? "" : account.name)) {
      if !account.isDefault { Button(L("Use as Default", "设为默认")) { run(account, L("Default changed", "已更改默认账号")) { try await $0.setDefault(account: account.id) } } }
      Button(L("Advanced…", "高级设置…")) { settings = account }
      if account.managed == true {
        Button(L("Rename", "重命名")) { newName = account.name; renaming = account }
        Divider()
        if account.status == "signed_in" { Button(L("Sign Out", "退出登录")) { run(account, L("Signed out", "已退出登录")) { try await $0.logOut(account.id) } } }
        Button(L("Delete…", "删除…"), role: .destructive) {
          app.confirm(L("Delete “\(account.name)”?", "删除账号“\(account.name)”？"), L("Its sign-in is removed from this Mac. Past conversations stay.", "会从这台电脑移除它的登录信息，历史会话保留。"), L("Delete Account", "删除账号")) {
            run(account, L("Deleted “\(account.name)”", "已删除“\(account.name)”")) { try await $0.deleteAccount(account.id) }
          }
        }
        .disabled((account.activeSessions ?? 0) > 0)
      }
    }
  }
  private func rename(_ account: Account) {
    guard renaming?.id == account.id else { return }
    let next = newName.trimmingCharacters(in: .whitespaces)
    renaming = nil
    if !next.isEmpty, next != account.name { run(account, L("Renamed", "已重命名")) { try await $0.rename(account: account.id, to: next) } }
  }
  private func run(_ account: Account, _ done: String, _ request: @escaping @MainActor (DaemonClient) async throws -> Void) {
    work.run(account.id) { try await request($0); await providers.readAccounts(); return done }
  }
}

/// What is left of a subscription's limits.
private struct UsageMeters: View {
  let agent: String
  let usage: Usage?
  let loaded, failed: Bool
  var body: some View {
    if let usage, usage.available {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(usage.windows.indices, id: \.self) { index in
          let window = usage.windows[index]
          meter(window.label, window.left, window.resets.map { L("resets ", "重置于 ") + $0.formatted(Date.FormatStyle(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened, locale: Locale(identifier: L("en_US", "zh_CN")))) } ?? "")
        }
        if let left = usage.spendRemainingPercent { meter(L("Spending limit", "消费上限"), max(0, min(100, Int(left.rounded()))), "\(usage.spendUsed ?? "—") / \(usage.spendLimit ?? "—")") }
        let facts = [usage.creditsUnlimited == true ? L("Unlimited credits", "Credits 无限") : usage.creditsBalance.map { "Credits \($0)" }, usage.lifetimeTokens.map { L("\($0.formatted()) tokens so far", "累计 \($0.formatted()) Tokens") }].compactMap { $0 }
        if let day = usage.dailyUsage?.last { note("\(day.date): " + L("\(day.tokens.formatted()) tokens", "\(day.tokens.formatted()) Tokens")) }
        if !facts.isEmpty { note(facts.joined(separator: " · ")) }
        if usage.windows.isEmpty, usage.spendRemainingPercent == nil { note(usage.reason.map(said) ?? L("The agent reports no limits.", "没有返回套餐额度信息。")) }
      }
    } else if let reason = usage?.reason, !reason.isEmpty { note(said(reason)).help(said(reason)) }
    else if loaded { note(agent == "agy" ? L("Uses the quota of Antigravity on this Mac.", "使用本机 Antigravity 的订阅额度。") : L("Usage is not available for this account.", "这个账号暂无可读取的额度。")) }
    else if failed { note(L("Usage could not be read.", "额度读取失败。")) }
  }
  private func note(_ text: String) -> some View { Text(text).lineLimit(2).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)) }
  private func meter(_ name: String, _ left: Int, _ detail: String) -> some View {
    HStack(spacing: 10) {
      Text(name).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1).frame(width: 96, alignment: .leading)
      Capsule().fill(Color(Theme.strong)).overlay(alignment: .leading) { GeometryReader { box in Capsule().fill(Color(left <= 10 ? Theme.red : left <= 30 ? Theme.yellow : Theme.accent)).frame(width: box.size.width * CGFloat(left) / 100) } }.frame(height: 5)
      Text(L("\(left)% left", "剩余 \(left)%")).font(.ui(size: 12).monospacedDigit()).frame(width: 72, alignment: .trailing)
      Text(detail).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1).frame(width: 130, alignment: .trailing)
    }
  }
}

/// Defaults, proxy and variables for one subscription's new sessions.
private struct AccountSettings: View {
  let app: AppModel
  let account: Account
  let close: () -> Void
  @State private var work: Work
  @State private var config: AccountConfig?
  @State private var model = ""
  @State private var effort = ""
  @State private var proxy = ""
  @State private var direct = ""
  @State private var variables = ""
  @State private var source = ""
  @State private var showsSource = false
  /// Saved somewhere else since it was read here.
  @State private var stale = false
  init(app: AppModel, account: Account, close: @escaping () -> Void) { self.app = app; self.account = account; self.close = close; _work = State(initialValue: Work(app)) }

  private var document: AccountConfig.Document? { config?.documents.first }
  private func has(_ key: String) -> Bool { document?.editableKeys.contains(key) == true }
  private var badEffort: Bool { !effort.isEmpty && config?.supportedEfforts.contains(effort) == false }
  private var changes: [String: JSON] {
    guard let config, let document else { return [:] }
    var changes: [String: JSON] = [:]
    func text(_ key: String, _ value: String, _ saved: String?) {
      let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
      if value != saved ?? "" { changes[key] = value.isEmpty ? .null : .string(value) }
    }
    text("defaultModel", model, config.defaultModel); text("defaultEffort", effort, config.defaultEffort)
    text("proxyUrl", proxy, config.proxyUrl); text("noProxy", direct, config.noProxy)
    if variables != EnvironmentText.text(config.env ?? [:]) { changes["env"] = (try? EnvironmentText.parse(variables)).map { $0.isEmpty ? .null : .object($0.mapValues(JSON.string)) } ?? .null }
    if source != document.content { changes["content"] = .string(source) }
    return changes
  }

  var body: some View {
    SubPage(title: account.isNative ? Session.agentNames[account.agent.rawValue] ?? account.name : account.name, back: L("Accounts", "账号"),
      about: L("Applies to new sessions only.", "只影响之后新建的会话。") + (config.map { $0.activeSessions > 0 ? L(" Nothing changes for \($0.activeSessions.of("open session")).", " \($0.activeSessions) 个打开的会话保持原样。") : "" } ?? ""), close: leave) {
      Outcome(work: work)
      if stale {
        Notice(kind: .warning, text: L("These settings were changed somewhere else, so yours were not saved.", "配置已在别处修改，当前改动没有保存。")).padding(.bottom, 8)
        Button(L("Load Them and Drop My Changes", "重新载入并放弃当前改动"), action: load).buttonStyle(PillStyle()).padding(.bottom, 16)
      }
      if let config, let document {
        Section(L("New sessions", "新会话")) {
          if has("default_model") { SettingRow(title: L("Model", "默认模型")) { Field(name: L("Default model", "默认模型"), text: $model, prompt: L("The agent’s choice", "由 Agent 决定"), limit: 300).frame(width: 280) } }
          SettingRow(title: L("Reasoning effort", "推理强度"), about: badEffort ? L("The saved effort is no longer supported. Choose another one.", "已保存的强度不再受支持，请另选一个。") : config.supportedEfforts.isEmpty ? L("The agent names no efforts to choose from.", "Agent 没有给出可选的强度。") : "") {
            let known = config.supportedEfforts
            Choice(value: $effort, options: [("", L("Default", "默认"))] + known.map { ($0, $0) } + (effort.isEmpty || known.contains(effort) ? [] : [(effort, effort + L(" (not supported)", "（不再支持）"))]), width: 280, name: L("Reasoning effort", "推理强度"))
          }
        }
        if has("proxy_url") {
          Section(L("Network", "网络")) {
            SettingRow(title: L("Proxy", "代理")) { Field(name: L("Proxy address", "代理地址"), text: $proxy, prompt: "http://127.0.0.1:7890", mono: true).frame(width: 280) }
            SettingRow(title: L("Without the proxy", "不走代理")) { Field(name: "NO_PROXY", text: $direct, prompt: "localhost,127.0.0.1", mono: true, limit: 1000).frame(width: 280) }
          }
        }
        if has("env") { Section(L("Environment variables", "环境变量"), about: L("One NAME=value per line.", "每行一个 名称=值。")) { Row { TextArea(name: L("Environment variables", "环境变量"), text: $variables) } } }
        Button { showsSource.toggle() } label: { IconLabel(L("Edit as text", "以文本编辑"), showsSource ? "chevron-down" : "chevron-right") }.buttonStyle(.plain).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).padding(.bottom, 10)
        if showsSource { Section("", about: L("May contain: ", "可用字段：") + document.editableKeys.joined(separator: ", ")) { Row { TextArea(name: L("Configuration text", "配置文本"), text: $source).disabled(!document.writable) } } }
        Buttons(save: L("Save", "保存"), ready: !changes.isEmpty && document.writable && !badEffort && !stale, busy: work.busy != nil, cancel: leave, done: save)
      } else if work.busy != nil { ProgressView().controlSize(.small) }
      else if config != nil { Notice(kind: .info, text: L("This account has no settings.", "这个账号没有可用的配置。")) }
      else { Button(L("Try Again", "重试"), action: load).buttonStyle(PillStyle()) }
    } actions: {}
    .onAppear(perform: load)
  }

  private func load() { work.run("load") { show(try await $0.config(of: account.id)); return nil } }
  private func show(_ next: AccountConfig) {
    config = next; stale = false
    model = next.defaultModel ?? ""; effort = next.defaultEffort ?? ""; proxy = next.proxyUrl ?? ""; direct = next.noProxy ?? ""
    variables = EnvironmentText.text(next.env ?? [:]); source = next.documents.first?.content ?? ""
  }
  private func save() {
    guard let document else { return }
    do { _ = try EnvironmentText.parse(variables) } catch { work.error = describe(error); return }
    let changes = changes
    work.run("save") { client in
      do { show(try await client.setConfig(of: account.id, document, changes)) } catch let error as FeatureError where error.code == "conflict" {
        stale = true
        return nil
      }
      return L("Saved for new sessions", "已保存，对新会话生效")
    }
  }
  private func leave() {
    if changes.isEmpty { return close() }
    app.confirm(L("Discard your changes?", "放弃未保存的修改？"), L("The saved settings stay as they are.", "已保存的配置不会改变。"), L("Discard", "放弃修改")) { close() }
  }
}

struct TextArea: View {
  let name: String
  @Binding var text: String
  var height: CGFloat = 96
  var body: some View {
    TextEditor(text: $text).font(.system(size: 12, design: .monospaced)).scrollContentBackground(.hidden).autocorrectionDisabled().padding(6).frame(height: height)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(Theme.content).opacity(0.7)))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(Theme.borderStrong))).accessibilityLabel(name)
      .onChange(of: text) { if text.count > 16384 { text = String(text.prefix(16384)) } }
  }
}

/// The service gives its reasons in Chinese.
private func said(_ reason: String) -> String {
  guard !Language.chinese, reason.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) else { return reason }
  return "The limits could not be read. Check that the agent is signed in, then refresh."
}
