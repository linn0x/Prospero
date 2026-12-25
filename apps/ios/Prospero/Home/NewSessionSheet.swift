import ProsperoKit
import SwiftUI

/// Starts a session: where, which agent, signed in how, with which model. The old app's page, top to bottom:
/// the workspace, the agents, a card for the sign-in and the model, the advanced settings folded away, one black button.
struct NewSessionSheet: View {
  var computer: Computer
  var cwd: String?
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var folder = ""
  @State private var typing = false
  @State private var agent = "claude"
  @State private var terminal = false
  @State private var plan = false
  @State private var policy = "strict"
  @State private var shellPolicy = "yolo"
  @State private var accounts: [Account] = []
  @State private var sources: [ModelSource] = []
  @State private var bySource = false
  @State private var auth = Auth.standard
  @State private var models: Computer.Models?
  @State private var reading = false
  @State private var reload = 0
  @State private var chosenModel = ""
  @State private var effort = ""
  @State private var preset = ""
  @State private var asGoal = false
  @State private var goal = ""
  @State private var resume: ResumableConversation?
  @State private var query = ""
  @State private var found: [ResumableConversation]?
  @State private var searching = false
  @State private var advanced = false
  @State private var picking = false
  @State private var choosingAccount = false
  @State private var choosingSource = false
  @State private var confirmYolo = false
  @State private var started: Date?
  @State private var failure: Failure?
  @State private var conflict: String?
  @State private var notice: String?
  /// The sign-in a link asked for, kept over the change of agent that comes with it.
  @State private var wanted: Auth?

  enum Auth: Hashable { case standard, account(String), route(source: String, route: String) }

  private static let structured: Set<String> = ["claude", "codex", "agy", "pi", "opencode", "deepseek"]
  private static let resumable: Set<String> = ["claude", "codex", "pi", "deepseek"]
  private static let policies: [(value: String, label: String, symbol: String, help: String)] = [
    ("strict", "逐条", "checkmark.circle.fill", "工具操作需要时会请求确认。"),
    ("standard", "半自动", "command", "只读操作自动放行；修改文件、执行命令和联网仍需确认。"),
    ("yolo", "YOLO", "exclamationmark.triangle.fill", "全部操作自动批准；Codex 同时启用完整访问，操作仍会记录。"),
  ]

  private var isChat: Bool { Agents.chat.contains(agent) && !terminal }
  private var kind: String { terminal || !Agents.chat.contains(agent) ? "pty" : "structured" }
  private var managedTerminal: Bool { kind == "pty" && ["claude", "codex", "pi", "agy"].contains(agent) }
  private var online: Bool { computer.isOnline }
  private var busy: Bool { started != nil }
  private var shownPolicy: String { managedTerminal ? shellPolicy : policy }
  private var open: Bool { advanced || asGoal || resume != nil }

