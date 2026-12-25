import ProsperoKit
import SwiftUI

/// A conversation with an agent, or with one of its subagents.
struct SessionScreen: View {
  var computer: Computer
  var sid: String
  var agent: String?
  /// Held somewhere else, such as Feishu: nothing is sent from here.
  var readOnly = false
  @Environment(AppModel.self) private var model
  @State private var feed: ChatFeed?
  @State private var sub = ChatLog()
  @State private var position = ScrollPosition(edge: .bottom)
  @State private var atEnd = true
  /// Stays at the end while new text arrives, until the user scrolls away.
  @State private var following = true
  @State private var search = ""
  @State private var searching = false
  @State private var sheet: Sheet?
  @State private var failure: Failure?
  @State private var confirm: Confirm?
  /// The quota that is nearest to its end, asked for once.
  @State private var tightest: UsageWindow?

  enum Sheet: String, Identifiable { case agent, usage, size; var id: String { rawValue } }
  enum Confirm: Identifiable { case end, archive, yolo; var id: Int { hashValue } }

  private var session: WireSession? { computer.sessions[sid] }
  private var subagent: SubagentInfo? { agent.flatMap { id in session?.subagents?.first { $0.id == id } } }

  var body: some View {
    let session = session, size = model.settings.chatSize
    let rows = rows(session), sending = agent == nil && search.isEmpty ? feed?.sending ?? [] : []
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        ForEach(rows) { row in ChatRowView(row: row, size: size, actions: actions, live: row.id == rows.last?.id && session?.isBusy == true, root: session?.agent == .codex ? session?.cwd : nil) }
        ForEach(sending) { SendingBubble(message: $0, online: computer.isOnline, size: size) }
        if agent == nil, let session, session.isBusy { Working(since: session.busySince) { Haptics.medium(); computer.interrupt(sid) } }
      }
      .padding(.horizontal, 16).padding(.vertical, 12)
      .frame(maxWidth: 880).frame(maxWidth: .infinity)
    }
    .scrollPosition($position)
    .defaultScrollAnchor(.bottom)
    .scrollDismissesKeyboard(.interactively)
    .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height >= $0.contentSize.height - 80 } action: { _, now in atEnd = now; if now { following = true } }
    .onScrollPhaseChange { _, phase in if phase == .interacting || phase == .decelerating { following = atEnd } }
    .onChange(of: stamp(rows) &+ sending.count) { if following { position.scrollTo(edge: .bottom) } }
    .overlay { overlay(rows.isEmpty && sending.isEmpty) }
    .overlay(alignment: .bottom) {
      if !atEnd, !following { Button { following = true; withAnimation { position.scrollTo(edge: .bottom) } } label: { Label("查看新内容", systemImage: "arrow.down").font(.footnote.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 8) }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule).padding(.bottom, 8).transition(.opacity) }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) { bottom(session) }
    .environment(\.loadPicture) { path in
      guard let content = try? await computer.read(sid, path), !content.truncated, content.size <= 6 << 20 else { return nil }
      return UIImage(data: content.data)
    }
    .navigationTitle(subagent?.name ?? session?.title ?? "会话").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        VStack(spacing: 1) {
          Text(subagent?.name ?? session?.title ?? "会话").font(.headline).lineLimit(1)
          if let line = line(session) { Text(line).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }.accessibilityElement(children: .combine)
      }
      if agent == nil, let session { ToolbarItem(placement: .topBarTrailing) { menu(session) } }
    }
    .modifier(Searching(text: $search, on: $searching))
    .sheet(item: $sheet) { which in
      switch which {
      case .agent: AgentSheet(computer: computer, sid: sid)
      case .usage: UsageSheet(computer: computer, sid: sid)
      case .size: SizeSheet()
      }
    }
    .confirmationDialog(confirm == .end ? "结束这个会话？" : confirm == .yolo ? "YOLO 模式" : "停止并归档？", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible, presenting: confirm) { which in
      switch which {
      case .end: Button("结束会话", role: .destructive) { computer.end(sid) }
      case .archive: Button("停止并归档", role: .destructive) { act { try await computer.archive(sid) } }
      case .yolo: Button("不再询问，直接执行", role: .destructive) { computer.setPolicy(sid, "yolo") }
      }
    } message: { which in
      Text(which == .end ? "正在进行的工作会停止。" : which == .yolo ? "agent 会不经询问地执行命令和改文件。只在你信任这个文件夹里的内容时使用。" : "对话会保留，可以随时继续。")
    }
    .failure($failure)
    .onAppear { if feed == nil { feed = computer.open(sid) }; model.opened(computer.id, sid) }
    .onDisappear { if let feed { computer.close(feed) }; feed = nil }
    .task(id: agent) { await follow() }
    .task(id: computer.isOnline) {
      guard agent == nil, tightest == nil, computer.isOnline, let usage = try? await computer.usage(sid) else { return }
      tightest = usage.windows?.max { Self.used($0) < Self.used($1) }
    }
  }

  private static func used(_ window: UsageWindow) -> Double { window.utilization > 1 ? window.utilization : window.utilization * 100 }

  /// Under the title: how it is doing, what waits for the user, and a quota that is nearly used up.
  private func line(_ session: WireSession?) -> String? {
    guard let session else { return nil }
    if agent != nil {
      guard let status = subagent?.status else { return nil }
      return "子代理 · " + (["starting": "启动中", "running": "工作中", "waiting_input": "待回答", "idle": "可对话", "completed": "已完成", "failed": "失败", "stopped": "已停止"][status] ?? status)
    }
    var parts = [SessionState(session).text]
    if session.pending > 0 { parts.append("\(session.pending) 项待处理") }
    if let tightest, Self.used(tightest) >= 80 { parts.append("\(tightest.label) \(Int(Self.used(tightest).rounded()))%") }
    return parts.joined(separator: " · ")
  }

  /// Changes whenever the conversation grows.
  private func stamp(_ rows: [ChatLog.Row]) -> Int {
    var hasher = Hasher()
    hasher.combine(rows.count)
    if case .item(let item)? = rows.last, case .assistant(let reply) = item.body { hasher.combine(reply.text.utf8.count); hasher.combine(reply.reasoning.utf8.count) }
    hasher.combine(session?.status)
    return hasher.finalize()
  }

  private func rows(_ session: WireSession?) -> [ChatLog.Row] {
    let byTurn = session?.agent == .codex
    let all = agent == nil ? feed?.log.rows(byTurn: byTurn) ?? [] : sub.items.isEmpty ? feed?.log.rows(agent: agent, byTurn: byTurn) ?? [] : sub.allRows(byTurn: byTurn)
    guard !search.isEmpty else { return all }
    return all.filter { row in
      switch row {
      case .item(let item): Self.text(item).localizedCaseInsensitiveContains(search)
      case .group(_, let items, _, _): items.contains { Self.text($0).localizedCaseInsensitiveContains(search) }
      }
    }
  }
  private static func text(_ item: ChatLog.Item) -> String {
    switch item.body {
    case .user(let text, _): text
    case .assistant(let reply): reply.text + reply.reasoning
    case .tool(let tool): tool.tool + tool.input + (tool.result ?? "")
    case .permission(let it): it.action + it.summary
    case .question(let it): it.questions.map(\.question).joined()
    case .subagent(let it): it.name + (it.preview ?? "")
    case .trajectory(let it): it.title
    case .changes(_, let files): files.map(\.path).joined()
    case .error(let text): text
    case .turnEnd: ""
    }
  }

  /// Why nothing is shown: still connecting, cannot connect, or nothing arrived yet.
  @ViewBuilder private func overlay(_ empty: Bool) -> some View {
    if empty {
      if !search.isEmpty { Empty(title: "没有找到", symbol: "magnifyingglass") }
      else if case .failed(let problem) = computer.state { ContentUnavailableView { Label("连接失败", systemImage: "wifi.exclamationmark") } description: { Text(Words.problem(problem)) } actions: { Button("重新连接") { computer.connect() } } }
      else if !computer.isOnline { VStack(spacing: 10) { ProgressView(); Text("正在连接电脑…").font(.footnote).foregroundStyle(.secondary) } }
      else if feed?.loaded != true { ProgressView() }
      else if session?.isBusy != true { Empty(title: "说点什么开始吧", symbol: "text.bubble") }
    }
  }

  private var actions: ChatActions {
    var actions = ChatActions()
    actions.permission = { id, reply in computer.answer(sid, permission: id, reply) }
    actions.question = { id, answers, cancelled in computer.answer(sid, question: id, answers, cancelled: cancelled) }
    actions.output = { computer.wantOutput(sid, call: $0) }
    actions.file = { path in
      let cwd = session?.cwd ?? "", line = ChatLink.line(path)
      var name = path.replacing(/(#L\d+|:\d+(:\d+)?)$/, with: "")
      if name.hasPrefix(cwd + "/") { name = String(name.dropFirst(cwd.count + 1)) }
      guard !name.hasPrefix("/"), !name.split(separator: "/").contains("..") else { return model.say("只能打开项目里的文件") }
      model.push(.preview(host: computer.id, sid: sid, path: name, line: line))
    }
    actions.subagent = { model.push(.subagent(host: computer.id, sid: sid, agent: $0)) }
    actions.resend = {
      let last = feed?.log.items.last { if case .user = $0.body { true } else { false } }
      if case .user(let text, _)? = last?.body { computer.send(sid, text) }
    }
    actions.picture = { message, attachment in (try? await computer.picture(sid, message: message, attachment: attachment)).flatMap { UIImage(data: $0) } }
    return actions
  }

  /// A subagent's own history is asked for again and again while it is looked at.
  private func follow() async {
    guard let agent, computer.has("subagent.history.v1") || computer.has("subagents.history.v1") else { return }
    while !Task.isCancelled {
      if computer.isOnline, let events = try? await computer.history(sid, subagent: agent) {
        var log = ChatLog()
        log.reset(events, seq: 0)
        if log.items != sub.items { sub = log }
      }
      try? await Task.sleep(for: .milliseconds(1200))
    }
  }

  @ViewBuilder private func bottom(_ session: WireSession?) -> some View {
    if let agent {
      if subagent?.canMessage == true { Composer(computer: computer, sid: sid, session: session, plain: true) { text, _, _ in computer.tell(sid, subagent: agent, text) } }
    } else if readOnly {
      Text("此对话仅供查看，请在飞书中回复。").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 12)
    } else if let session {
      if session.isArchived {
        Button { act { try await computer.resume(sid) } } label: { Label("已归档 · 点按继续对话", systemImage: "arrow.uturn.backward").font(.subheadline.weight(.medium)).frame(maxWidth: .infinity).padding(.vertical, 6) }
          .buttonStyle(.glass).padding(.horizontal, 16).padding(.vertical, 8)
      } else {
        Composer(computer: computer, sid: sid, session: session, plain: false) { text, pictures, delivery in
          if handled(text) { return }
          computer.send(sid, text, pictures: pictures, delivery: delivery)
          following = true
          withAnimation { position.scrollTo(edge: .bottom) }
        } settings: { sheet = .agent }
      }
    }
  }

  /// Commands the app answers itself.
  private func handled(_ text: String) -> Bool {
    switch text.trimmingCharacters(in: .whitespaces) {
    case "/compact": act { try await computer.compact(sid) }; model.say("正在压缩上下文"); return true
    case "/model", "/plan": sheet = .agent; return true
    default: return false
    }
  }

  private func act(_ work: @escaping () async throws -> Void) { Task { do { try await work() } catch { failure = Failure(text: Words.error(error)) } } }

  private func menu(_ session: WireSession) -> some View {
    let host = computer.id, pinned = model.prefs(host).pinnedSessions.contains(sid)
    return Menu("更多", systemImage: "ellipsis") {
      Section(SessionState(session).text + (session.accountName.map { " · " + $0 } ?? "")) {
        Button(pinned ? "取消置顶" : "置顶", systemImage: "pin") { model.change(host) { if !$0.pinnedSessions.insert(sid).inserted { $0.pinnedSessions.remove(sid) } } }
        Button("搜索", systemImage: "magnifyingglass") { searching = true }
        Button("文字大小", systemImage: "textformat.size") { sheet = .size }
      }
      Section {
        Button("模型与模式", systemImage: "slider.horizontal.3") { sheet = .agent }
        Button("用量与限流", systemImage: "gauge.with.dots.needle.33percent") { sheet = .usage }
        Picker("审批策略", systemImage: "hand.raised", selection: Binding(get: { session.approvalPolicy ?? "standard" }, set: { if $0 == "yolo" { confirm = .yolo } else { computer.setPolicy(sid, $0) } })) {
          Text("严格").tag("strict"); Text("标准").tag("standard"); Text("YOLO").tag("yolo")
        }.pickerStyle(.menu)
        if computer.has("sessions.fork.v1") || computer.has("session.fork.v1") { Button("创建会话分支", systemImage: "arrow.triangle.branch") { act { let made = try await computer.fork(sid); model.open(.session(host: host, sid: made.id)) } } }
      }
      Section {
        Button("文件", systemImage: "folder") { model.push(.files(host: host, sid: sid, path: "")) }
        Button("改动", systemImage: "plusminus") { model.push(.git(host: host, sid: sid)) }
        if let subagents = session.subagents, !subagents.isEmpty {
          Menu("子代理", systemImage: "person.2") {
            ForEach(subagents) { one in Button(one.name, systemImage: one.isLive ? "circle.dotted" : one.status == "failed" ? "xmark.circle" : "checkmark.circle") { model.push(.subagent(host: host, sid: sid, agent: one.id)) } }
          }
        }
        Button("工作区终端", systemImage: "terminal") {
          act {
            var new = Computer.NewSession(agent: "shell", cwd: session.cwd)
            new.kind = .pty
            let made = try await computer.create(new)
            model.push(.terminal(host: host, sid: made.id))
          }
        }
      }
      Section {
        if session.isArchived { Button("继续对话", systemImage: "arrow.uturn.backward") { act { try await computer.resume(sid) } } }
        else { Button("停止并归档", systemImage: "archivebox") { confirm = .archive } }
        Button("结束会话", systemImage: "stop.circle", role: .destructive) { confirm = .end }
      }
    }
  }
}

