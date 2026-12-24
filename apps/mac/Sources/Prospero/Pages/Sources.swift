import ProsperoKit
import SwiftUI

/// Model sources: addresses and keys of providers, and the models used there.
struct SourcesPage: View {
  let window: WindowModel
  private var app: AppModel { window.app }
  private var providers: Providers { app.providers }
  private enum Place: Equatable { case list, new, source(String), migrate, profile(String) }
  @State private var place = Place.list
  @State private var work: Work
  @State private var query = ""
  init(window: WindowModel) { self.window = window; _work = State(initialValue: Work(window.app)) }

  private var legacy: [Account] { providers.accounts?.filter(\.isLegacyProfile) ?? [] }

  var body: some View {
    Group {
      switch place {
      case .list: list
      case .new: ConnectionForm(app: app, source: nil, back: title) { id in place = id.map(Place.source) ?? .list }
      case .source(let id):
        if let source = providers.sources?.first(where: { $0.id == id }) { SourceDetail(window: window, source: source) { place = .list } } else { list }
      case .migrate: MigrationPage(app: app) { place = .list }
      case .profile(let id):
        if let account = legacy.first(where: { $0.id == id }) { ProfileForm(app: app, account: account) { place = .list } } else { list }
      }
    }
    .task(id: app.store.link) { await providers.readSources(); await providers.readAccounts() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await providers.readSources() } }
  }
  private var title: String { L("Model Sources", "模型源") }
  private func reload() { work.run("refresh") { _ in await providers.readSources(); await providers.readAccounts(); return nil } }

  private var list: some View {
    VStack(alignment: .leading, spacing: 0) {
      PageHeader(title: title, about: L("Providers you call through an API with your own key, paid by use.", "用自己的 API Key 调用的服务商，按量计费。")) {
        PlainIcon(icon: "refresh-cw", name: L("Refresh model sources", "刷新模型源"), action: reload).disabled(work.busy != nil)
        if providers.sources?.isEmpty == false { Button { place = .new } label: { IconLabel(L("Add Source", "添加模型源"), "plus") }.buttonStyle(PillStyle(prominent: true)).disabled(app.store.link != .online) }
      }
      Outcome(work: work, elsewhere: legacy.map(\.id))
      if app.store.link != .online { Notice(kind: .warning, text: L("The background service is offline.", "后台服务离线。")).padding(.bottom, 16) }
      if let problem = providers.problem { Notice(kind: .error, text: problem, retry: reload).padding(.bottom, 16) }
      if let sources = providers.sources {
        if sources.isEmpty {
          Empty(icon: "boxes", title: L("No model sources yet", "还没有模型源"), about: L("Enter an address and a key once, then choose the models you want.", "填一次地址和密钥，再选择要用的模型。")) {
            Button { place = .new } label: { IconLabel(L("Add Source", "添加模型源"), "plus") }.buttonStyle(PillStyle(prominent: true)).padding(.top, 6)
          }.padding(.bottom, 24)
        } else {
          let found = sources.filter { source in query.isEmpty || ([source.name] + source.endpoints.map(\.baseUrl)).contains { $0.localizedCaseInsensitiveContains(query) } }
          if sources.count > 6 { Field(name: L("Search model sources", "搜索模型源"), text: $query, prompt: L("Search model sources", "搜索模型源"), limit: 200, clears: true).padding(.bottom, 10) }
          Section {
            if found.isEmpty { Row { Text(L("No matching sources", "没有匹配的模型源")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) } }
            ForEach(found) { source in SourceRow(source: source) { place = .source(source.id) } }
          }
        }
      } else if providers.problem == nil, app.store.link == .online {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L("Reading the model sources…", "正在读取模型源…")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) }.padding(.vertical, 20)
      }
      if !legacy.isEmpty {
        Section(title: L("Older API profiles", "旧版 API 配置"), about: L("Made before there were model sources. Turning them into sources keeps their sessions.", "在有模型源之前创建的单独配置。整理后，原有会话不受影响。")) {
          ForEach(legacy) { profile($0) }
        } actions: { Button(L("Turn into Sources…", "整理为模型源…")) { place = .migrate }.buttonStyle(PillStyle(small: true)) }
      }
    }
  }

  private func profile(_ account: Account) -> some View {
    let busy = (account.activeSessions ?? 0) > 0
    return Row {
      VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 3) {
          Text(account.name).font(.ui(size: 13, weight: .medium)).lineLimit(1)
          Text([account.apiProfile?.model, account.apiProfile.map { host($0.baseUrl) }, state(account)].compactMap { $0 }.joined(separator: " · ")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1).truncationMode(.middle)
        }
        Spacer(minLength: 0)
        if work.busy == account.id { ProgressView().controlSize(.small) }
        MoreMenu(name: L("More for ", "更多操作：") + account.name) {
          Button(L("Test the Connection", "测试连接")) { test(account, engine: false) }
          Button(L("Test with the Agent", "用 Agent 测试")) { test(account, engine: true) }
          Text(L("Tests send small requests that may cost credits.", "测试会发送少量真实请求，可能产生费用。"))
          Divider()
          Button(L("Edit…", "编辑…")) { place = .profile(account.id) }
          Button(L("Delete…", "删除…"), role: .destructive) {
            app.confirm(L("Delete “\(account.name)”?", "删除“\(account.name)”？"), L("Its key is removed from this Mac.", "会从这台电脑移除它的密钥。"), L("Delete Profile", "删除配置")) {
              work.run(account.id) { try await $0.deleteAccount(account.id); await providers.readAccounts(); return L("Deleted “\(account.name)”", "已删除“\(account.name)”") }
            }
          }.disabled(busy)
        }.disabled(work.busy != nil || app.store.link != .online)
      }
      if let test = account.apiValidation { outcome(L("Connection", "连接"), test, ["runtime", "streaming", "tools"]) }
      if let test = account.apiEngineValidation { outcome("Agent", test, ["runtime", "configuration", "streaming", "tools"]) }
      RowError(work: work, name: account.id)
      }
    }
  }
  /// What a test tried, and when.
  private func outcome(_ name: String, _ test: Account.Validation, _ parts: [String]) -> some View {
    let names = ["runtime": L("agent", "运行环境"), "configuration": L("configuration", "配置加载"), "streaming": L("streaming", "流式响应"), "tools": L("tools", "工具调用")]
    let checks = parts.map { part in (names[part] ?? part) + " " + (test.checks?[part] == "passed" ? "✓" : test.checks?[part] == "failed" ? "✗" : L("not tested", "未测试")) }.joined(separator: " · ")
    let when = Date(timeIntervalSince1970: Double(test.checkedAt) / 1000).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: L("en", "zh-Hans"))))
    let about = [[test.engine, test.cliVersion].compactMap { $0 }.joined(separator: " "), when, test.detail].filter { !$0.isEmpty }.joined(separator: " · ")
    return VStack(alignment: .leading, spacing: 2) {
      Text(name + (test.passed ? L(" passed: ", "通过：") : L(" failed: ", "未通过：")) + checks).foregroundStyle(Color(test.passed ? Theme.text : Theme.red))
      Text(about).foregroundStyle(Color(Theme.muted)).lineLimit(3).textSelection(.enabled)
    }.font(.ui(size: 12))
  }
  private func state(_ account: Account) -> String? {
    if account.status == "signed_out" { return L("no key", "缺少密钥") }
    if account.status == "unavailable" { return L("agent not installed", "Agent 未安装") }
    guard let last = [account.apiValidation, account.apiEngineValidation].compactMap({ $0 }).max(by: { $0.checkedAt < $1.checkedAt }) else { return L("not tested", "未测试") }
    return last.passed ? L("test passed", "测试通过") : L("test failed", "测试未通过")
  }
  private func test(_ account: Account, engine: Bool) {
    work.run(account.id) { client in
      let result = try await client.test(profile: account.id, engine: engine)
      await providers.readAccounts()
      guard let result else { throw FeatureError(code: "", message: L("The test failed.", "测试未通过。")) }
      // The row says what failed.
      if !result.passed { return nil }
      return engine ? L("The agent works with “\(account.name)”", "Agent 可以使用“\(account.name)”") : L("“\(account.name)” answers", "“\(account.name)”连接正常")
    }
  }
}

