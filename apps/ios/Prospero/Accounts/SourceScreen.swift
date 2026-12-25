import ProsperoKit
import SwiftUI

/// One model source: its address, keys and models.
struct SourceScreen: View {
  var store: AccountsStore
  var id: String
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var search = ""
  @State private var prompt: Prompt?
  @State private var key: KeyPrompt?
  @State private var ask: AccountAsk?
  @State private var failure: Failure?
  @State private var browsing = false

  private var source: ModelSource? { store.sources.first { $0.id == id } }

  var body: some View {
    Group { if let source { list(source) } else { Empty(title: "模型源不存在", symbol: "server.rack") } }
      .navigationTitle(source?.name ?? "模型源").navigationBarTitleDisplayMode(.inline)
      .sheet(item: $prompt) { PromptSheet(prompt: $0) }
      .sheet(item: $key) { KeySheet(prompt: $0) }
      .sheet(isPresented: $browsing) { CatalogSheet(store: store, id: id) }
      .asking($ask)
      .failure($failure)
  }

  private func list(_ source: ModelSource) -> some View {
    List {
      Section {
        Toggle("允许新会话", isOn: Binding { source.enabled } set: { change(.update(source, enabled: $0)) })
        ForEach(source.endpoints, id: \.protocol) { endpoint in
          VStack(alignment: .leading, spacing: 2) { Text(endpoint.protocol.name); Text(endpoint.baseUrl).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
        }
      }
      Section {
        ForEach(source.credentials) { credential in
          Menu {
            Button("重命名", systemImage: "pencil") { rename(source, credential) }
            Button("替换 Key", systemImage: "arrow.triangle.2.circlepath") { setKey(source, credential) }
            Button("移除", systemImage: "trash", role: .destructive) {
              ask = AccountAsk(title: "移除 Key", message: "移除「\(credential.name)」？使用它的模型需要改用别的 Key。", action: "移除") { change(.removeKey(source, credential.id)) }
            }
          } label: {
            HStack { Label(credential.name, systemImage: "key").foregroundStyle(.primary); Spacer(); Image(systemName: "ellipsis").foregroundStyle(.tertiary) }
          }
        }
        Button("添加 Key", systemImage: "plus") { setKey(source, nil) }
      } header: { Text("Key") } footer: { Text("Key 只保存在电脑上，不会再显示。") }
      Section("模型 (\(source.routes.count))") {
        let shown = source.routes.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.model.localizedCaseInsensitiveContains(search) }
        if shown.isEmpty { Text(source.routes.isEmpty ? "还没有模型。从服务商列表添加，或手动输入模型 ID。" : "没有匹配的模型").foregroundStyle(.secondary) }
        ForEach(shown, id: \.self) { route in
          Toggle(isOn: Binding { route.enabled } set: { var next = route; next.enabled = $0; change(.setRoutes(source, [next])) }) {
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) { Text(route.name).lineLimit(1); if route.id == source.defaultRouteId { Text("默认").font(.caption2.weight(.medium)).foregroundStyle(.tint) } }
              Text(detail(route, in: source)).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
          }
          .swipeActions(edge: .leading) {
            if let routeId = route.id, route.enabled, routeId != source.defaultRouteId { Button("设为默认", systemImage: "star") { change(.update(source, defaultRoute: routeId), say: "已将 \(route.name) 设为默认模型") }.tint(.accent) }
          }
          .swipeActions(edge: .trailing) {
            if let routeId = route.id {
              Button("删除", systemImage: "trash", role: .destructive) {
                ask = AccountAsk(title: "删除模型", message: "从「\(source.name)」中删除 \(route.name)？", action: "删除") { change(.removeRoute(source, routeId)) }
              }
            }
          }
        }
        Button("从服务商列表添加…", systemImage: "list.bullet") { browsing = true }.disabled(source.credentials.isEmpty || source.endpoints.isEmpty)
        Button("手动添加…", systemImage: "plus") { addRoute(source) }.disabled(source.credentials.isEmpty || source.endpoints.isEmpty)
      }
    }
    .searchable(text: $search, prompt: "搜索模型")
    .disabled(store.busy == id)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu("更多", systemImage: "ellipsis") {
          Button("重命名", systemImage: "pencil") {
            prompt = Prompt(title: "重命名模型源", placeholder: "名称", text: source.name, action: "保存") { name in
              guard !name.isEmpty, name.count <= 80 else { return "名称需要 1 到 80 个字符" }
              return await attempt(.update(current(source), name: name))
            }
          }
          Button("删除模型源", systemImage: "trash", role: .destructive) {
            ask = AccountAsk(title: "删除模型源", message: "删除「\(source.name)」和它保存在电脑上的 Key？已有会话不受影响。", action: "删除") {
              Task { if let problem = await attempt(.delete(current(source))) { failure = Failure(text: problem) } else { dismiss() } }
            }
          }
        }
      }
    }
  }

  private func detail(_ route: ModelSource.Route, in source: ModelSource) -> String {
    var parts = [route.model]
    if source.endpoints.count > 1 { parts.append(route.protocol.name) }
    if source.credentials.count > 1, let name = source.credentials.first(where: { $0.id == route.credentialId })?.name { parts.append(name) }
    if route.modelCapabilities?.tools == false { parts.append("不支持工具调用") }
    return parts.joined(separator: " · ")
  }

  /// A change is refused when it is made on an older revision, so the latest one is used.
  private func current(_ source: ModelSource) -> ModelSource { self.source ?? source }

  private func attempt(_ action: SourceAction) async -> String? {
    store.busy = id
    defer { store.busy = nil }
    do { try await store.change(action); return nil } catch { return Words.error(error) }
  }
  private func change(_ action: SourceAction, say: String? = nil) {
    Task {
      if let problem = await attempt(action) { Haptics.warning(); failure = Failure(text: problem) }
      else if let say { model.say(say) }
    }
  }

  private func rename(_ source: ModelSource, _ credential: ModelSource.Credential) {
    prompt = Prompt(title: "重命名 Key", placeholder: "名称", text: credential.name, action: "保存") { name in
      guard !name.isEmpty, name.count <= 80 else { return "名称需要 1 到 80 个字符" }
      return await attempt(.setKey(current(source), id: credential.id, name: name, key: nil))
    }
  }
  private func setKey(_ source: ModelSource, _ credential: ModelSource.Credential?) {
    key = KeyPrompt(title: credential.map { "替换 Key · \($0.name)" } ?? "添加 Key", message: "粘贴新的 API Key，写入电脑端安全存储。已有会话仍保留原版本。", name: credential == nil ? "Key \(source.credentials.count + 1)" : nil) { name, secret in
      let name = credential?.name ?? name
      guard !name.isEmpty, name.count <= 80 else { return "名称需要 1 到 80 个字符" }
      let problem = await attempt(.setKey(current(source), id: credential?.id, name: name, key: secret))
      if problem == nil { Haptics.success(); model.say("Key 已保存到电脑") }
      return problem
    }
  }
  private func addRoute(_ source: ModelSource) {
    prompt = Prompt(title: "手动添加模型", message: "输入 \(source.name) 中要启用的精确模型 ID。", placeholder: "模型 ID", action: "添加") { name in
      guard !name.isEmpty, name.count <= 300 else { return "模型 ID 格式不正确" }
      let source = current(source)
      guard let endpoint = source.endpoints.first, let credential = source.credentials.first else { return "模型源缺少可用端点或 Key。" }
      return await attempt(.setRoutes(source, [.init(name: String(name.prefix(80)), model: name, protocol: endpoint.protocol, credentialId: credential.id)]))
    }
  }
}

