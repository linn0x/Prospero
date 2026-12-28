import ProsperoKit
import SwiftUI

/// The shared model sources: the ones there are as capsules, and the chosen one's address, keys and models in a card.
struct SourcesPane: View {
  var store: AccountsStore
  @Binding var entry: AccountEntry?
  @Binding var ask: AccountAsk?

  var body: some View {
    let busy = store.busy != nil
    HStack(spacing: Theme.Space.sm) {
      Text("共享模型源 · API 模型源").font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
      Spacer(minLength: 0)
      if !store.legacy.isEmpty, store.hasSources {
        Button { store.previewMigrations() } label: {
          Text("整理旧版 API").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text).fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 7).background(Theme.surface, in: Capsule()).overlay { Capsule().strokeBorder(Theme.border, lineWidth: Theme.hairline) }
        }.buttonStyle(PressFade(to: 0.72)).disabled(busy)
      }
      if store.hasSources {
        Button(action: create) {
          HStack(spacing: 4) {
            Image(systemName: "plus").font(.system(size: 12.5, weight: .medium))
            Text("添加模型源").font(.system(size: 13.5, weight: .bold))
          }
          .foregroundStyle(Theme.bg).fixedSize().padding(.horizontal, 12).padding(.vertical, 7).background(Theme.text, in: Capsule())
        }.buttonStyle(PressFade(to: 0.72)).disabled(busy)
      }
    }

    if !store.hasSources { AccountNote(text: "升级并重启电脑端 Prospero daemon 后即可管理共享 API 模型源。").padding(.top, -4) }

    if let groups = store.migrations, !groups.isEmpty {
      VStack(alignment: .leading, spacing: Theme.Space.sm) {
        Text("整理已有独立 API Profile").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.accent)
        ForEach(groups) { group in
          SourceLine(name: "\(group.name) · \(AccountCard.label(group.protocol))", meta: "\(group.baseUrl) · \(group.accounts.count) 个 Profile") {
            PillButton(label: "归并", disabled: busy) {
              store.source("migrate:\(group.id)", .migrate(group, name: group.name, into: nil), note: "已归并至模型源「\(group.name)」") { _ in store.migrations?.removeAll { $0.id == group.id } }
            }
          }
        }
      }
      .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading).card().padding(.top, -4)
    }

    if store.hasSources, store.sources.isEmpty {
      AccountNote(text: "电脑端暂无已配置的 API 模型源。同一服务地址只需配置一次，即可批量启用多个模型供 Codex、Claude、OpenCode 与 Pi 共享。").padding(.top, -4)
    }

    if !store.sources.isEmpty {
      ScrollView(.horizontal) {
        HStack(spacing: 8) {
          ForEach(store.sources) { source in
            AccountPill(label: "\(source.name) (\(source.routes.filter(\.enabled).count))\(source.enabled ? "" : " · 已停用")", on: store.active?.id == source.id) { store.select(source.id) }
              // The old phone app could not rename or delete a source; held down, the capsule offers both.
              .contextMenu {
                Button("重命名", systemImage: "pencil") { rename(source) }
                Button("删除模型源", systemImage: "trash", role: .destructive) {
                  ask = AccountAsk(title: "删除模型源", message: "删除「\(source.name)」和它保存在电脑上的 Key？已有会话不受影响。", action: "删除") { store.source("delete:\(source.id)", .delete(source)) }
                }
              }
          }
        }.padding(.vertical, 2)
      }.scrollIndicators(.hidden).padding(.top, -4)
      if let source = store.active { SourceCard(store: store, source: source, entry: $entry, ask: $ask).id(source.id).padding(.top, -4) }
    }
  }

  private func create() {
    func begin(_ kind: APIProtocol) {
      // The same for every try, so that a repeated request makes one source.
      let operation = UUID().uuidString.lowercased()
      entry = AccountEntry(steps: [
        .init(title: "新增 \(AccountCard.label(kind)) 模型源", message: "为这个 API 模型源起一个清晰名称（例如 OpenRouter / 公司网关）。", action: "下一步", check: AccountEntry.name),
        .init(title: "模型源 API 地址", message: kind == .anthropic ? "输入 API 根地址，例如 https://api.anthropic.com，不要包含 /v1/messages。" : "输入 API 前缀，例如 https://gateway.example.com/v1。",
          text: kind.address, action: "下一步") { $0.isEmpty ? "请输入内容" : ModelSource.Endpoint.accepts($0) ? nil : "请输入完整的 http(s):// API 地址" },
        .init(title: "共享 API Key", message: "API Key 经配对加密通道写入电脑安全存储。", action: "安全保存", secure: true, check: AccountEntry.secret),
      ]) { values in
        do {
          let known = Set(store.sources.map(\.id))
          try await store.change(.create(operation: operation, name: values[0], endpoints: [.init(protocol: kind, baseUrl: values[1])], keyName: "默认 Key", key: values[2], routes: []))
          if let made = store.sources.first(where: { !known.contains($0.id) }) ?? store.sources.first(where: { $0.name == values[0] }) { store.select(made.id) }
          store.notice = "已添加 API 模型源「\(values[0])」，可读取服务商目录或手动添加模型。"
          Haptics.success()
          return nil
        } catch { return Words.error(error) }
      }
    }
    ask = AccountAsk(title: "添加 API 模型源", message: "选择该服务商或网关提供的接口协议。", choices: [APIProtocol.responses, .chat, .anthropic].map { kind in .init(label: AccountCard.label(kind)) { begin(kind) } })
  }

  private func rename(_ source: ModelSource) {
    entry = AccountEntry(steps: [.init(title: "重命名模型源", text: source.name, action: "保存", check: AccountEntry.name)]) { values in
      do { try await store.change(.update(store.sources.first { $0.id == source.id } ?? source, name: values[0])); return nil } catch { return Words.error(error) }
    }
  }
}