private func host(_ address: String) -> String { URLComponents(string: address)?.host ?? address }

private struct SourceRow: View {
  let source: ModelSource
  let open: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: open) {
      Row {
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) { Text(source.name).font(.ui(size: 13, weight: .medium)).lineLimit(1); if !source.enabled { Tag(text: L("Off", "已停用")) } }
            Text(Set(source.endpoints.map { host($0.baseUrl) }).sorted().joined(separator: ", ")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1)
          }
          Spacer(minLength: 0)
          Text(L("\((source.routes.count { $0.enabled }).of("model"))", "\(source.routes.count { $0.enabled }) 个模型") + (source.credentials.count > 1 ? L(" · \(source.credentials.count.of("key"))", " · \(source.credentials.count) 个密钥") : "")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted))
          Image(nsImage: Icon.image("chevron-right", 14)).foregroundStyle(Color(Theme.muted))
        }
      }
      .background(Color(hovering ? Theme.hover : .clear)).contentShape(Rectangle())
    }
    .buttonStyle(.plain).onHover { hovering = $0 }.accessibilityLabel(L("Open ", "打开 ") + source.name)
  }
}

// MARK: One source

private struct SourceDetail: View {
  let window: WindowModel
  let source: ModelSource
  let close: () -> Void
  private var app: AppModel { window.app }
  private enum Place: Equatable { case overview, connection, catalog, route(ModelSource.Route?) }
  @State private var place = Place.overview
  @State private var work: Work
  @State private var query = ""
  @State private var shown = 50
  /// The key being written; "" for a new one.
  @State private var editing: String?
  @State private var keyName = ""
  @State private var key = ""
  @State private var showsUses = false
  init(window: WindowModel, source: ModelSource, close: @escaping () -> Void) { self.window = window; self.source = source; self.close = close; _work = State(initialValue: Work(window.app)) }

  var body: some View {
    switch place {
    case .overview: overview
    case .connection: ConnectionForm(app: app, source: source, back: source.name) { _ in place = .overview }
    case .catalog: CatalogPage(app: app, source: source) { place = .overview }
    case .route(let route): RouteForm(app: app, source: source, route: route) { place = .overview }
    }
  }
  private func change(_ action: SourceAction, _ done: String? = nil, _ then: @escaping @MainActor () -> Void = {}) {
    work.run("change") { try await app.providers.change($0, action); then(); return done }
  }

  private var overview: some View {
    SubPage(title: source.name, back: L("Model Sources", "模型源"), about: source.enabled ? "" : L("Off: new sessions cannot use it.", "已停用，新会话不能使用。"), close: close) {
      Outcome(work: work)
      Section(title: L("Connection", "连接")) {
        ForEach(source.endpoints, id: \.protocol) { endpoint in
          SettingRow(title: endpoint.protocol.name) { Text(endpoint.baseUrl).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color(Theme.muted)).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
        }
      } actions: { Button(L("Edit Connection", "编辑连接")) { place = .connection }.buttonStyle(PillStyle(small: true)) }
      keys
      models
      sessions
    } actions: {
      Toggle("", isOn: Binding { source.enabled } set: { change(.update(source, enabled: $0)) }).toggleStyle(Switch(name: L("Use this source", "启用模型源"))).disabled(work.busy != nil)
      MoreMenu(name: L("More for ", "更多操作：") + source.name) {
        Button(L("Delete Source…", "删除模型源…"), role: .destructive) {
          app.confirm(L("Delete “\(source.name)”?", "删除模型源“\(source.name)”？"), L("Its keys and models are removed from this Mac.", "会从这台电脑移除它的密钥和模型。"), L("Delete", "删除")) { change(.delete(source), nil, close) }
        }
      }
    }
  }

