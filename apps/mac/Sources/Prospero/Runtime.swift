import ProsperoKit
import SwiftUI

/// Which agent does the work, who pays for it, and with what model: chosen the
/// same way for a session, a child session and the members of a swarm.
@MainActor @Observable
final class RuntimeChoice {
  struct Catalog: Decodable {
    struct Model: Decodable, Identifiable { var id, label: String; var supportedEfforts: [String]; var isDefault: Bool? }
    var models: [Model]
  }
  static let converse = ["claude", "codex", "agy", "pi", "opencode", "deepseek"]

  let app: AppModel
  var agent = "claude"
  /// "structured" is a conversation, "pty" the agent's own terminal interface.
  var kind = "structured"
  var model = ""
  var effort = ""
  /// The id of a model that the list does not have.
  var typed = ""
  var typing = false
  var offersTyping = true
  /// The model to ask for: typed, chosen, or the agent's own default.
  var modelID: String? {
    let own = typing || !choosesModel ? typed.trimmingCharacters(in: .whitespaces) : model
    return own.isEmpty ? nil : own
  }
  var catalog: Catalog?
  /// Paid by use through a model source, not by a subscription.
  var usesAPI = false
  var choice: SourceChoice?
  var account = ""
  /// The source asked for when the form was opened.
  @ObservationIgnored var wanted: SourceChoice?
  /// What runs now, chosen again once the models are known.
  @ObservationIgnored var first: (model: String, effort: String)?
  @ObservationIgnored var prefersSubscription = false
  /// Why there is no list of models.
  private(set) var problem: String?
  private(set) var loading = false
  /// Opens where accounts and sources are set up, if the form can wait.
  @ObservationIgnored var manage: ((Page) -> Void)?
  /// The model that runs now, if the list does not have it.
  private(set) var unlisted: String?
  /// What cannot be chosen here.
  let onlySubscriptions: Bool
  let onlyDefaultKey: Bool

  init(_ app: AppModel, onlySubscriptions: Bool = false, onlyDefaultKey: Bool = false) {
    self.app = app; self.onlySubscriptions = onlySubscriptions; self.onlyDefaultKey = onlyDefaultKey
  }

  /// These accept a model and effort at launch.
  var choosesModel: Bool { ["claude", "codex", "agy", "pi", "deepseek"].contains(agent) }
  var accounts: [Account] { app.providers.subscriptions.filter { $0.runs == agent && $0.opens(kind) } }
  var sources: [ModelSource] { (app.providers.sources ?? []).filter { !$0.routes(for: agent, kind).isEmpty } }
  /// Offered as soon as there is a source, even one for other agents.
  var takesAPI: Bool { !onlySubscriptions && app.providers.sources?.isEmpty == false && ["claude", "codex", "opencode", "pi", "agy"].contains(agent) }
  var chosen: (source: ModelSource, route: ModelSource.Route)? { usesAPI ? choice?.find(in: app.providers.sources ?? [], for: agent, kind) : nil }
  var efforts: [String] { usesAPI ? (["opencode", "agy"].contains(agent) ? [] : chosen?.route.efforts ?? []) : catalog?.models.first { $0.id == model }?.supportedEfforts ?? [] }
  var missingAgent: Bool { app.providers.missingAgents.contains(agent) }
  var needsSource: Bool { agent == "opencode" && kind == "structured" && !usesAPI }
  var isComplete: Bool { !missingAgent && !needsSource && (!usesAPI || chosen != nil) }
  func agentOption(_ id: String) -> (String, String) {
    let name = Session.agentNames[id] ?? id
    return (id, app.providers.missingAgents.contains(id) ? name + L(" (not found)", "（未找到）") : name)
  }