/// The models the provider says it has, to add some of them.
struct CatalogSheet: View {
  var store: AccountsStore
  var id: String
  @Environment(\.dismiss) private var dismiss
  @State private var kind: APIProtocol?
  @State private var models: [CatalogModel]?
  @State private var problem: String?
  @State private var query = ""
  @State private var adding: String?

  private var source: ModelSource? { store.sources.first { $0.id == id } }

  var body: some View {
    NavigationStack {
      List {
        if let source, source.endpoints.count > 1 {
          Picker("接口", selection: Binding { kind ?? source.endpoints.first?.protocol } set: { kind = $0 }) { ForEach(source.endpoints, id: \.protocol) { Text($0.protocol.name).tag(APIProtocol?.some($0.protocol)) } }
        }
        if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) } }
        else if let models, let source, let kind = kind ?? source.endpoints.first?.protocol {
          let shown = models.filter { $0.matches(query.trimmingCharacters(in: .whitespaces)) }
          if shown.isEmpty { Text(models.isEmpty ? "服务商没有返回模型" : "没有匹配的模型").foregroundStyle(.secondary) }
          // A provider can list thousands; the search narrows it.
          ForEach(shown.prefix(200)) { item in
            let has = source.routes.contains { $0.model == item.id && $0.protocol == kind }
            Button { add(item, kind) } label: {
              HStack {
                VStack(alignment: .leading, spacing: 2) {
                  Text(item.name).foregroundStyle(.primary).lineLimit(1)
                  if item.name != item.id || item.modelCapabilities?.tools == false {
                    Text([item.name != item.id ? item.id : nil, item.modelCapabilities?.tools == false ? "不支持工具调用" : nil].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                  }
                }
                Spacer()
                if adding == item.id { ProgressView() } else { Image(systemName: has ? "checkmark" : "plus").foregroundStyle(has ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint)) }
              }
            }.disabled(has || adding != nil)
          }
        } else { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
      }
      .navigationTitle("服务商的模型").navigationBarTitleDisplayMode(.inline)
      .searchable(text: $query, prompt: "搜索模型")
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
    .task(id: kind) { await load() }
  }

  private func load() async {
    models = nil; problem = nil
    guard let source, let kind = kind ?? source.endpoints.first?.protocol, let credential = source.credentials.first else { problem = "模型源缺少可用端点或 Key。"; return }
    do { models = try await store.computer.sources(.models(source, kind, key: credential.id)).models ?? [] } catch { if !Task.isCancelled { problem = Words.error(error) } }
  }
  private func add(_ item: CatalogModel, _ kind: APIProtocol) {
    guard let source, let credential = source.credentials.first else { return }
    adding = item.id
    Task {
      defer { adding = nil }
      do { try await store.change(.setRoutes(source, [.init(item, protocol: kind, credentialId: credential.id)])); Haptics.success() } catch { problem = Words.error(error) }
    }
  }
}