  private var keys: some View {
    Section(title: L("Keys", "密钥"), about: L("Saved keys are never shown.", "已保存的密钥不会再显示。")) {
      ForEach(source.credentials) { credential in
        if editing == credential.id { keyForm(credential) } else {
          let uses = source.routes.count { $0.credentialId == credential.id }
          SettingRow(title: credential.name, about: uses == 0 ? L("Not used", "未使用") : L("Used by \(uses.of("model"))", "\(uses) 个模型使用")) {
            HStack(spacing: 2) {
              PlainIcon(icon: "pencil", name: L("Change key ", "修改密钥 ") + credential.name) { keyName = credential.name; key = ""; editing = credential.id }
              PlainIcon(icon: "trash-2", name: L("Remove key ", "移除密钥 ") + credential.name) {
                app.confirm(L("Remove the key “\(credential.name)”?", "移除密钥“\(credential.name)”？"), "", L("Remove", "移除")) { change(.removeKey(source, credential.id)) }
              }.disabled(uses > 0)
            }.disabled(work.busy != nil)
          }
        }
      }
      if editing == "" { keyForm(nil) }
    } actions: { if editing == nil, source.credentials.count < 32 { Button(L("Add Key", "添加密钥")) { keyName = L("Key \(source.credentials.count + 1)", "密钥 \(source.credentials.count + 1)"); key = ""; editing = "" }.buttonStyle(PillStyle(small: true)) } }
  }
  private func keyForm(_ credential: ModelSource.Credential?) -> some View {
    Row {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .top, spacing: 12) {
          Labeled(name: L("Name", "名称")) { Field(name: L("Key name", "密钥名称"), text: $keyName, limit: 80) }.frame(width: 180)
          Labeled(name: "API Key", hint: credential == nil ? "" : L("Leave empty to keep the current one. Open sessions keep the old key.", "留空则保留当前密钥；已打开的会话继续用旧密钥。")) { Field(name: "API Key", text: $key, secret: true, limit: 8192) }
        }
        Buttons(save: L("Save Key", "保存密钥"), ready: !keyName.trimmingCharacters(in: .whitespaces).isEmpty && (credential != nil || !key.isEmpty), busy: work.busy != nil) {
          if key.isEmpty, credential == nil || keyName == credential?.name { editing = nil } else { app.confirm(L("Discard your changes?", "放弃未保存的修改？"), "", L("Discard", "放弃修改")) { editing = nil; key = "" } }
        } done: {
          let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
          change(.setKey(source, id: credential?.id, name: keyName.trimmingCharacters(in: .whitespaces), key: secret.isEmpty ? nil : secret), L("Key saved", "密钥已保存")) { editing = nil; key = "" }
        }
      }
    }
  }

  private var models: some View {
    let found = source.routes.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.model.localizedCaseInsensitiveContains(query) }
    return VStack(alignment: .leading, spacing: 0) {
      if source.routes.count > 8 { Field(name: L("Search models", "搜索模型"), text: $query, prompt: L("Search models", "搜索模型"), limit: 200, clears: true).padding(.bottom, 10) }
      Section(title: L("Models", "模型")) {
        if found.isEmpty { Row { Text(source.routes.isEmpty ? L("No models yet. Read the provider’s list, or add one by hand.", "还没有模型。可以读取服务商的列表，或手动添加。") : L("No matching models", "没有匹配的模型")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) } }
        ForEach(found.prefix(shown), id: \.id) { row($0) }
        if found.count > shown { Row { Button(L("Show \(min(50, found.count - shown)) more", "再显示 \(min(50, found.count - shown)) 个")) { shown += 50 }.buttonStyle(PillStyle(small: true)).frame(maxWidth: .infinity) } }
      } actions: {
        HStack(spacing: 6) {
          Button(L("Add by Hand", "手动添加")) { place = .route(nil) }.buttonStyle(PillStyle(small: true))
          Button(L("Choose from the List", "从列表选择")) { place = .catalog }.buttonStyle(PillStyle(prominent: true, small: true))
        }.disabled(source.credentials.isEmpty || source.routes.count >= 500)
      }
    }
  }
  private func row(_ route: ModelSource.Route) -> some View {
    Row {
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(route.name).font(.ui(size: 13, weight: .medium)).lineLimit(1).foregroundStyle(Color(route.enabled ? Theme.text : Theme.muted))
            if route.id == source.defaultRouteId { Tag(text: L("Default", "默认")) }
            if route.modelCapabilities?.tools == false { Tag(text: L("No tools", "不支持工具"), color: Theme.yellow) }
          }
          Text([route.model == route.name ? nil : route.model, route.protocol.name, source.credentials.count > 1 ? source.credentials.first { $0.id == route.credentialId }?.name : nil].compactMap { $0 }.joined(separator: " · "))
            .font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1).truncationMode(.middle)
        }
        Spacer(minLength: 0)
        Toggle("", isOn: Binding { route.enabled } set: { var next = route; next.enabled = $0; change(.setRoutes(source, [next])) }).toggleStyle(Switch(name: L("Use ", "启用 ") + route.name))
        MoreMenu(name: L("More for ", "更多操作：") + route.name) {
          if source.enabled, route.works, let id = route.id { Button(L("New Session with It…", "用它新建会话…")) { app.front?.newSession(in: nil, source: SourceChoice(sourceId: source.id, routeId: id)) } }
          if let id = route.id, id != source.defaultRouteId { Button(L("Use as Default", "设为默认")) { change(.update(source, defaultRoute: id)) } }
          Button(L("Edit…", "编辑…")) { place = .route(route) }
          Divider()
          Button(L("Remove…", "移除…"), role: .destructive) {
            guard let id = route.id else { return }
            app.confirm(L("Remove “\(route.name)”?", "移除模型“\(route.name)”？"), "", L("Remove", "移除")) { change(.removeRoute(source, id)) }
          }
        }
      }.disabled(work.busy != nil)
    }
  }

  @ViewBuilder private var sessions: some View {
    let bound = app.providers.accounts?.filter { $0.modelSource?.sourceId == source.id } ?? [], old = bound.filter { $0.modelSource?.legacy == true }
    if !bound.isEmpty {
      Button { showsUses.toggle() } label: { IconLabel(L("Connections of sessions (\(bound.count))", "会话使用的连接（\(bound.count)）"), showsUses ? "chevron-down" : "chevron-right") }
        .buttonStyle(.plain).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).padding(.bottom, 12)
      if showsUses {
        Section(about: L("A session keeps the connection it was started with.", "会话会一直使用创建时的连接。")) {
          ForEach(bound) { account in
            let uses = account.modelSource
            SettingRow(title: uses?.routeName ?? account.name, about: account.runs) {
              Text("v\(uses?.revision ?? 0) · " + (uses?.current == true ? L("current", "当前版本") : L("earlier version", "历史版本"))).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted))
            }
          }
        }
      }
    }
    if !old.isEmpty {
      Section(L("From older profiles", "来自旧版配置")) {
        SettingRow(title: L("Made from \(old.count.of("older profile"))", "由 \(old.count) 个旧版配置整理而来"), about: old.map(\.name).joined(separator: ", ")) {
          Button(L("Undo…", "恢复…")) {
            app.confirm(L("Make them separate profiles again?", "恢复为独立配置？"), old.map(\.name).joined(separator: ", "), L("Restore", "恢复")) {
              work.run("restore") { client in try await app.providers.change(client, .restore(old.map(\.id))); await app.providers.readAccounts(); return L("Restored", "已恢复为独立配置") }
            }
          }.buttonStyle(PillStyle(small: true)).disabled(work.busy != nil)
        }
      }
    }
  }
}