private struct SourceCard: View {
  var store: AccountsStore
  var source: ModelSource
  @Binding var entry: AccountEntry?
  @Binding var ask: AccountAsk?
  @Environment(AppModel.self) private var model
  @State private var filter = ""
  @State private var query = ""

  var body: some View {
    let busy = store.busy != nil
    let word = filter.trimmingCharacters(in: .whitespaces)
    let routes = source.routes.filter { word.isEmpty || "\($0.name) \($0.model)".localizedCaseInsensitiveContains(word) }
    VStack(alignment: .leading, spacing: Theme.Space.md) {
      HStack(spacing: Theme.Space.sm) {
        VStack(alignment: .leading, spacing: 5) {
          Text(source.name).font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
          Text("连接版本 v\(source.revision) · \(source.enabled ? "允许新会话" : "已停用新会话")").font(Theme.meta).foregroundStyle(Theme.textDim)
        }.frame(maxWidth: .infinity, alignment: .leading)
        AccountAction(label: source.enabled ? "停用新会话" : "启用", disabled: busy) {
          store.source("toggle-source:\(source.id)", .update(source, enabled: !source.enabled), note: source.enabled ? "已停用新会话" : "已启用模型源")
        }
      }

      VStack(spacing: 6) {
        ForEach(source.endpoints, id: \.protocol) { endpoint in
          VStack(alignment: .leading, spacing: 3) {
            Text(AccountCard.label(endpoint.protocol)).font(.system(size: 12.5, weight: .bold)).foregroundStyle(Theme.textDim)
            Text(endpoint.baseUrl).lines(11.5, 16).foregroundStyle(Theme.textFaint).lineLimit(1).truncationMode(.middle)
          }
          .padding(9).frame(maxWidth: .infinity, alignment: .leading)
          .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
      }

      VStack(alignment: .leading, spacing: 6) {
        heading("共享凭据") { AccountLink(text: "+ 添加凭据", disabled: busy) { setKey(nil) } }
        ForEach(source.credentials) { credential in
          HStack(spacing: Theme.Space.sm) {
            Text("\(credential.name) · v\(credential.revision)").font(.system(size: 14.5, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
            Spacer(minLength: 0)
            AccountLink(text: "轮换 Key", disabled: busy) { setKey(credential) }
          }
          .padding(.vertical, 4).contentShape(Rectangle())
          .contextMenu {
            Button("重命名", systemImage: "pencil") { renameKey(credential) }
            if source.credentials.count > 1 {
              Button("移除", systemImage: "trash", role: .destructive) {
                ask = AccountAsk(title: "移除凭据", message: "移除「\(credential.name)」？使用它的模型需要改用别的凭据。", action: "移除") { store.source("remove-key:\(credential.id)", .removeKey(source, credential.id)) }
              }
            }
          }
        }
      }
      .padding(10).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

      heading("已配置模型 (\(source.routes.count))") {
        if let endpoint = source.endpoints.first { AccountLink(text: "+ 手动添加模型", disabled: busy || source.credentials.isEmpty) { addRoute(endpoint.protocol) } }
      }
      if source.routes.count > 3 { SourceSearch(placeholder: "搜索已配置模型名称或 ID", text: $filter) }
      ForEach(routes, id: \.self) { route in self.route(route, busy: busy) }
      if routes.isEmpty { Text("没有匹配的模型，可手动添加或从下方服务商目录启用。").lines(11.5, 16).foregroundStyle(Theme.textFaint) }

      VStack(alignment: .leading, spacing: 8) {
        Rectangle().fill(Theme.border).frame(height: Theme.hairline)
        heading("从服务商读取模型目录") { AccountLink(text: store.catalogLoading ? "读取中…" : "↻ 读取目录", disabled: store.catalogLoading || busy) { store.readCatalog(source) } }
        if store.catalogFor == source.id, let endpoint = source.endpoints.first {
          SourceSearch(placeholder: "筛选目录模型 ID 或名称", text: $query)
          let word = query.trimmingCharacters(in: .whitespaces), credential = source.credentials.first?.id
          // A provider can list thousands; the search narrows it.
          ForEach(store.catalog.filter { word.isEmpty || "\($0.id) \($0.label ?? "")".localizedCaseInsensitiveContains(word) }.prefix(40)) { item in
            let has = source.routes.contains { $0.model == item.id && $0.protocol == endpoint.protocol && $0.enabled }
            SourceLine(name: item.name, meta: item.id) {
              PillButton(label: has ? "已启用" : "启用", disabled: has || busy || credential == nil) {
                store.source("enable:\(item.id)", .setRoutes(source, [.init(item, protocol: endpoint.protocol, credentialId: credential)]), note: "已启用模型 \(item.name)")
              }
            }
          }
        }
      }
    }
    .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading).card()
  }

  private func heading<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
    HStack(spacing: Theme.Space.sm) {
      Text(title).font(.system(size: 14.5, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
      Spacer(minLength: 0)
      trailing()
    }
  }

  private func route(_ route: ModelSource.Route, busy: Bool) -> some View {
    let isDefault = route.id != nil && source.defaultRouteId == route.id
    let key = source.credentials.first { $0.id == route.credentialId }?.name ?? "凭据"
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(Self.label(route)).font(.system(size: 14.5, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
            if isDefault { AccountBadge(text: "默认", color: Theme.accent, fill: Theme.accentBg) }
            if !route.enabled { AccountBadge(text: "已停用", color: Theme.warn, fill: Theme.warnBg) }
          }
          Text("\(route.model) · \(key)").font(Theme.meta).foregroundStyle(Theme.textDim).lineLimit(1).truncationMode(.middle)
        }.frame(maxWidth: .infinity, alignment: .leading)
        if let id = route.id, store.busy == "source:\(source.id):\(id)" { ProgressView().controlSize(.small).tint(Theme.accent) }
      }
      Flow(spacing: Theme.Space.sm) {
        AccountAction(label: "新建会话", disabled: busy || !source.enabled || !route.works) { start(route) }
        if !isDefault, route.enabled, let id = route.id {
          AccountAction(label: "设为默认", disabled: busy) { store.source("default:\(id)", .update(source, defaultRoute: id), note: "已将 \(route.name) 设为默认模型") }
        }
        AccountAction(label: route.enabled ? "停用" : "启用", disabled: busy) {
          var next = route; next.enabled.toggle()
          store.source("toggle-route:\(route.id ?? route.model)", .setRoutes(source, [next]))
        }
      }
    }
    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .contextMenu {
      if let id = route.id {
        Button("删除模型", systemImage: "trash", role: .destructive) {
          ask = AccountAsk(title: "删除模型", message: "从「\(source.name)」中删除 \(route.name)？", action: "删除") { store.source("remove-route:\(id)", .removeRoute(source, id)) }
        }
      }
    }
  }

  /// The model's name with the agent its protocol belongs to, unless the name already ends in it.
  private static func label(_ route: ModelSource.Route) -> String {
    let name = route.name.trimmingCharacters(in: .whitespaces)
    let engine = route.protocol == .anthropic ? "Claude" : route.protocol == .chat ? "OpenAI Chat" : "Codex"
    let known = route.protocol == .anthropic ? ["claude", "claude code"] : route.protocol == .chat ? ["openai chat", "opencode", "codex"] : ["codex"]
    let last = name.components(separatedBy: "·").last?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
    return known.contains(last) ? name : "\(name) · \(engine)"
  }

  /// Makes the connection for the agent this protocol belongs to, then opens the new-session page on it.
  private func start(_ route: ModelSource.Route) {
    guard let id = route.id else { return }
    let agent = route.protocol == .anthropic ? "claude" : "codex"
    store.source("source:\(source.id):\(id)", .bind(source, route: id, key: nil, agent: agent)) { result in
      guard let account = result.accountId else { store.notice = "已绑定 \(source.name) / \(route.name)"; return }
      model.launch = .init(auth: "source", account: account)
      model.sheet = .newSession(cwd: nil)
    }
  }

  private func setKey(_ credential: ModelSource.Credential?) {
    let name = credential?.name ?? "凭据 \(source.credentials.count + 1)"
    entry = AccountEntry(steps: [.init(title: credential.map { "轮换凭据 · \($0.name)" } ?? "添加共享凭据", message: "粘贴新的 API Key，写入电脑端安全存储。", action: "安全保存", secure: true, check: AccountEntry.secret)]) { values in
      do {
        try await store.change(.setKey(current, id: credential?.id, name: name, key: values[0]))
        store.notice = "凭据已安全更新，已有会话仍保留原版本。"
        Haptics.success()
        return nil
      } catch { return Words.error(error) }
    }
  }
  private func renameKey(_ credential: ModelSource.Credential) {
    entry = AccountEntry(steps: [.init(title: "重命名凭据", text: credential.name, action: "保存", check: AccountEntry.name)]) { values in
      do { try await store.change(.setKey(current, id: credential.id, name: values[0], key: nil)); return nil } catch { return Words.error(error) }
    }
  }
  private func addRoute(_ kind: APIProtocol) {
    entry = AccountEntry(steps: [.init(title: "手动添加模型", message: "输入 \(source.name) 中要启用的精确模型 ID。", action: "创建") { $0.isEmpty ? "请输入内容" : $0.count > 300 || AccountEntry.broken($0) ? "模型 ID 格式不正确" : nil }]) { values in
      let source = current
      guard let credential = source.credentials.first else { return "模型源缺少可用凭据" }
      do {
        try await store.change(.setRoutes(source, [.init(name: String(values[0].prefix(80)), model: values[0], protocol: kind, credentialId: credential.id)]))
        store.notice = "已添加并启用模型 \(values[0])"
        return nil
      } catch { return Words.error(error) }
    }
  }
  /// A change is refused when it is made on an older revision, so the latest one is used.
  private var current: ModelSource { store.sources.first { $0.id == source.id } ?? source }
}

/// A bold name over a grey line, with one thing at the right.
private struct SourceLine<Trailing: View>: View {
  var name, meta: String
  @ViewBuilder var trailing: Trailing
  var body: some View {
    HStack(spacing: Theme.Space.sm) {
      VStack(alignment: .leading, spacing: 2) {
        Text(name).font(.system(size: 14.5, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
        Text(meta).font(Theme.meta).foregroundStyle(Theme.textDim).lineLimit(1).truncationMode(.middle)
      }.frame(maxWidth: .infinity, alignment: .leading)
      trailing
    }.padding(.vertical, 4)
  }
}

private struct PillButton: View {
  var label: String
  var disabled: Bool
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(label).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.accent).padding(.horizontal, 10).frame(minWidth: 56, minHeight: 34).background(Theme.accentBg, in: Capsule())
    }.buttonStyle(PressFade(to: 0.72)).disabled(disabled).opacity(disabled ? 0.45 : 1)
  }
}

private struct SourceSearch: View {
  var placeholder: String
  @Binding var text: String
  var body: some View {
    TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.textFaint))
      .font(.system(size: 14.5)).foregroundStyle(Theme.text).tint(Theme.accent).autocorrectionDisabled().textInputAutocapitalization(.never)
      .padding(.horizontal, 11).frame(minHeight: 40)
      .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
  }
}