  var body: some View {
    VStack(spacing: 0) {
      if !online { status }
      if let notice {
        Button { self.notice = nil } label: { Text(notice + "(点击关闭)").font(.system(size: 12)).foregroundStyle(Theme.warn).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Theme.Space.lg).padding(.vertical, Theme.Space.sm).background(Theme.warnBg, ignoresSafeAreaEdges: []) }.buttonStyle(.plain)
      }
      if let started { Progress(started: started) { dismiss() } }
      workspace
      Rectangle().fill(Theme.border).frame(height: Theme.hairline)
      ScrollView {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
          label("Agent")
          Chips(options: agents, selection: $agent, fill: Theme.surface) { name in
            HStack(spacing: 6) { AgentGlyph(agent: name, size: 14); Text(name) }
          }
          if Self.structured.contains(agent) {
            signIn
            Button { advanced.toggle() } label: {
              HStack(spacing: Theme.Space.sm) {
                VStack(alignment: .leading, spacing: 2) {
                  Text("高级设置").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
                  if !summary.isEmpty { Text(summary).font(.system(size: 11.5)).foregroundStyle(Theme.textDim).lineLimit(1) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 13)).foregroundStyle(Theme.textFaint)
              }
              .padding(.horizontal, Theme.Space.md).padding(.vertical, 10).frame(minHeight: 48)
            }
            .buttonStyle(PressRow(radius: Theme.Radius.md, fill: Theme.surface)).padding(.top, Theme.Space.xs)
            .accessibilityValue(open ? "已展开" : "已折叠")
            if open { more }
          }
          if let conflict { Text(conflict).font(Theme.meta).foregroundStyle(Theme.danger) }
          Button(action: create) {
            HStack(spacing: Theme.Space.sm) {
              if busy { ProgressView().tint(Theme.bg) }
              Text(busy ? "正在创建…" : asGoal && isChat ? "启动 Goal 协调者" : isChat && resume != nil ? "恢复并打开对话" : isChat && plan ? "新建 Plan 会话" : "新建会话").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.bg)
            }
            .frame(maxWidth: .infinity, minHeight: 50).background(Theme.text, in: Capsule())
          }
          .buttonStyle(PressFade(to: 0.82)).disabled(!online || busy).opacity(!online || busy ? 0.45 : 1).padding(.top, Theme.Space.xs)
        }
        .padding(.horizontal, Theme.Space.lg).padding(.top, Theme.Space.lg).padding(.bottom, Theme.Space.lg)
        .frame(maxWidth: 920).frame(maxWidth: .infinity)
      }
      .scrollDismissesKeyboard(.interactively)
    }
    .background(Theme.bg)
    .navigationTitle(computer.paired.host.name).navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button(busy ? "停止等待" : "取消") { dismiss() }.font(.system(size: 15)).foregroundStyle(Theme.accent)
          .accessibilityHint(busy ? "停止手机等待并返回列表；电脑可能仍在创建会话" : "")
      }
    }
    .sheet(isPresented: $picking) { FolderPicker(computer: computer, typed: { typing = true }) { path in folder = path; typing = false; model.change(computer.id) { if !$0.workspaces.contains(path) { $0.workspaces.append(path) } } } }
    .sheet(isPresented: $choosingAccount) { accountSheet }
    .sheet(isPresented: $choosingSource) { sourceSheet }
    .sheet(isPresented: $confirmYolo) {
      SheetScaffold(title: "新会话使用 YOLO？") {
        SheetNote(text: "Agent 修改文件、执行命令和联网都不再询问；Codex 沙箱也会切到完整访问。操作仍会记录在聊天里。")
        ActionRow(label: "我明白，选择 YOLO", detail: "仅应用到这次新建的结构化会话", symbol: "exclamationmark.triangle.fill", destructive: true) { policy = "yolo"; confirmYolo = false }
      }
    }
    .failure($failure)
    .task {
      folder = cwd ?? known.first ?? ""
      let launch = model.launch
      model.launch = nil
      if launch?.browse == true { picking = true }
      if let name = launch?.agent, Agents.all.contains(name) { agent = name }
      accounts = (try? await computer.account("agent.accounts.list").accounts) ?? []
      sources = (try? await computer.sources(.list).sources) ?? []
      if let launch { apply(launch) }
    }
    .task(id: agent + "\(auth)\(reload)") { await loadModels() }
    .task(id: agent + query + "\(open)\(accountId ?? "")") { await search() }
    .onChange(of: agent) {
      auth = wanted ?? .standard; bySource = { if case .route = auth { true } else { false } }(); wanted = nil
      chosenModel = ""; effort = ""; preset = ""; resume = nil; conflict = nil; asGoal = false; goal = ""; plan = false; query = ""; found = nil
      terminal = false
      if !Self.structured.contains(agent) { policy = "strict" }
    }
  }

  private var agents: [String] {
    Agents.all.filter { name in
      (name != "agy" || accounts.contains { $0.runs == "agy" }) && (name != "deepseek" || computer.has("agent.deepseek-harness.v1") || computer.info == nil)
    }
  }
  private var summary: String {
    [agent != "deepseek" ? (kind == "pty" ? "终端" : "对话") : nil, isChat || managedTerminal ? Self.policies.first { $0.value == shownPolicy }?.label : nil, isChat && plan ? "Plan" : nil].compactMap { $0 }.joined(separator: " · ")
  }

  private func label(_ text: String) -> some View { Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.textDim) }
  private func help(_ text: String, danger: Bool = false) -> some View { Text(text).font(Theme.meta).foregroundStyle(danger ? Theme.danger : Theme.textFaint).padding(.leading, 2) }

  private var status: some View {
    let failed = { if case .failed = computer.state { true } else { false } }()
    return VStack(alignment: .leading, spacing: 4) {
      Text(failed ? (Words.trouble(computer) ?? "连接失败") : LinkState(computer).detail.components(separatedBy: " · ").first ?? "未连接")
        .font(Theme.sub).foregroundStyle(failed ? Theme.danger : Theme.textDim).lineLimit(failed ? 3 : 1)
      if !computer.isOnline { Button("重试") { computer.connect(); computer.wake() }.font(.system(size: 13)).foregroundStyle(Theme.accent).buttonStyle(PressFade()) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Theme.Space.lg).padding(.vertical, Theme.Space.md)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
  }

  private var workspace: some View {
    let path = folder.trimmingCharacters(in: .whitespaces), here = computer.sessions.values.filter { !$0.isArchived && RemoteWorkspace.normal($0.cwd) == RemoteWorkspace.normal(path) }.count
    return VStack(alignment: .leading, spacing: Theme.Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Space.sm) {
        Text("工作区").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
        Spacer()
        Text(here > 0 ? "\(here) 个已有会话" : "选择本次会话所在工作区").font(Theme.meta).foregroundStyle(Theme.textDim)
      }
      Button { picking = true } label: {
        HStack(spacing: Theme.Space.md) {
          Image(systemName: "folder.fill").font(.system(size: 20)).foregroundStyle(Theme.accent)
            .frame(width: 40, height: 40).background(Theme.accentBg, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
          VStack(alignment: .leading, spacing: 3) {
            Text(path.isEmpty ? "未选择工作区" : Words.name(path)).font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
            Text(path.isEmpty ? "从电脑浏览选择工作区" : path).font(Theme.meta).foregroundStyle(Theme.textDim).lineLimit(2).multilineTextAlignment(.leading)
            Text("点按更换").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Theme.Space.md).frame(minHeight: 68)
      }
      .buttonStyle(PressRow(radius: Theme.Radius.md, fill: Theme.surface)).disabled(!online || busy)
      .accessibilityLabel(path.isEmpty ? "选择工作区" : "更换工作区").accessibilityIdentifier("workspace")
      Button { typing.toggle() } label: {
        Text(typing ? "收起路径输入" : "手动输入完整路径").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent).frame(maxWidth: .infinity, minHeight: 36)
      }.buttonStyle(PressRow(radius: Theme.Radius.sm, fill: Theme.surfaceRaised))
      if typing {
        HStack(spacing: Theme.Space.sm) {
          HStack(spacing: Theme.Space.sm) {
            Image(systemName: "folder.fill").font(.system(size: 16)).foregroundStyle(Theme.textDim)
            TextField("", text: $folder, prompt: Text("工作区目录路径").foregroundStyle(Theme.textFaint))
              .font(.system(size: 14)).foregroundStyle(Theme.text).autocorrectionDisabled().textInputAutocapitalization(.never).accessibilityLabel("工作区目录")
          }
          .padding(.leading, Theme.Space.md).padding(.trailing, Theme.Space.sm).frame(minHeight: 46)
          .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
          Button { picking = true } label: { Text("浏览").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent).padding(.horizontal, Theme.Space.md).frame(minWidth: 62, minHeight: 46) }
            .buttonStyle(PressRow(radius: Theme.Radius.md, fill: Theme.surfaceRaised)).disabled(!online || busy).opacity(online ? 1 : 0.45)
            .accessibilityLabel("浏览电脑上的目录")
        }
      }
    }
    .padding(Theme.Space.lg)
  }

  // MARK: Sign-in and model

  private var pool: [Account] { accounts.subscriptions }
  private var chosenAccount: Account? {
    if case .account(let id) = auth { return accounts.first { $0.id == id } }
    return pool.first { $0.runs == agent && $0.isDefault } ?? pool.first { $0.runs == agent }
  }
  private func words(_ account: Account) -> String {
    let state = ["signed_in": "已登录", "signed_out": "未登录", "unavailable": "CLI 未安装", "error": "状态异常"][account.status] ?? account.status
    return "\(account.runs) · \(account.managed == true ? "独立订阅登录态" : "本机订阅环境") · \(state)"
  }
  private var chosenRoute: (source: ModelSource, route: ModelSource.Route)? {
    if case .route(let source, let route) = auth, let found = routes.first(where: { $0.source.id == source && $0.route.id == route }) { return (found.source, found.route) }
    return nil
  }

  private var signIn: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: Theme.Space.sm) {
        Text("模型与认证来源").font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.text)
        Spacer()
        Button("管理订阅与模型源") { model.push(.accounts(host: computer.id)) }.font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent).buttonStyle(PressFade()).disabled(busy)
      }
      SegmentSwitch(options: [
        .init(value: false, title: "订阅登录态" + (pool.filter { $0.runs == agent }.isEmpty ? "" : " (\(pool.filter { $0.runs == agent }.count))"), symbol: nil),
        .init(value: true, title: "API 模型源", symbol: nil, disabled: !computer.has("model.sources.v1") && sources.isEmpty),
      ], selection: Binding(get: { bySource }, set: { bySource = $0; if $0 { resume = nil; auth = routes.first?.tag ?? .standard } else { auth = .standard } }), height: 40)
      if bySource {
        HStack { Text("API 模型源与已启用模型").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.textDim); Spacer() }
        selector(title: chosenRoute.map { "\($0.source.name) · \($0.route.name)" } ?? "从模型源选择模型", pill: false,
                 detail: chosenRoute.map { "\($0.route.model) · 点按切换模型源或从目录启用新模型" } ?? "\(Set(routes.map(\.source.id)).count) 个可用模型源 · 自动匹配 Agent", lines: 1) { choosingSource = true }
        if routes.isEmpty { Text("请在「账号与模型源」页面的 API 模型源中添加并启用模型。").font(.system(size: 12)).lineSpacing(3).foregroundStyle(Theme.textDim) }
      } else {
        HStack { Text("订阅账号").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.textDim); Spacer() }
        selector(title: chosenAccount?.name ?? "没有可用订阅账号（可切换到上方 API 模型源）", pill: chosenAccount?.isDefault == true,
                 detail: chosenAccount.map(words) ?? (pool.isEmpty ? "可在「账号与模型源」中添加官方订阅登录态，或切换到上方 API 模型源" : "共 \(pool.count) 个可选环境，点按切换或搜索"), lines: 2) { choosingAccount = true }
        if isChat, !isRoute {
          HStack {
            label("模型")
            Spacer()
            Button(reading ? "读取中" : "刷新") { reload += 1 }.font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent).buttonStyle(PressFade()).disabled(reading).accessibilityLabel("刷新可选模型")
          }.padding(.top, Theme.Space.xs)
          if reading, models == nil {
            HStack(spacing: Theme.Space.sm) { ProgressView().controlSize(.small).tint(Theme.accent); help("从 \(agent) 读取实时模型目录…") }.frame(minHeight: 34)
          } else if let models {
            if let error = models.error, !error.isEmpty { Text(error).font(Theme.meta).foregroundStyle(Theme.danger) }
            let current = models.models.first { $0.id == chosenModel } ?? models.models.first { $0.isDefault == true } ?? models.models.first
            if !models.models.isEmpty {
              Chips(models.models.map(\.id), selection: Binding(get: { current?.id ?? "" }, set: { id in chosenModel = id; effort = models.models.first { $0.id == id }?.defaultEffort ?? "" }), fill: Theme.surface) { id in models.models.first { $0.id == id }?.label ?? id }
            }
            if let text = current?.description, !text.isEmpty { help(text).lineLimit(2) }
            if let efforts = current?.supportedEfforts, !efforts.isEmpty {
              label("推理强度").padding(.top, 2)
              Chips(efforts, selection: Binding(get: { effort.isEmpty ? current?.defaultEffort ?? efforts[0] : effort }, set: { effort = $0 }), fill: Theme.surface) { $0 }
            }
          }
        }
      }
    }
    .padding(Theme.Space.md).card(Theme.Radius.md).padding(.top, Theme.Space.xs)
  }

  private func selector(title: String, pill: Bool, detail: String, lines: Int, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
            if pill { Text("默认").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.accent).padding(.horizontal, 6).padding(.vertical, 1.5).background(Theme.accentBg, in: Capsule()) }
          }
          Text(detail).font(.system(size: 12)).foregroundStyle(Theme.textDim).lineLimit(lines).multilineTextAlignment(.leading)
        }.frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.down").font(.system(size: 15)).foregroundStyle(Theme.textDim)
      }
      .padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 60)
    }
    .buttonStyle(PressRow(radius: 12, fill: Theme.surfaceRaised))
    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
    .disabled(!online || busy).opacity(online ? 1 : 0.55)
  }

  private func option(title: String, pill: Bool, detail: String, warn: String?, on: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            if pill { Text("默认").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.accent).padding(.horizontal, 6).padding(.vertical, 1.5).background(Theme.accentBg, in: Capsule()) }
          }
          Text(detail).font(.system(size: 12)).foregroundStyle(Theme.textDim).multilineTextAlignment(.leading)
          if let warn { Text(warn).font(.system(size: 12)).foregroundStyle(Theme.warn) }
        }.frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: on ? "checkmark.circle.fill" : "chevron.right").font(.system(size: on ? 18 : 15)).foregroundStyle(on ? Theme.accent : Theme.textDim)
      }
      .padding(12).frame(minHeight: 62)
    }
    .buttonStyle(PressRow(radius: 12, fill: on ? Theme.accentBg : Theme.surfaceRaised))
    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? Theme.accent : Theme.border, lineWidth: Theme.hairline) }
    .padding(.bottom, 8)
  }

  private var accountSheet: some View {
    SheetScaffold(title: "选择订阅账号") {
      Text("来自这台电脑 · \(pool.count) / \(pool.count) · 选择后自动匹配对应 Agent").font(.system(size: 12)).foregroundStyle(Theme.textDim).padding(.bottom, 10)
      ForEach(pool) { account in
        option(title: account.name, pill: account.isDefault, detail: words(account), warn: account.status == "signed_in" ? nil : account.status == "signed_out" ? "尚未登录或配置密钥" : "运行环境不可用", on: chosenAccount?.id == account.id) {
          choosingAccount = false
          let next = Auth.account(account.id)
          if account.runs == agent || !Agents.all.contains(account.runs) { auth = next } else { wanted = next; agent = account.runs }
          resume = nil
        }
      }
      if pool.isEmpty { Text("暂无可用订阅账号，可切换到「API 模型源」或前往「账号与模型源」登录。").font(.system(size: 13)).foregroundStyle(Theme.textDim).padding(.vertical, 16) }
    }
  }

  private var sourceSheet: some View {
    SheetScaffold(title: "选择 API 模型源") {
      ForEach(sources.filter { source in routes.contains { $0.source.id == source.id } }) { source in
        Text(source.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textDim).padding(.vertical, 8)
        ForEach(routes.filter { $0.source.id == source.id }, id: \.tag) { item in
          option(title: item.route.name, pill: source.defaultRouteId == item.route.id, detail: "\(item.route.model) · \(agent) · \(source.credentials.first { $0.id == item.route.credentialId }?.name ?? "凭据")", warn: nil, on: auth == item.tag) {
            auth = item.tag; resume = nil; choosingSource = false
          }
        }
      }
      if routes.isEmpty { Text("请在「账号与模型源」页面的 API 模型源中添加并启用模型。").font(.system(size: 13)).foregroundStyle(Theme.textDim).padding(.vertical, 16) }
    }
  }

  // MARK: Advanced

  @ViewBuilder private var more: some View {
    VStack(alignment: .leading, spacing: Theme.Space.sm) {
      if agent != "deepseek" {
        label("会话类型").padding(.top, Theme.Space.xs)
        SegmentSwitch(options: [.init(value: false, title: "对话", symbol: "bubble.left.and.text.bubble.right"), .init(value: true, title: "终端 (Agent TUI)", symbol: "terminal", disabled: isRoute && !["claude", "codex"].contains(agent))],
                      selection: Binding(get: { terminal }, set: { terminal = $0; if $0 { policy = "strict"; asGoal = false; resume = nil } }))
        help(terminal ? "启动 \(agent) TUI，可直接操作完整终端" : "消息、工具调用和审批以卡片展示")
      }
      if isChat, agent == "deepseek", let presets = models?.presets, !presets.isEmpty {
        label("Agent 预设").padding(.top, 2)
        Chips(presets.map(\.id), selection: Binding(get: { preset.isEmpty ? presets.first { $0.isDefault == true }?.id ?? presets[0].id : preset }, set: { preset = $0 }), fill: Theme.surfaceRaised) { id in
          presets.first { $0.id == id }.map { $0.name + ($0.custom == true ? " · 自定义" : "") } ?? id
        }
      }
      if isChat {
        label("发起方式").padding(.top, Theme.Space.xs)
        SegmentSwitch(options: [.init(value: false, title: "对话", symbol: "bubble.left.and.text.bubble.right"), .init(value: true, title: "Goal", symbol: "command")],
                      selection: Binding(get: { asGoal }, set: { asGoal = $0; if $0 { resume = nil } }))
      }
      if isChat || managedTerminal {
        label("审批策略").padding(.top, Theme.Space.xs)
        SegmentSwitch(options: Self.policies.map { .init(value: $0.value, title: $0.label, symbol: $0.symbol, danger: $0.value == "yolo", disabled: busy) },
                      selection: Binding(get: { shownPolicy }, set: { if managedTerminal { shellPolicy = $0 } else if $0 == "yolo" { confirmYolo = true } else { policy = $0 } }))
        help(managedTerminal && shownPolicy == "yolo" ? "终端默认免审批；Codex 同时关闭沙箱。" : Self.policies.first { $0.value == shownPolicy }?.help ?? "", danger: shownPolicy == "yolo")
      }
      if isChat, !asGoal, Self.resumable.contains(agent) {
        if ["claude", "codex"].contains(agent) {
          label("启动模式").padding(.top, Theme.Space.xs)
          SegmentSwitch(options: [.init(value: false, title: "执行", symbol: "bubble.left.and.text.bubble.right"), .init(value: true, title: "Plan", symbol: "doc.on.doc")], selection: $plan)
        }
        if !isRoute {
          label("接回本机对话").padding(.top, Theme.Space.xs)
          HStack(spacing: Theme.Space.sm) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(Theme.textDim)
            TextField("", text: $query, prompt: Text("搜索标题、提示词或目录").foregroundStyle(Theme.textFaint))
              .font(.system(size: 13)).foregroundStyle(Theme.text).autocorrectionDisabled().textInputAutocapitalization(.never).accessibilityLabel("搜索本机可恢复对话")
              .onChange(of: query) { resume = nil }
            if searching { ProgressView().controlSize(.small).tint(Theme.accent) }
          }
          .padding(.horizontal, Theme.Space.md).frame(minHeight: 42).background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
          if let found, !searching, found.isEmpty { Text(query.trimmingCharacters(in: .whitespaces).isEmpty ? "没有找到可恢复的本机对话" : "没有匹配的本机对话").font(Theme.meta).foregroundStyle(Theme.textFaint).frame(maxWidth: .infinity).padding(.vertical, 4) }
          if let found, !found.isEmpty {
            ScrollView {
              LazyVStack(spacing: 0) {
                ForEach(Array(found.enumerated()), id: \.element.id) { index, item in
                  let on = resume?.id == item.id
                  if index > 0 { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
                  Button { resume = on ? nil : item; if !on { folder = item.cwd } } label: {
                    HStack(spacing: Theme.Space.sm) {
                      VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                        if let preview = item.preview, !preview.isEmpty { Text(preview).font(.system(size: 11.5)).foregroundStyle(Theme.textDim).lineLimit(1) }
                        Text(Date(timeIntervalSince1970: Double(item.updatedAt) / 1000).formatted(.dateTime.month().day().hour().minute()) + " · " + item.cwd).font(.system(size: 10)).foregroundStyle(Theme.textFaint).lineLimit(1)
                      }.frame(maxWidth: .infinity, alignment: .leading)
                      if on { Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(Theme.accent) }
                    }
                    .padding(.horizontal, Theme.Space.md).padding(.vertical, 9).frame(minHeight: 64)
                  }
                  .buttonStyle(PressRow(fill: on ? Theme.accentBg : Theme.bg)).accessibilityLabel("恢复对话 \(item.title)")
                }
              }
            }
            .frame(maxHeight: 176).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
          }
        }
      }
      if isChat, asGoal {
        label("Goal").padding(.top, Theme.Space.xs)
        TextField("", text: $goal, prompt: Text("例如：完成移动端 iOS/Android 适配并验收").foregroundStyle(Theme.textFaint), axis: .vertical)
          .lineLimit(4...8).font(.system(size: 14)).lineSpacing(3).foregroundStyle(Theme.text)
          .padding(Theme.Space.md).frame(minHeight: 92, alignment: .top).background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
          .accessibilityLabel("Goal 目标")
      }
    }
    .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }

  /// The wait for the computer, said plainly: what was sent, for how long, and that leaving does not undo it.
  private struct Progress: View {
    var started: Date
    var stop: () -> Void
    var body: some View {
      TimelineView(.periodic(from: started, by: 1)) { now in
        let seconds = max(0, Int(now.date.timeIntervalSince(started)))
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: Theme.Space.sm) {
            ProgressView().controlSize(.small).tint(Theme.accent)
            Text("请求已发送，等待电脑返回会话").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
            Text("\(seconds)s").font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.textDim).accessibilityLabel("已等待 \(seconds) 秒")
          }
          Text(seconds >= 12 ? "等待比平时久，可以先查看其他会话。停止等待不会撤销电脑上的创建请求，请先查看列表再重试。" : "可以继续浏览会话；打开其他会话后，将停止本次自动跳转。")
            .font(.system(size: 12)).lineSpacing(3).foregroundStyle(Theme.textDim).padding(.top, Theme.Space.xs)
          HStack {
            Spacer()
            Button(action: stop) { Text("停止等待").font(.system(size: 13)).foregroundStyle(Theme.textDim).padding(.horizontal, Theme.Space.sm).frame(minHeight: 44) }
              .buttonStyle(PressRow(radius: Theme.Radius.sm)).accessibilityHint("停止手机等待，不撤销电脑上的创建请求")
          }
        }
        .padding(.horizontal, Theme.Space.md).padding(.top, Theme.Space.sm)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .padding(.horizontal, Theme.Space.md).padding(.vertical, Theme.Space.sm)
      }
    }
  }

  /// Folders used before on this computer, the latest first.
  private var known: [String] {
    let prefs = model.prefs(computer.id)
    var seen = Set<String>()
    return (computer.sessions.values.sorted { $0.createdAt > $1.createdAt }.map(\.cwd) + prefs.workspaces).filter { !prefs.hidden.contains($0) && seen.insert($0).inserted }.prefix(12).map { $0 }
  }
  private var routes: [(source: ModelSource, route: ModelSource.Route, tag: Auth)] {
    sources.flatMap { source in source.routes(for: agent, kind).compactMap { route in route.id.map { (source, route, Auth.route(source: source.id, route: $0)) } } }
  }
  private var isRoute: Bool { if case .route = auth { true } else { false } }
  private var accountId: String? { if case .account(let id) = auth { id } else { nil } }

  /// The account a link named decides the agent and how it signs in; without
  /// one, `authMode=source` takes the first model source that fits.
  private func apply(_ launch: AppModel.Launch) {
    var name = agent, next: Auth?
    if let account = accounts.first(where: { $0.id == launch.account }) {
      if let bound = account.modelSource { name = account.runs; next = .route(source: bound.sourceId, route: bound.routeId) }
      else if account.isSubscription { name = account.agent.rawValue; next = .account(account.id) }
    } else if launch.auth == "source" {
      next = sources.flatMap { source in source.routes(for: agent, kind).compactMap { route in route.id.map { Auth.route(source: source.id, route: $0) } } }.first
    }
    guard let next, Agents.all.contains(name) else { return }
    if name == agent { auth = next } else { wanted = next; agent = name }
  }

  private func loadModels() async {
    models = nil
    guard Agents.chat.contains(agent), !isRoute else { return }
    reading = true
    defer { reading = false }
    models = try? await computer.launchModels(agent: agent, account: accountId)
  }

  private func search() async {
    guard open, isChat, Self.resumable.contains(agent), !isRoute else { found = nil; return }
    try? await Task.sleep(for: .milliseconds(250))
    guard !Task.isCancelled else { return }
    searching = true
    defer { searching = false }
    if let list = try? await computer.conversations(agent: agent, account: accountId, query: query.trimmingCharacters(in: .whitespaces)) { found = list }
  }

  private func create() {
    guard !folder.trimmingCharacters(in: .whitespaces).isEmpty else { notice = "请先选择工作区，再新建会话。"; return }
    started = Date(); conflict = nil; notice = nil
    Task {
      defer { started = nil }
      do {
        var new = Computer.NewSession(agent: agent, cwd: folder)
        new.kind = kind == "pty" ? .pty : .structured
        let grid = TerminalLook.grid(size: model.settings.terminalSize); new.cols = grid.cols; new.rows = grid.rows
        new.approvalPolicy = shownPolicy
        switch auth {
        case .standard: break
        case .account(let id): new.accountId = id
        case .route(let sourceId, let routeId):
          // A model source becomes an account of the agent, made for this source and model.
          guard let source = sources.first(where: { $0.id == sourceId }) else { break }
          new.accountId = try await computer.sources(.bind(source, route: routeId, key: nil, agent: agent)).accountId
        }
        if isChat {
          if plan { new.mode = "plan" }
          if !chosenModel.isEmpty, !isRoute { new.model = chosenModel }
          if !effort.isEmpty, !isRoute { new.effort = effort }
          if !preset.isEmpty { new.agentPreset = preset }
          if let resume { new.resume = (resume.id, resume.title, false) }
          let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
          if !text.isEmpty, resume == nil { new.goal = text }
        }
        let session = try await computer.create(new)
        Haptics.success()
        model.change(computer.id) { $0.hidden.remove(session.cwd) }
        model.tab = session.agent == .shell ? .terminals : .sessions
        model.opened(computer.id, session.id)
        model.open(session.kind == .pty ? .terminal(host: computer.id, sid: session.id) : .session(host: computer.id, sid: session.id))
        if let text = new.goal, session.kind == .structured { computer.send(session.id, text) }
      } catch let error as WireFailure where error.reason == "conversation_active_writer" || error.code == "conflict" {
        conflict = "这段对话正在电脑上使用。请先在电脑上结束它，或不接回、新开一段对话。"
      } catch { failure = Failure(text: Words.error(error)) }
    }
  }
}