// MARK: Forms

/// Name and addresses; for a new source also its key and models.
private struct ConnectionForm: View {
  let app: AppModel
  let source: ModelSource?
  let back: String
  /// With the id of what was saved, if anything was.
  let close: (String?) -> Void
  private struct Draft: Identifiable, Equatable {
    let id = UUID()
    var kind: APIProtocol
    var address: String, headers = "", showsHeaders = false
    static func == (a: Draft, b: Draft) -> Bool { a.kind == b.kind && a.address == b.address && a.headers == b.headers }
  }
  @State private var work: Work
  @State private var name: String
  @State private var drafts: [Draft]
  @State private var key = ""
  @State private var found: [Offer]?
  @State private var chosen: Set<Offer.ID> = []
  /// Typed in, for what no list has.
  @State private var added: [Offer] = []
  @State private var typed = ""
  @State private var typedKind: APIProtocol?
  @State private var operation = UUID().uuidString
  private let before: [Draft]
  init(app: AppModel, source: ModelSource?, back: String, close: @escaping (String?) -> Void) {
    self.app = app; self.source = source; self.back = back; self.close = close
    before = source?.endpoints.map { Draft(kind: $0.protocol, address: $0.baseUrl, headers: ($0.headers ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"), showsHeaders: $0.headers?.isEmpty == false) } ?? [Draft(kind: .anthropic, address: "")]
    _work = State(initialValue: Work(app)); _name = State(initialValue: source?.name ?? ""); _drafts = State(initialValue: before)
  }

  private var changed: Bool { name != source?.name ?? "" || drafts != before || !key.isEmpty || !added.isEmpty }
  private var reachable: Bool { drafts.allSatisfy { ModelSource.Endpoint.accepts($0.address) } }
  private var ready: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && reachable && (source == nil ? !key.isEmpty : changed) }

  var body: some View {
    SubPage(title: source == nil ? L("Add Source", "添加模型源") : L("Edit Connection", "编辑连接"), back: back, about: source == nil ? "" : L("Open sessions keep the old connection.", "已打开的会话继续使用原来的连接。"), close: leave) {
      Outcome(work: work)
      Section {
        SettingRow(title: L("Name", "名称")) { Field(name: L("Source name", "模型源名称"), text: $name, prompt: L("For example, OpenRouter", "例如 OpenRouter"), limit: 80).frame(width: 340) }
        ForEach($drafts) { $draft in endpoint($draft) }
        if source == nil { SettingRow(title: "API Key") { Field(name: "API Key", text: $key, secret: true, limit: 8192).frame(width: 340) } }
      }
      if drafts.count < 3 {
        Button { let free = APIProtocol.allCases.first { kind in !drafts.contains { $0.kind == kind } } ?? .chat; drafts.append(Draft(kind: free, address: drafts.last?.address ?? "")) } label: { IconLabel(L("Add another protocol", "添加另一种协议"), "plus") }
          .buttonStyle(.plain).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).padding(.top, -12).padding(.bottom, 24)
      }
      if source == nil { discovery }
      Buttons(save: source == nil ? L("Add", "添加") : L("Save", "保存"), ready: ready, busy: work.busy == "save", byReturn: source != nil, cancel: leave, done: save)
    } actions: {}
    .onChange(of: drafts) { added.removeAll { offer in !drafts.contains { $0.kind == offer.kind } }; forget() }
    .onChange(of: key) { forget() }
  }

  @ViewBuilder private func endpoint(_ draft: Binding<Draft>) -> some View {
    let kind = draft.wrappedValue.kind, used = source?.routes.contains { $0.protocol == kind } == true, wrong = !draft.wrappedValue.address.isEmpty && !ModelSource.Endpoint.accepts(draft.wrappedValue.address)
    SettingRow(title: L("Protocol", "协议"), about: used ? L("In use by its models", "已有模型使用") : "") {
      HStack(spacing: 8) {
        Choice(value: draft.kind, options: APIProtocol.allCases.filter { kind in kind == draft.wrappedValue.kind || !drafts.contains { $0.kind == kind } }.map { ($0, $0.name) }, width: drafts.count > 1 && !used ? 304 : 340, name: L("Protocol", "协议")).disabled(used)
        if drafts.count > 1, !used { PlainIcon(icon: "x", name: L("Remove ", "移除 ") + kind.name) { drafts.removeAll { $0.id == draft.wrappedValue.id } } }
      }
    }
    Row {
      VStack(alignment: .trailing, spacing: 8) {
        HStack {
          Text(L("Address", "地址")).font(.ui(size: 13))
          Spacer()
          Field(name: L("Address for ", "地址 ") + kind.name, text: draft.address, prompt: kind.address, mono: true, invalid: wrong).frame(width: 340)
        }
        if wrong { Text(L("Enter a complete http(s) address without a name or password.", "请输入完整的 http(s) 地址，不要包含账号或密码。")).font(.ui(size: 12)).foregroundStyle(Color(Theme.red)) }
        if draft.wrappedValue.showsHeaders { TextArea(name: L("Headers for ", "请求头 ") + kind.name, text: draft.headers, height: 60).frame(width: 340) }
        else { Button(L("Add request headers", "添加自定义请求头")) { draft.wrappedValue.showsHeaders = true }.buttonStyle(.plain).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)) }
      }
    }
  }

  /// Another address or key has another list; what was typed in stays.
  private func forget() { found = nil; chosen = Set(added.map(\.id)) }
  private var offers: [Offer]? { found == nil && added.isEmpty ? nil : added + (found ?? []).filter { offer in !added.contains { $0.id == offer.id } } }
  private func addTyped() {
    let id = typed.trimmingCharacters(in: .whitespaces), kind = typedKind.flatMap { kind in drafts.contains { $0.kind == kind } ? kind : nil } ?? drafts[0].kind, offer = Offer(kind: kind, model: CatalogModel(id: id))
    guard !id.isEmpty else { return }
    if offers?.contains(where: { $0.id == offer.id }) != true { added.append(offer) }
    chosen.insert(offer.id)
    typed = ""
  }

  @ViewBuilder private var discovery: some View {
    Section(title: L("Models", "模型"), about: offers == nil ? L("Optional. You can also add models later.", "可选，也可以之后再添加模型。") : "") {
      if let offers { OfferList(offers: offers, chosen: $chosen, taken: [], limit: 500) }
      if found == nil {
        Row {
          HStack(spacing: 10) {
            Button(L("Connect and Read Models", "连接并读取模型"), action: load).buttonStyle(PillStyle()).disabled(!reachable || key.isEmpty || work.busy != nil)
            if work.busy == "load" { ProgressView().controlSize(.small) }
          }
        }
      }
      Row {
        HStack(spacing: 8) {
          Field(name: L("Add a model by its ID", "输入模型 ID 添加"), text: $typed, prompt: L("Or type a model ID", "或输入模型 ID"), mono: true, limit: 300).onSubmit(addTyped)
          if drafts.count > 1 { Choice(value: Binding { typedKind ?? drafts[0].kind } set: { typedKind = $0 }, options: drafts.map { ($0.kind, $0.kind.name) }, width: 190, name: L("Protocol of the model", "模型的协议")) }
          Button(L("Add Model", "添加模型"), action: addTyped).buttonStyle(PillStyle()).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
        }
      }
    } actions: {}
  }

  private func endpoints() throws -> [ModelSource.Endpoint] {
    try drafts.map { draft in
      var headers: [String: String] = [:]
      for line in draft.headers.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
        let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, !parts[0].isEmpty, !headers.keys.contains(where: { $0.caseInsensitiveCompare(parts[0]) == .orderedSame }) else {
          throw FeatureError(code: "", message: L("Write each header once, as Name: value.", "请求头每行一个，格式为 名称: 值，且不能重复。"))
        }
        headers[parts[0]] = parts[1]
      }
      return .init(protocol: draft.kind, baseUrl: draft.address, headers: headers.isEmpty ? nil : headers)
    }
  }
  private func load() {
    let state = (drafts, key)
    work.run("load") { client in
      let offers = try await Offer.read(endpoints()) { try await client.models(at: $0, key: state.1.trimmingCharacters(in: .whitespacesAndNewlines)) }
      if state.0 == drafts, state.1 == key { found = offers }
      return nil
    }
  }
  private func save() {
    work.run("save") { client in
      let endpoints = try endpoints(), name = name.trimmingCharacters(in: .whitespaces), providers = app.providers
      if let source {
        try await providers.change(client, .update(source, name: name, endpoints: endpoints))
        close(source.id)
        return nil
      }
      let known = Set(providers.sources?.map(\.id) ?? []), routes = (offers ?? []).filter { chosen.contains($0.id) }.map { ModelSource.Route($0.model, protocol: $0.kind, credentialId: nil) }
      let result = try await providers.change(client, .create(operation: operation, name: name, endpoints: endpoints, keyName: L("Default", "默认密钥"), key: key.trimmingCharacters(in: .whitespacesAndNewlines), routes: Array(routes.prefix(100))))
      let made = result.sources?.first { !known.contains($0.id) }
      // One request takes at most a hundred.
      if let made, routes.count > 100, let key = made.credentials.first?.id { try await providers.change(client, .setRoutes(made, routes.dropFirst(100).map { var route = $0; route.credentialId = key; return route })) }
      close(made?.id)
      return nil
    }
  }
  private func leave() {
    if !changed { return close(source?.id) }
    app.confirm(L("Discard your changes?", "放弃未保存的修改？"), "", L("Discard", "放弃修改")) { close(source?.id) }
  }
}