/// Says that the agent is at work, for how long, and stops it.
private struct Working: View {
  var since: Int64?
  var stop: () -> Void
  var body: some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.small)
      TimelineView(.periodic(from: .now, by: 1)) { now in
        Text(since.map { "正在工作 · " + Words.lasted(since: $0, now: now.date) } ?? "正在工作…").font(.footnote).foregroundStyle(.secondary).monospacedDigit()
      }
      Spacer()
      Button("停止", systemImage: "stop.fill", action: stop).font(.footnote.weight(.medium)).buttonStyle(.bordered).controlSize(.small).tint(.red)
    }
  }
}

/// The model, how hard it thinks, and the mode, between two turns.
struct AgentSheet: View {
  var computer: Computer
  var sid: String
  @Environment(\.dismiss) private var dismiss
  @State private var models: Computer.Models?
  @State private var modes: Computer.Modes?
  @State private var busy = false
  @State private var note: String?

  var body: some View {
    let controls = computer.sessions[sid]?.agentControls
    NavigationStack {
      Form {
        if let modes, !modes.modes.isEmpty {
          Section("模式") {
            Chips(modes.modes.map(\.id), selection: Binding(get: { modes.currentMode ?? controls?.currentMode ?? "" }, set: { mode in run { let done = try await computer.setMode(sid, mode); self.modes?.currentMode = done.currentMode ?? mode; return done } })) { id in modes.modes.first { $0.id == id }?.label ?? id }
          }
        }
        if let models, !models.models.isEmpty {
          let current = models.currentModel ?? controls?.currentModel ?? ""
          Section("模型") {
            Chips(models.models.map(\.id), selection: Binding(get: { current }, set: { model in run { let done = try await computer.setModel(sid, model, effort: nil); self.models?.currentModel = done.currentModel ?? model; self.models?.currentEffort = done.currentEffort; return done } })) { id in models.models.first { $0.id == id }?.label ?? id }
          }
          let efforts = models.models.first { $0.id == current }?.supportedEfforts ?? []
          if !efforts.isEmpty {
            Section("强度") {
              Chips(efforts, selection: Binding(get: { models.currentEffort ?? controls?.currentEffort ?? "" }, set: { effort in run { let done = try await computer.setModel(sid, current, effort: effort); self.models?.currentEffort = done.currentEffort ?? effort; return done } })) { $0 }
            }
          }
        }
        if controls?.compact != false { Section { Button("压缩当前上下文") { run { try await computer.compact(sid) } } } footer: { Text("把之前的对话整理成摘要，给后面的工作腾出空间。") } }
        if models == nil, modes == nil { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
        if let note { Section { Text(note).font(.footnote).foregroundStyle(.secondary) } }
      }
      .disabled(busy)
      .navigationTitle("模型与模式").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
    .presentationDetents([.medium, .large])
    .task {
      async let a = try? computer.models(sid), b = try? computer.modes(sid)
      (models, modes) = await (a ?? Computer.Models(), b ?? Computer.Modes())
    }
  }

  private func run(_ work: @escaping () async throws -> Computer.Controlled) {
    busy = true
    Task {
      defer { busy = false }
      do { let done = try await work(); note = done.ok ? done.message : (done.message ?? "没有成功"); if done.ok { Haptics.success() } }
      catch RemoteProblem.closed { note = "已记下，下一轮开始时生效。" }
      catch { note = Words.error(error) }
    }
  }
}

struct UsageSheet: View {
  var computer: Computer
  var sid: String?
  @Environment(\.dismiss) private var dismiss
  @State private var usage: WireUsage?
  @State private var problem: String?
  var body: some View {
    NavigationStack {
      List {
        if let usage {
          if let session = computer.sessions[sid ?? ""], let totals = session.totals {
            Section("这个会话") {
              LabeledContent("输入", value: Words.tokens(totals.inputTokens)); LabeledContent("输出", value: Words.tokens(totals.outputTokens))
              if totals.costUsd > 0 { LabeledContent("费用", value: String(format: "$%.4f", totals.costUsd)) }
            }
          }
          if let plan = usage.subscription { Section { LabeledContent("订阅", value: plan) } }
          if let windows = usage.windows, !windows.isEmpty { Section("限额") { ForEach(windows, id: \.label) { UsageBar(window: $0) } } }
          ForEach(usage.accounts ?? [], id: \.self) { account in
            Section(Agents.name(account.agent.rawValue) + (account.accountName.map { " · " + $0 } ?? "")) {
              if account.windows.isEmpty { Text(account.reason ?? "没有限额信息").foregroundStyle(.secondary) }
              ForEach(account.windows, id: \.label) { UsageBar(window: $0) }
            }
          }
          if !usage.available, usage.accounts?.isEmpty != false { Text(usage.reason ?? "这个 agent 不提供用量信息。").foregroundStyle(.secondary) }
        } else if let problem { Text(problem).foregroundStyle(.red) } else { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
      }
      .navigationTitle("用量与限流").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
    .presentationDetents([.medium, .large])
    .task { do { usage = try await computer.usage(sid) } catch { problem = Words.error(error) } }
  }
}

struct UsageBar: View {
  var window: UsageWindow
  var body: some View {
    let used = window.utilization > 1 ? window.utilization / 100 : window.utilization
    VStack(alignment: .leading, spacing: 5) {
      HStack { Text(window.label); Spacer(); Text("\(Int((used * 100).rounded()))%").monospacedDigit().foregroundStyle(used >= 0.8 ? .orange : .secondary) }.font(.subheadline)
      ProgressView(value: min(1, max(0, used))).tint(used >= 0.9 ? .red : used >= 0.8 ? .orange : .accent)
      if let resets = window.resetsAt { Text("重置：" + resets).font(.caption2).foregroundStyle(.tertiary) }
    }.padding(.vertical, 2)
  }
}

struct SizeSheet: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    @Bindable var model = model
    VStack(alignment: .leading, spacing: 18) {
      Text("对话文字大小").font(.headline)
      Text("回答会像这样显示。The quick brown fox.").font(.system(size: model.settings.chatSize))
      HStack { Image(systemName: "textformat.size.smaller"); Slider(value: $model.settings.chatSize, in: 12...22, step: 1) { Text("文字大小") }; Image(systemName: "textformat.size.larger") }
    }.padding(24).presentationDetents([.height(220)])
  }
}

/// On a wide screen a search field would always show, so it is there only while searching.
private struct Searching: ViewModifier {
  @Binding var text: String
  @Binding var on: Bool
  @Environment(\.horizontalSizeClass) private var size
  func body(content: Content) -> some View {
    if size == .regular, !on { content } else { content.searchable(text: $text, isPresented: $on, placement: .navigationBarDrawer, prompt: "在对话里搜索") }
  }
}