  func chooseAccount() { if !accounts.contains(where: { $0.id == account }) { account = (accounts.first { $0.isDefault } ?? accounts.first)?.id ?? "" } }
  func chooseSource() {
    choice = usesAPI ? .first(in: app.providers.sources ?? [], for: agent, kind, preferred: choice ?? wanted ?? app.preferences.values.newSessionSource) : nil
  }
  func read() async {
    await app.providers.readSources()
    if wanted == nil, !prefersSubscription, app.preferences.values.newSessionSource != nil, takesAPI { usesAPI = true }
    chooseSource()
    await app.providers.readAccounts()
    chooseAccount()
  }
  func readModels() async {
    model = ""; catalog = nil; problem = nil; typing = false; typed = ""; loading = false
    guard !missingAgent, choosesModel, let client = app.store.client else { return }
    loading = true
    defer { if !Task.isCancelled { loading = false } }
    var found: Catalog?, failure: String?
    do { found = try await client.get("/v1/launch/models", ["agent": agent, "accountId": account.isEmpty ? nil : account], timeout: 30) } catch { failure = error.localizedDescription }
    if Task.isCancelled { return }
    catalog = found; problem = failure
    if let now = first, !now.model.isEmpty {
      first = nil
      guard found?.models.contains(where: { $0.id == now.model }) == true else { unlisted = now.model; return }
      model = now.model
      // Choosing a model clears the effort of the one before.
      DispatchQueue.main.async { self.effort = now.effort }
    }
  }

  var runtime: SwarmRuntime {
    let effort = effort.isEmpty ? nil : effort
    if usesAPI, let chosen, let choice { return SwarmRuntime(agent: agent, effort: effort ?? chosen.route.defaultEffort, source: (choice.sourceId, choice.routeId, chosen.source.revision)) }
    return SwarmRuntime(agent: agent, account: account.isEmpty ? nil : account, model: modelID, effort: effort)
  }
}

/// A control under its name, as large as the forms want it.
struct FormField<Content: View>: View {
  let title: String
  var note: String?
  @ViewBuilder let control: Content
  init(_ title: String, note: String? = nil, @ViewBuilder _ control: () -> Content) { self.title = title; self.note = note; self.control = control() }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.ui(size: 14, weight: .medium))
      control
      if let note { Text(note).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct LongField: View {
  let name: String
  @Binding var text: String
  var height: CGFloat = 96
  var body: some View {
    TextEditor(text: $text).font(.ui(size: 14)).scrollContentBackground(.hidden).padding(8).frame(height: height)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(Theme.content))).overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(Theme.borderStrong)))
      .accessibilityLabel(name)
  }
}

struct OtherModelField: View {
  @Binding var id: String
  var body: some View {
    FormField(L("Another model", "自定义模型"), note: L("Only if it is not in the list.", "列表里没有时填写。")) { Field(name: L("Another model", "自定义模型"), text: $id, prompt: L("Model ID, optional", "模型 ID，可不填"), mono: true, limit: 160) }
  }
}

/// Account or model source, model and effort for the chosen agent.
struct RuntimeFields: View {
  @Bindable var runtime: RuntimeChoice
  private static let other = "\u{1}"