/// A model the provider has.
private struct Offer: Identifiable, Hashable {
  struct ID: Hashable { var kind: APIProtocol; var model: String }
  var kind: APIProtocol
  var model: CatalogModel
  var id: ID { ID(kind: kind, model: model.id) }

  /// From each address. Those that fail are an error only if all do.
  @MainActor static func read(_ endpoints: [ModelSource.Endpoint], _ request: (ModelSource.Endpoint) async throws -> [CatalogModel]) async throws -> [Offer] {
    var offers: [Offer] = [], failure: (any Error)?, seen: Set<ID> = []
    for endpoint in endpoints {
      do { offers += try await request(endpoint).map { Offer(kind: endpoint.protocol, model: $0) }.filter { seen.insert($0.id).inserted } } catch { failure = failure ?? error }
    }
    if offers.isEmpty { throw failure ?? FeatureError(code: "empty_catalog", message: "") }
    return offers
  }
}

private struct OfferList: View {
  let offers: [Offer]
  @Binding var chosen: Set<Offer.ID>
  let taken: Set<Offer.ID>
  let limit: Int
  @State private var query = ""
  @State private var shown = 100
  private static func short(_ tokens: Int64) -> String { tokens >= 1_000_000 ? "\(tokens / 1_000_000)M" : tokens >= 1000 ? "\(tokens / 1000)K" : "\(tokens)" }
  var body: some View {
    let found = offers.filter { $0.model.matches(query) }, free = found.filter { !taken.contains($0.id) }.map(\.id), all = !free.isEmpty && free.allSatisfy(chosen.contains)
    Row {
      HStack(spacing: 10) {
        Field(name: L("Search the list", "搜索列表"), text: $query, prompt: L("Search \(offers.count.of("model"))", "搜索 \(offers.count) 个模型"), limit: 200, clears: true)
        Text(L("\(chosen.count) chosen", "已选 \(chosen.count) 个")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).fixedSize()
        Button(all ? L("Choose None", "全不选") : L("Choose All", "全选")) { if all { chosen.subtract(free) } else { for id in free where chosen.count < limit { chosen.insert(id) } } }.buttonStyle(PillStyle(small: true)).disabled(free.isEmpty)
      }
    }
    if chosen.count >= limit { Row { Text(L("A source holds at most 500 models. Search for the ones you need.", "一个模型源最多 500 个模型，请搜索后只选需要的。")).font(.ui(size: 12)).foregroundStyle(Color(Theme.yellow)) } }
    if offers.contains(where: { $0.model.losesLimits(for: $0.kind) }) { Row { Text(L("Some models name only one token limit. Chat Completions needs both, so it is left out for them.", "部分模型只给出一个 Token 上限；Chat Completions 需要两个，因此这些模型不记录上限。")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)) } }
    if found.isEmpty { Row { Text(L("No matching models", "没有匹配的模型")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) } }
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(found.prefix(shown)) { offer in
          let has = taken.contains(offer.id)
          Row {
            HStack(spacing: 8) {
              Toggle(isOn: Binding { has || chosen.contains(offer.id) } set: { if !$0 { chosen.remove(offer.id) } else if chosen.count < limit { chosen.insert(offer.id) } }) {
                VStack(alignment: .leading, spacing: 2) {
                  Text(offer.model.name).font(.ui(size: 13)).lineLimit(1)
                  if offer.model.name != offer.model.id { Text(offer.model.id).font(.ui(size: 11)).foregroundStyle(Color(Theme.muted)).lineLimit(1) }
                }.padding(.leading, 4)
              }.toggleStyle(.checkbox).disabled(has).accessibilityLabel(offer.model.id)
              Spacer(minLength: 0)
              if let can = offer.model.modelCapabilities, can.contextWindow != nil || can.maxOutputTokens != nil {
                Tag(text: [can.contextWindow, can.maxOutputTokens].map { $0.map(Self.short) ?? "?" }.joined(separator: " / ")).help(L("Context window / longest answer, in tokens", "上下文窗口 / 最大输出（Token）"))
              }
              if Set(offers.map(\.kind)).count > 1 { Tag(text: offer.kind.name) }
            }
          }
        }
        if found.count > shown { Row { Button(L("Show more", "显示更多")) { shown += 100 }.buttonStyle(PillStyle(small: true)).frame(maxWidth: .infinity) } }
      }
    }.frame(height: min(320, CGFloat(found.count) * 46 + 1))
  }
}

private struct CatalogPage: View {
  let app: AppModel
  let source: ModelSource
  let close: () -> Void
  @State private var work: Work
  @State private var key: String
  @State private var found: [Offer]?
  @State private var chosen: Set<Offer.ID> = []
  init(app: AppModel, source: ModelSource, close: @escaping () -> Void) { self.app = app; self.source = source; self.close = close; _work = State(initialValue: Work(app)); _key = State(initialValue: source.credentials.first?.id ?? "") }
  private var taken: Set<Offer.ID> { Set(source.routes.filter { $0.enabled && $0.credentialId == key }.map { Offer.ID(kind: $0.protocol, model: $0.model) }) }
  var body: some View {
    SubPage(title: L("Choose Models", "选择模型"), back: source.name, close: close) {
      Outcome(work: work)
      if source.credentials.count > 1 { Section { SettingRow(title: L("Key", "密钥")) { Choice(value: $key, options: source.credentials.map { ($0.id, $0.name) }, width: 240, name: L("Key for the list", "读取用的密钥")).disabled(work.busy != nil) } } }
      if let found {
        Section { OfferList(offers: found, chosen: $chosen, taken: taken, limit: max(0, 500 - source.routes.count)) }
        Buttons(save: L(chosen.count == 1 ? "Add 1 Model" : "Add \(chosen.count) Models", "添加 \(chosen.count) 个模型"), ready: !chosen.isEmpty, busy: work.busy != nil, byReturn: false, cancel: close) {
          let key = key, routes = found.filter { chosen.contains($0.id) }.map { offer in
            // One that was turned off keeps what was set for it.
            if var old = source.routes.first(where: { $0.credentialId == key && $0.protocol == offer.kind && $0.model == offer.model.id }) { old.enabled = true; return old }
            return ModelSource.Route(offer.model, protocol: offer.kind, credentialId: key)
          }
          work.run("save") { try await app.providers.change($0, .setRoutes(source, routes)); close(); return nil }
        }
      } else if work.busy != nil {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L("Reading the provider’s list…", "正在读取服务商的模型列表…")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) }
      } else { Button(L("Try Again", "重试"), action: load).buttonStyle(PillStyle()) }
    } actions: {}
    .onAppear(perform: load).onChange(of: key) { load() }
  }
  private func load() {
    found = nil; chosen = []
    work.run("load") { client in found = try await Offer.read(source.endpoints) { try await client.sources(.models(source, $0.protocol, key: key)).models ?? [] }; return nil }
  }
}

private struct RouteForm: View {
  let app: AppModel
  let source: ModelSource
  let route: ModelSource.Route?
  let close: () -> Void
  @State private var work: Work
  @State private var name: String
  @State private var model: String
  @State private var key: String
  @State private var context: String
  @State private var output: String
  @State private var effort: String
  @State private var kind: APIProtocol
  @State private var can: ModelCapabilities
  init(app: AppModel, source: ModelSource, route: ModelSource.Route?, close: @escaping () -> Void) {
    self.app = app; self.source = source; self.route = route; self.close = close
    let can = route?.modelCapabilities ?? ModelCapabilities()
    _work = State(initialValue: Work(app)); _can = State(initialValue: can); _kind = State(initialValue: route?.protocol ?? source.endpoints.first?.protocol ?? .anthropic)
    _name = State(initialValue: route?.name ?? ""); _model = State(initialValue: route?.model ?? ""); _key = State(initialValue: route?.credentialId ?? source.credentials.first?.id ?? "")
    _context = State(initialValue: can.contextWindow.map(String.init) ?? ""); _output = State(initialValue: can.maxOutputTokens.map(String.init) ?? ""); _effort = State(initialValue: route?.defaultEffort ?? "")
  }
  var body: some View {
    SubPage(title: route == nil ? L("Add Model", "添加模型") : L("Edit Model", "编辑模型"), back: source.name, close: close) {
      Outcome(work: work)
      Section {
        SettingRow(title: L("Model ID", "模型 ID"), about: L("As the provider writes it", "与服务商文档一致")) { Field(name: L("Model ID", "模型 ID"), text: $model, mono: true, limit: 300).frame(width: 320) }
        SettingRow(title: L("Name", "显示名称")) { Field(name: L("Model name", "模型名称"), text: $name, prompt: model, limit: 80).frame(width: 320) }
        if source.endpoints.count > 1 { SettingRow(title: L("Protocol", "协议")) { Choice(value: $kind, options: source.endpoints.map { ($0.protocol, $0.protocol.name) }, width: 320, name: L("Protocol", "协议")) } }
        if source.credentials.count > 1 { SettingRow(title: L("Key", "密钥")) { Choice(value: $key, options: source.credentials.map { ($0.id, $0.name) }, width: 320, name: L("Key", "密钥")) } }
      }
      Section(L("What it can do", "模型能力"), about: L("Optional. Leave what you do not know.", "可选，不确定的保持“未知”。")) {
        Abilities(can: $can, context: $context, output: $output, kind: kind)
        if can.reasoning != false, !kind.efforts.isEmpty {
          if let levels = can.supportedEfforts { SettingRow(title: L("Default effort", "默认推理强度")) { Choice(value: $effort, options: [("", L("Not set", "不指定"))] + levels.map { ($0, $0) }, width: 140, name: L("Default effort", "默认推理强度")) } }
        }
      }
      Buttons(save: L("Save Model", "保存模型"), ready: !model.trimmingCharacters(in: .whitespaces).isEmpty, busy: work.busy != nil, cancel: close, done: save)
    } actions: {}
    .onChange(of: kind) { can.supportedEfforts = nil; effort = "" }
    .onChange(of: can.reasoning) { if can.reasoning == false { can.supportedEfforts = nil; effort = "" } }
    .onChange(of: can.supportedEfforts) { if can.supportedEfforts?.contains(effort) != true { effort = "" } }
  }
  private func save() {
    work.run("save") { client in
      let can = try Abilities.read(can, context, output, for: kind)
      let model = model.trimmingCharacters(in: .whitespaces), name = name.trimmingCharacters(in: .whitespaces)
      var next = route ?? ModelSource.Route(name: name, model: model, protocol: kind, credentialId: key)
      next.name = name.isEmpty ? String(model.prefix(80)) : name; next.model = model; next.protocol = kind; next.credentialId = key
      next.modelCapabilities = can.isEmpty ? nil : can; next.defaultEffort = effort.isEmpty ? nil : effort
      try await app.providers.change(client, .setRoutes(source, [next]))
      close()
      return nil
    }
  }
}