  var body: some View {
    let name = Session.agentNames[runtime.agent] ?? runtime.agent
    VStack(alignment: .leading, spacing: 20) {
      if runtime.takesAPI || runtime.choosesModel || runtime.accounts.count > 1 {
        VStack(alignment: .leading, spacing: 14) {
          if runtime.takesAPI { Segments(value: $runtime.usesAPI, options: [(false, L("Subscription", "订阅账号")), (true, L("API", "API 模型源"))]).frame(maxWidth: .infinity, alignment: .leading) }
          if runtime.usesAPI { api } else { subscription }
        }
        // In the line of the first label, or of the choice above it.
        .overlay(alignment: .topTrailing) {
          if let manage = runtime.manage {
            Button(runtime.usesAPI ? L("Set Up Sources…", "管理模型源…") : L("Set Up Accounts…", "管理账号…")) { manage(runtime.usesAPI ? .sources : .accounts) }
              .buttonStyle(.plain).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).help(L("What you chose here is kept", "这里已选的内容会保留"))
          }
        }
      }
      if runtime.missingAgent {
        HStack(spacing: 10) {
          Text(L("Install \(name) or add it to this Mac’s PATH.", "这台 Mac 找不到 \(name)，请先安装或将它加入 PATH。"))
            .foregroundStyle(Color(Theme.yellow)).font(.ui(size: 13)).fixedSize(horizontal: false, vertical: true)
          Button(L("Check Again", "重新检查")) { Task { await runtime.app.providers.readAccounts() } }.buttonStyle(PillStyle(small: true))
        }
      } else if runtime.needsSource {
        Text(L("OpenCode conversations require a Chat Completions API model source.", "OpenCode 对话需要使用 Chat Completions API 模型源。"))
          .foregroundStyle(Color(Theme.yellow)).font(.ui(size: 13)).fixedSize(horizontal: false, vertical: true)
      } else if !runtime.usesAPI, let account = runtime.accounts.first(where: { $0.id == runtime.account }), !account.usable {
        Text(account.status == "signed_out" ? L("Sign in to \(name) on this Mac.", "请先在这台 Mac 上登录 \(name)。") : L("The \(name) CLI is unavailable.", "\(name) CLI 暂不可用。"))
          .foregroundStyle(Color(Theme.yellow)).font(.ui(size: 13)).fixedSize(horizontal: false, vertical: true)
      }
    }
    .onChange(of: runtime.kind) { runtime.chooseAccount(); runtime.chooseSource() }
    .onChange(of: runtime.model) { runtime.effort = "" }
    .onChange(of: runtime.choice) { runtime.effort = "" }
    .onChange(of: runtime.usesAPI) { runtime.effort = ""; runtime.chooseSource() }
    .onChange(of: runtime.agent) { if runtime.usesAPI, !runtime.takesAPI { runtime.usesAPI = false }; runtime.chooseAccount(); runtime.chooseSource() }
    .task { await runtime.read() }
    .task(id: runtime.agent + runtime.account + "\(runtime.missingAgent)") { await runtime.readModels() }
  }

  @ViewBuilder private var subscription: some View {
    if runtime.accounts.count > 1 {
      FormField(L("Account", "订阅账号")) { Choice(value: $runtime.account, options: runtime.accounts.map { let name = $0.isNative ? L("This Mac’s sign-in", "本机登录") : $0.name; return ($0.id, $0.usable ? name : name + L(" (not signed in)", "（未登录）")) }, name: L("Account", "订阅账号")) }
    }
    if runtime.choosesModel {
      HStack(alignment: .top, spacing: 16) {
        FormField(L("Model", "模型")) { Choice(value: Binding { runtime.typing ? Self.other : runtime.model } set: { runtime.typing = $0 == Self.other; runtime.model = $0 == Self.other ? "" : $0 }, options: [("", L("Default", "默认"))] + (runtime.catalog?.models ?? []).map { ($0.id, $0.label) } + (runtime.offersTyping ? [(Self.other, L("Other…", "其他…"))] : []), name: L("Model", "模型")) }
        effort
      }
      if runtime.loading { Text(L("Reading the models…", "正在读取模型列表…")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) }
      if runtime.typing { OtherModelField(id: $runtime.typed) }
      if let problem = runtime.problem {
        HStack(spacing: 10) {
          Text(L("The models could not be read: ", "无法读取模型列表：") + problem).font(.ui(size: 13)).foregroundStyle(Color(Theme.yellow)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
          Button(L("Try Again", "重试")) { Task { await runtime.readModels() } }.buttonStyle(PillStyle(small: true))
        }
      }
    }
  }
  private static func summary(_ source: ModelSource, _ route: ModelSource.Route, key: String?) -> String {
    let name = source.credentials.first { $0.id == key ?? route.credentialId }?.name
    return [route.protocol.name, route.model, route.modelCapabilities?.contextWindow.map { L("\($0.formatted()) tokens of context", "上下文 \($0.formatted())") }, name.map { L("key \($0)", "密钥 \($0)") }].compactMap { $0 }.joined(separator: " · ")
  }
  private var effort: some View {
    let efforts = runtime.efforts, own = runtime.usesAPI ? runtime.chosen?.route.defaultEffort : nil
    return FormField(L("Effort", "推理强度")) {
      Choice(value: $runtime.effort, options: [("", !runtime.usesAPI && !runtime.model.isEmpty && !runtime.loading && efforts.isEmpty ? L("This model has none to choose", "此模型没有可选强度") : L("Default", "默认") + (own.map { " · " + $0 } ?? ""))] + efforts.map { ($0, $0) }, name: L("Effort", "推理强度")).disabled(efforts.isEmpty).opacity(efforts.isEmpty ? 0.5 : 1)
    }
  }
  @ViewBuilder private var api: some View {
    let agent = runtime.agent, kind = runtime.kind, name = Session.agentNames[agent] ?? agent
    if let choice = runtime.choice, let chosen = runtime.chosen {
      HStack(alignment: .top, spacing: 16) {
        FormField(L("Source", "模型源")) {
          Choice(value: Binding { choice.sourceId } set: { id in if let source = runtime.sources.first(where: { $0.id == id }) { runtime.choice = .first(in: [source], for: agent, kind, preferred: nil) } }, options: runtime.sources.map { ($0.id, $0.name) }, name: L("Source", "模型源"))
        }
        FormField(L("Model", "模型")) {
          Choice(value: Binding { choice.routeId } set: { runtime.choice = SourceChoice(sourceId: choice.sourceId, routeId: $0) }, options: chosen.source.routes(for: agent, kind).map { ($0.id ?? "", $0.name) }, name: L("API model", "API 模型"))
        }
      }
      let keys = !runtime.onlyDefaultKey && chosen.source.credentials.count > 1
      if keys || !runtime.efforts.isEmpty {
        HStack(alignment: .top, spacing: 16) {
          if keys {
            FormField(L("Key", "密钥")) {
              Choice(value: Binding { choice.credentialId ?? "" } set: { runtime.choice?.credentialId = $0.isEmpty ? nil : $0 }, options: [("", L("Default", "默认") + " · " + (chosen.source.credentials.first { $0.id == chosen.route.credentialId }?.name ?? ""))] + chosen.source.credentials.filter { $0.id != chosen.route.credentialId }.map { ($0.id, $0.name) }, name: L("Key", "密钥"))
            }
          }
          if !runtime.efforts.isEmpty { effort }
        }
      }
      Text(Self.summary(chosen.source, chosen.route, key: choice.credentialId)).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(2)
    } else if runtime.app.providers.sources == nil {
      Text(L("Reading the model sources…", "正在读取模型源…")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted))
    } else {
      Text(L("No model source has a model that \(name) can use here. Add one in Settings, under Model Sources.", "没有 \(name) 可用的 API 模型，请到“设置 › 模型源”添加。"))
        .font(.ui(size: 13)).foregroundStyle(Color(Theme.yellow)).fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// A sheet with a title, its fields and the buttons below them.
struct FormSheet<Content: View, Extra: View>: View {
  let title, action: String
  /// Another way to begin, at the right of the title.
  var aside: (name: String, go: () -> Void)?
  var icon = "plus"
  let busy, ready: Bool
  let cancel, go: () -> Void
  @ViewBuilder let content: Content
  @ViewBuilder let extra: Extra
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(title).font(.ui(size: 16, weight: .semibold))
        Spacer()
        if let aside { Button(aside.name, action: aside.go).buttonStyle(.plain).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) }
      }.padding(18)
      VStack(alignment: .leading, spacing: 20) { content }.padding(.horizontal, 18).padding(.bottom, 20)
      Rectangle().fill(Color(Theme.border)).frame(height: 1)
      HStack(spacing: 8) {
        extra
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Button(L("Cancel", "取消"), action: cancel).keyboardShortcut(.cancelAction).buttonStyle(PillStyle())
        Button(action: go) { HStack(spacing: 6) { Image(nsImage: Icon.image(icon, 15)); Text(action) } }.keyboardShortcut(.defaultAction).buttonStyle(PillStyle(prominent: true)).disabled(!ready)
      }.padding(.horizontal, 16).padding(.vertical, 13)
    }
    .foregroundStyle(Color(Theme.text)).tint(Color(Theme.accent))
    .frame(width: 600).background(SheetBack())
    .disabled(busy)
  }
}
struct FormError: View {
  let text: String?
  var body: some View { if let text { Text(text).foregroundStyle(Color(Theme.red)).font(.ui(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) } }
}

/// Behind a sheet: what is under it shows through, blurred.
struct SheetBack: View {
  private struct Blur: NSViewRepresentable {
    func makeNSView(context: Context) -> Glass {
      let glass = Glass(radius: 0, outside: true)
      return glass
    }
    func updateNSView(_ view: Glass, context: Context) {}
  }
  var body: some View { if Theme.glass { ZStack { Blur(); Color(Theme.popover).opacity(0.86) } } else { Color(Theme.popover) } }
}