/// What a model can do, as far as the user knows.
private struct Abilities: View {
  @Binding var can: ModelCapabilities
  @Binding var context: String
  @Binding var output: String
  let kind: APIProtocol
  var body: some View {
      SettingRow(title: L("Context window", "上下文窗口")) { Field(name: L("Context window", "上下文窗口"), text: $context, prompt: "Tokens", limit: 9).frame(width: 140) }
      SettingRow(title: L("Longest answer", "最大输出")) { Field(name: L("Longest answer", "最大输出"), text: $output, prompt: "Tokens", limit: 9).frame(width: 140) }
      ability(L("Tools", "工具调用"), $can.tools, about: can.tools == false ? L("Agents need tools, so no session can use it.", "Agent 需要工具调用，此模型将无法用于会话。") : "")
      ability(L("Images", "图片输入"), $can.vision)
      ability(L("Reasoning", "推理"), $can.reasoning)
      if can.reasoning != false, !kind.efforts.isEmpty {
        SettingRow(title: L("Reasoning efforts", "推理强度档位")) {
          HStack(spacing: 4) { ForEach(kind.efforts, id: \.self) { level in
            let on = can.supportedEfforts?.contains(level) == true
            Button(level) { let next = kind.efforts.filter { $0 == level ? !on : can.supportedEfforts?.contains($0) == true }; can.supportedEfforts = next.isEmpty ? nil : next }
              .buttonStyle(PillStyle(prominent: on, small: true)).accessibilityAddTraits(on ? .isSelected : [])
          } }
        }
      }
  }
  private func ability(_ name: String, _ value: Binding<Bool?>, about: String = "") -> some View {
    SettingRow(title: name, about: about) { Choice(value: value, options: [(nil, L("Unknown", "未知")), (true, L("Yes", "支持")), (false, L("No", "不支持"))], width: 140, name: name) }
  }
  static func read(_ can: ModelCapabilities, _ context: String, _ output: String, for kind: APIProtocol) throws -> ModelCapabilities {
    func tokens(_ text: String) throws -> Int64? {
      let text = text.trimmingCharacters(in: .whitespaces)
      if text.isEmpty { return nil }
      guard let value = Int64(text) else { throw ModelCapabilities.Problem.tokens }
      return value
    }
    var can = can
    can.contextWindow = try tokens(context); can.maxOutputTokens = try tokens(output)
    try can.check(for: kind)
    return can
  }
}

// MARK: Older profiles

private struct ProfileForm: View {
  let app: AppModel
  let account: Account
  let close: () -> Void
  @State private var work: Work
  @State private var name: String
  @State private var address: String
  @State private var model: String
  @State private var key = ""
  @State private var kind: APIProtocol
  @State private var can: ModelCapabilities
  @State private var context: String
  @State private var output: String
  @State private var models: [CatalogModel]?
  init(app: AppModel, account: Account, close: @escaping () -> Void) {
    self.app = app; self.account = account; self.close = close
    let can = account.apiProfile?.modelCapabilities ?? ModelCapabilities()
    _kind = State(initialValue: Self.kind(of: account)); _can = State(initialValue: can)
    _context = State(initialValue: can.contextWindow.map(String.init) ?? ""); _output = State(initialValue: can.maxOutputTokens.map(String.init) ?? "")
    _work = State(initialValue: Work(app)); _name = State(initialValue: account.name); _address = State(initialValue: account.apiProfile?.baseUrl ?? ""); _model = State(initialValue: account.apiProfile?.model ?? "")
  }
  private static func kind(of account: Account) -> APIProtocol {
    account.apiProfile?.protocol.flatMap(APIProtocol.init) ?? (account.apiProfile?.provider.hasPrefix("anthropic") == true ? .anthropic : account.agent.rawValue == "codex" ? .responses : .chat)
  }
  private var kinds: [APIProtocol] { APIProtocol.allCases.filter { $0 == Self.kind(of: account) || $0.agents("structured").contains(account.agent.rawValue) } }
  /// With the key typed here, else the saved one, which only goes to the saved address.
  private func readModels() {
    let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
    work.run("models") { client in
      models = try await secret.isEmpty ? client.models(of: account.id) : client.models(at: .init(protocol: kind, baseUrl: address), key: secret)
      return nil
    }
  }
  var body: some View {
    let locked = (account.activeSessions ?? 0) > 0
    SubPage(title: account.name, back: L("Model Sources", "模型源"), about: locked ? L("Only the name can be changed while a session uses it.", "有会话在使用，目前只能改名称。") : "", close: close) {
      Outcome(work: work)
      Section {
        SettingRow(title: L("Name", "名称")) { Field(name: L("Profile name", "配置名称"), text: $name, limit: 80).frame(width: 340) }
        SettingRow(title: L("Address", "地址")) { Field(name: L("Address", "地址"), text: $address, mono: true).frame(width: 340) }.disabled(locked)
        if kinds.count > 1 { SettingRow(title: L("Protocol", "协议")) { Choice(value: $kind, options: kinds.map { ($0, $0.name) }, width: 340, name: L("Protocol", "协议")) }.disabled(locked) }
        SettingRow(title: L("Model", "模型")) {
          HStack(spacing: 6) {
            Field(name: L("Model", "模型"), text: $model, mono: true, limit: 300)
            if let models {
              Menu { ForEach(models) { found in Button(found.name) { model = found.id; if let known = found.modelCapabilities?.usable(for: kind) { can = known; context = known.contextWindow.map(String.init) ?? ""; output = known.maxOutputTokens.map(String.init) ?? "" } } } }
                label: { IconLabel(L("Choose", "选择"), "chevron-down") }.menuStyle(.button).buttonStyle(PillStyle()).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("Models of the provider", "服务商的模型"))
            } else {
              Button(L("Read Models", "读取模型"), action: readModels).buttonStyle(PillStyle()).disabled(work.busy != nil || key.isEmpty && address != account.apiProfile?.baseUrl)
            }
          }.frame(width: 340)
        }.disabled(locked)
        SettingRow(title: "API Key", about: L("Leave empty to keep it", "留空则不变")) { Field(name: "API Key", text: $key, secret: true, limit: 8192).frame(width: 340) }.disabled(locked)
      }
      Section(L("What it can do", "模型能力"), about: L("Optional. Leave what you do not know.", "可选，不确定的保持“未知”。")) { Abilities(can: $can, context: $context, output: $output, kind: kind) }.disabled(locked)
      Buttons(save: L("Save", "保存"), ready: !name.trimmingCharacters(in: .whitespaces).isEmpty && ModelSource.Endpoint.accepts(address) && !model.isEmpty, busy: work.busy != nil, cancel: close) {
        work.run("save") { client in
          let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
          let can = try Abilities.read(can, context, output, for: kind), same = can == account.apiProfile?.modelCapabilities ?? ModelCapabilities()
          try await client.configure(profile: account.id, name: name.trimmingCharacters(in: .whitespaces), address: locked ? nil : address.trimmingCharacters(in: .whitespaces), model: locked ? nil : model.trimmingCharacters(in: .whitespaces), key: locked || secret.isEmpty ? nil : secret,
            protocol: locked || kind == Self.kind(of: account) ? nil : kind, capabilities: locked || same ? nil : can.isEmpty ? .null : .from(can))
          await app.providers.readAccounts()
          close()
          return nil
        }
      }
    } actions: {}
    .onChange(of: kind) { can.supportedEfforts = nil; models = nil }
    .onChange(of: can.reasoning) { if can.reasoning == false { can.supportedEfforts = nil } }
    .onChange(of: address) { models = nil }.onChange(of: key) { models = nil }
  }
}

private struct MigrationPage: View {
  let app: AppModel
  let close: () -> Void
  @State private var work: Work
  @State private var groups: [SourceMigration]?
  @State private var skipped = 0
  @State private var names: [String: String] = [:]
  /// Where each group goes; "" for a new source.
  @State private var targets: [String: String] = [:]
  init(app: AppModel, close: @escaping () -> Void) { self.app = app; self.close = close; _work = State(initialValue: Work(app)) }
  var body: some View {
    SubPage(title: L("Turn into Sources", "整理为模型源"), back: L("Model Sources", "模型源"), about: L("Profiles with the same address become one source. It can be undone.", "地址相同的配置会合并为一个模型源，之后可以恢复。"), close: close) {
      Outcome(work: work)
      if skipped > 0 { Notice(kind: .warning, text: L("Left out for want of a key: \(skipped.of("profile")).", "有 \(skipped) 个配置缺少可用密钥，已跳过。")).padding(.bottom, 12) }
      if let groups {
        if groups.isEmpty { Empty(icon: "check", title: L("Nothing left to do", "已全部整理")) }
        ForEach(groups) { group($0) }
      } else if work.busy != nil { ProgressView().controlSize(.small) }
    } actions: {}
    .onAppear { work.run("read") { try await read($0); return nil } }
  }
  private func read(_ client: DaemonClient) async throws {
    let result = try await app.providers.change(client, .migrations)
    groups = result.migrations ?? []; skipped = result.skippedAccounts ?? 0
  }
  /// A source with another address for the same protocol cannot take it.
  private func fits(_ source: ModelSource, _ group: SourceMigration) -> Bool {
    func plain(_ text: String) -> String { var text = text; while text.hasSuffix("/") { text.removeLast() }; return text }
    return source.endpoints.first { $0.protocol == group.protocol }.map { plain($0.baseUrl) == plain(group.baseUrl) } ?? true
  }
  private func group(_ group: SourceMigration) -> some View {
    let name = names[group.id] ?? group.name, target = app.providers.sources?.first { $0.id == targets[group.id] }
    return Section(host(group.baseUrl), about: group.accounts.map(\.name).joined(separator: ", ")) {
      SettingRow(title: L("\(group.accounts.count.of("profile")), \(group.credentialCount.of("key"))", "\(group.accounts.count) 个配置，\(group.credentialCount) 个密钥"), about: group.protocol.name) {
        Choice(value: Binding { targets[group.id] ?? "" } set: { targets[group.id] = $0 }, options: [("", L("New source", "新建模型源"))] + (app.providers.sources ?? []).filter { fits($0, group) }.map { ($0.id, L("Into ", "并入 ") + $0.name) }, width: 220, name: L("Where to", "整理到"))
      }
      if target == nil { SettingRow(title: L("Name", "名称")) { Field(name: L("Name of the new source", "新模型源名称"), text: Binding { name } set: { names[group.id] = $0 }, limit: 80).frame(width: 220) } }
      Row {
        HStack { Spacer(); Button(L("Turn into a Source", "整理")) {
          work.run("migrate") { client in
            try await app.providers.change(client, .migrate(group, name: name.trimmingCharacters(in: .whitespaces), into: target))
            await app.providers.readAccounts()
            try await read(client)
            return L("Done", "已整理")
          }
        }.buttonStyle(PillStyle(prominent: true)).disabled(work.busy != nil || name.trimmingCharacters(in: .whitespaces).isEmpty) }
      }
    }
  }
}
