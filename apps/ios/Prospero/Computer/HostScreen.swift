import ProsperoKit
import SwiftUI

/// One computer's own page, as the old app had it: how the machine is doing, then every session on it by
/// project, current or archived. Pairing lands here, and so does the list behind the new-session form.
struct HostScreen: View {
  var computer: Computer
  @Environment(AppModel.self) private var model
  @State private var archived = false
  @State private var agent: String?
  @State private var tools = false
  @State private var deleting: WireSession?
  @State private var lifecycle: Lifecycle?
  @State private var binding: WireSession?
  @State private var next: String?
  @State private var loading = false
  /// Whether the worker sessions of a goal are shown, where the user chose; otherwise while the goal runs.
  @State private var workersShown: [String: Bool] = [:]

  private struct Lifecycle: Identifiable { var session: WireSession; var archive: Bool; var id: String { session.id } }
  private struct Project: Identifiable {
    var path: String
    var sessions: [WireSession] = []
    var running = 0, pending = 0
    var id: String { path }
  }
  private struct Worker: Identifiable { var session: WireSession; var title, status: String; var id: String { session.id } }
  private struct Goal { var run: Orchestration.Run; var workers: [(sid: String, title: String, status: String, started: Int64)] }
  private enum Item: Identifiable {
    case project(Project, collapsed: Bool)
    case session(WireSession, last: Bool)
    var id: String { switch self { case .project(let project, _): "project:" + project.path; case .session(let session, _): "session:" + session.id } }
  }

  var body: some View {
    let state = LinkState(computer), prefs = model.prefs(computer.id), board = RunsFeed.of(computer).board
    let all = Self.sorted(computer.sessions.values.filter { prefs.deleted?.contains($0.id) != true })
    let current = all.filter { !$0.isArchived }, old = all.filter(\.isArchived)
    let pool = archived ? old : current, shown = agent == nil ? pool : pool.filter { $0.agent.rawValue == agent }
    let goals = Self.goals(board), known = Dictionary(all.map { ($0.id, $0) }) { $1 }, visible = Set(shown.map(\.id))
    // A worker of a goal is listed under its coordinator, which is shown for it even when the filter leaves it out.
    let nested = Set(goals.flatMap { goal in visible.contains(goal.key) || known[goal.key] != nil ? goal.value.workers.map(\.sid).filter(visible.contains) : [] })
    let context = goals.filter { !visible.contains($0.key) && known[$0.key] != nil && $0.value.workers.contains { visible.contains($0.sid) } }.compactMap { known[$0.key] }
    let top = Self.sorted(shown.filter { !nested.contains($0.id) } + context)
    let agents = Array(Set(pool.map(\.agent.rawValue))).sorted { a, b in (pool.firstIndex { $0.agent.rawValue == a } ?? 0) < (pool.firstIndex { $0.agent.rawValue == b } ?? 0) }
    VStack(spacing: 0) {
      if state.phase != .online { status(state) }
      if let text = model.banners[computer.id] { Notice(text: text) { model.banners[computer.id] = nil } }
      if let wait = model.creating, wait.host == computer.id {
        CreateProgress(started: wait.started, browse: nil) { model.stopCreating("已停止等待；电脑可能已创建会话，请先查看列表再重试。") }
      }
      if !all.isEmpty { filters(current.count, old.count, agents) }
      ScrollView {
        LazyVStack(spacing: 0) {
          HostSummary(computer: computer)
          GoalPanel(computer: computer, board: board) { open($0) }
          let items = Self.items(top, collapsed: prefs.collapsed)
          if items.isEmpty {
            Text(all.isEmpty ? "还没有会话，点右上角 ＋ 在项目目录中创建。" : archived ? "归档中没有符合条件的会话。" : "当前项目与筛选下没有会话。")
              .font(Theme.sub).foregroundStyle(Theme.textDim).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 40)
          }
          ForEach(items) { item in
            switch item {
            case .project(let project, let collapsed): header(project, collapsed: collapsed).padding(.top, Theme.Space.md)
            case .session(let session, let last): cell(session, last: last, stale: state.phase != .online, goal: goals[session.id], known: known, visible: visible)
            }
          }
          if archived, next != nil || loading {
            Button { more() } label: { Text(loading ? "正在读取…" : "显示更多归档").font(Theme.meta).foregroundStyle(Theme.textFaint).frame(maxWidth: .infinity).padding(.vertical, Theme.Space.lg) }
              .buttonStyle(.plain).disabled(loading)
          }
        }
        .padding(Theme.Space.lg).padding(.bottom, 32 - Theme.Space.lg)
        .frame(maxWidth: 920).frame(maxWidth: .infinity)
      }
      .scrollDismissesKeyboard(.interactively)
      .refreshable { computer.connect(); computer.wake(); try? await Task.sleep(for: .milliseconds(600)) }
    }
    .background(Theme.bg)
    .navigationTitle(computer.paired.host.name).navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) { HostTitle(name: computer.paired.host.name) }
      ToolbarItemGroup(placement: .topBarTrailing) {
        Button { model.push(.create(host: computer.id, cwd: current.first?.cwd)) } label: { Image(systemName: "plus").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.accent) }
          .disabled(model.creating != nil).accessibilityLabel("新建会话")
        if computer.has("agent.accounts.v1") || computer.has("orchestration.snapshot.v1") {
          Button { tools = true } label: { Image(systemName: "ellipsis.circle").font(.system(size: 17)).foregroundStyle(Theme.accent) }.accessibilityLabel("更多主机功能")
        }
      }
    }
    .sheet(isPresented: $tools) { toolsSheet }
    .sheet(item: $deleting) { session in
      SheetScaffold(title: "删除会话") {
        SheetNote(text: "删除会结束电脑上的 Prospero 会话并释放 Agent 占用。只想从当前列表移走时，请使用归档。")
        ActionRow(label: "结束并删除", detail: ["done", "died"].contains(session.status.rawValue) ? "删除电脑端持久化记录，并从手机列表隐藏" : "结束电脑端会话进程，并从手机列表隐藏", symbol: "trash", destructive: true) {
          deleting = nil
          // Deleting has to end the agent the computer holds for it; a session only hidden would keep it busy there.
          computer.end(session.id)
          model.change(computer.id) { $0.deleted = ($0.deleted ?? []).union([session.id]) }
        }
      }
    }
    .sheet(item: $lifecycle) { target in
      LifecycleSheet(computer: computer, sid: target.session.id, archive: target.archive) {
        lifecycle = nil
        if !target.archive { open(target.session) }
      }
    }
    .sheet(item: $binding) { session in NativePicker(computer: computer, sid: session.id) { _ in open(session) } }
    .sheet(isPresented: Binding(get: { model.conflict != nil }, set: { if !$0 { model.conflict = nil } })) { ConflictSheet(title: model.conflict ?? "") }
    .task { await RunsFeed.of(computer).refresh() }
    .task(id: "\(archived)\(computer.isOnline)") {
      guard archived, computer.isOnline, computer.has("session.lifecycle.v1"), !loading else { return }
      next = nil; more()
    }
  }

  // MARK: What is shown

  /// What waits for an approval first, then what runs, then the newest.
  private static func sorted(_ sessions: [WireSession]) -> [WireSession] {
    func rank(_ session: WireSession) -> Int { session.status.rawValue == "waiting_approval" ? 0 : session.isBusy ? 1 : 2 }
    var seen = Set<String>()
    return sessions.filter { seen.insert($0.id).inserted }.sorted { (rank($0), $1.createdAt, $0.id) < (rank($1), $0.createdAt, $1.id) }
  }

  /// Projects in the order their first session comes, each followed by its sessions unless it is shut.
  private static func items(_ sessions: [WireSession], collapsed: Set<String>) -> [Item] {
    var projects: [Project] = [], places: [String: Int] = [:]
    for session in sessions {
      let path = RemoteWorkspace.normal(session.cwd.trimmingCharacters(in: .whitespaces))
      let place = places[path] ?? { projects.append(Project(path: path)); places[path] = projects.count - 1; return projects.count - 1 }()
      projects[place].sessions.append(session)
      if ["running", "starting", "waiting_approval", "waiting_input"].contains(session.status.rawValue) { projects[place].running += 1 }
      projects[place].pending += session.pending
    }
    return projects.flatMap { project -> [Item] in
      let shut = collapsed.contains(project.path)
      return [.project(project, collapsed: shut)] + (shut ? [] : project.sessions.enumerated().map { .session($1, last: $0 == project.sessions.count - 1) })
    }
  }

  /// The run each coordinating session leads, an active one before a finished one and the newer before the older,
  /// with the sessions that worked on its tasks.
  private static func goals(_ board: Orchestration) -> [String: Goal] {
    var runs: [String: Orchestration.Run] = [:]
    for run in board.runs {
      guard let sid = run.coordinatorSessionId else { continue }
      if let old = runs[sid], !(run.isActive && !old.isActive), !(run.isActive == old.isActive && (run.updatedAt ?? 0) > (old.updatedAt ?? 0)) { continue }
      runs[sid] = run
    }
    let tasks = Dictionary(board.tasks.map { ($0.id, $0) }) { $1 }
    return runs.mapValues { run in
      var workers: [String: (sid: String, title: String, status: String, started: Int64)] = [:]
      for dispatch in board.dispatches where dispatch.runId == run.id && dispatch.sessionId != run.coordinatorSessionId {
        guard let task = tasks[dispatch.taskId] else { continue }
        if let old = workers[dispatch.sessionId], old.started > dispatch.startedAt ?? 0 { continue }
        workers[dispatch.sessionId] = (dispatch.sessionId, task.title, task.status, dispatch.startedAt ?? 0)
      }
      return Goal(run: run, workers: workers.values.sorted { ($0.started, $0.sid) < ($1.started, $1.sid) })
    }
  }

  private static func word(_ session: WireSession) -> String {
    switch session.status.rawValue {
    case "starting": "启动中"; case "running": "运行中"; case "waiting_approval": "待审批"; case "waiting_input": "待回答"
    case "idle": "空闲就绪"; case "completed": "运行完毕"; case "done": "会话结束"; case "died": "已退出"
    default: session.isOver ? "会话结束" : "空闲就绪"
    }
  }
  /// Waiting for an approval is the one state that waits for the user, so it is red here; idle is ready, so blue.
  private static func tint(_ session: WireSession) -> Color {
    switch session.status.rawValue { case "waiting_approval": Theme.danger; case "idle": Theme.accent; default: Theme.status(session.status.rawValue) }
  }

  // MARK: Pieces

  private func status(_ state: LinkState) -> some View {
    let failed = state.phase == .failed
    let text = switch state.phase { case .connecting: "连接中…"; case .reconnecting: "重连中…"; case .failed: Words.trouble(computer) ?? "连接失败"; default: "未连接" }
    return VStack(alignment: .leading, spacing: 4) {
      Text(text).font(Theme.sub).lineHeight(.exact(points: 18)).foregroundStyle(failed ? Theme.danger : Theme.textDim).lineLimit(failed ? 3 : 1)
      if failed || state.phase == .reconnecting {
        Button("重试") { computer.connect(); computer.wake() }.font(.system(size: 13)).foregroundStyle(Theme.accent).buttonStyle(PressFade())
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Theme.Space.lg).padding(.vertical, Theme.Space.md)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
  }

  private func filters(_ current: Int, _ old: Int, _ agents: [String]) -> some View {
    ScrollView(.horizontal) {
      HStack(spacing: Theme.Space.sm) {
        chip("当前 \(current)", on: !archived) { archived = false; agent = nil }
        chip("归档 \(old)", on: archived) { archived = true; agent = nil }
        if agents.count > 1 {
          chip("所有 Agent", on: agent == nil) { agent = nil }
          ForEach(agents, id: \.self) { name in chip(name, on: agent == name) { agent = name } }
        }
      }
      .padding(.horizontal, Theme.Space.lg).padding(.vertical, Theme.Space.md)
    }
    .scrollIndicators(.hidden)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
  }
  private func chip(_ label: String, on: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(label).font(.system(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(on ? Theme.text : Theme.textDim)
        .padding(.horizontal, Theme.Space.md).frame(minHeight: 36).background(on ? Theme.accentDim : Theme.surface, in: Capsule()).contentShape(Capsule())
    }
    .buttonStyle(.plain).accessibilityAddTraits(on ? [.isSelected] : [])
  }

  private func header(_ project: Project, collapsed: Bool) -> some View {
    let name = Words.name(project.path).isEmpty ? project.path : Words.name(project.path), open = !collapsed && !project.sessions.isEmpty
    let shape = UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.lg, bottomLeadingRadius: open ? 0 : Theme.Radius.lg, bottomTrailingRadius: open ? 0 : Theme.Radius.lg, topTrailingRadius: Theme.Radius.lg, style: .continuous)
    return SwipeRow(actions: [SwipeAction(id: "create-session", label: "新会话", symbol: "plus", color: Theme.accent) { model.creating = nil; model.push(.create(host: computer.id, cwd: project.path)) }]) {
      Button { model.change(computer.id) { if !$0.collapsed.insert(project.path).inserted { $0.collapsed.remove(project.path) } } } label: {
        HStack(spacing: Theme.Space.sm) {
          FolderGlyph(open: !collapsed, size: 17, color: Theme.accent).frame(width: 30, height: 30).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 9))
          VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
            Text(project.path).font(Theme.meta).foregroundStyle(Theme.textFaint).lineLimit(1)
          }.frame(maxWidth: .infinity, alignment: .leading)
          if project.pending > 0 { Text("\(project.pending) 待处理").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.warn) }
          else if project.running > 0 { Text("\(project.running) 运行").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.success) }
          Text("\(project.sessions.count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.textDim).frame(minWidth: 20, alignment: .trailing)
          Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.system(size: 10.5)).foregroundStyle(Theme.textFaint)
        }
        .padding(.horizontal, Theme.Space.md).padding(.vertical, Theme.Space.sm).frame(minHeight: 66)
      }
      .buttonStyle(PressRow(fill: Theme.surface))
      .accessibilityLabel("\(name) 项目，\(project.sessions.count) 个会话；左滑可新建会话").accessibilityValue(collapsed ? "已折叠" : "已展开")
    }
    .clipShape(shape).overlay { shape.strokeBorder(Theme.border, lineWidth: Theme.hairline) }
  }

  private func cell(_ session: WireSession, last: Bool, stale: Bool, goal: Goal?, known: [String: WireSession], visible: Set<String>) -> some View {
    let shape = UnevenRoundedRectangle(bottomLeadingRadius: last ? Theme.Radius.lg : 0, bottomTrailingRadius: last ? Theme.Radius.lg : 0, style: .continuous)
    let workers = (goal?.workers ?? []).compactMap { link in visible.contains(link.sid) ? known[link.sid].map { Worker(session: $0, title: link.title, status: link.status) } : nil }
    let attention = ["waiting_approval", "waiting_input"].contains(session.status.rawValue), color = stale ? Theme.textFaint : Self.tint(session)
    return VStack(spacing: 0) {
      SwipeRow(actions: swipes(session)) {
        Button { open(session) } label: {
          VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.Space.sm) {
              StatusDot(color: color, size: 8)
              Text(session.title).font(Theme.body).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
              Text(goal != nil ? "Goal 编排者" : session.kind == .structured ? "对话" : "终端").font(Theme.meta).foregroundStyle(goal != nil ? Theme.accent : Theme.textDim)
                .padding(.horizontal, 6).padding(.vertical, 2).background(goal != nil ? Theme.accentBg : Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm)).fixedSize()
              Text(Self.word(session) + (stale ? "(离线前)" : "")).font(.system(size: 12, weight: .semibold)).foregroundStyle(color).fixedSize()
            }
            if let preview = session.preview, !preview.isEmpty {
              Text(preview).font(Theme.sub).lineHeight(.exact(points: 18)).foregroundStyle(Theme.textDim).lineLimit(2).multilineTextAlignment(.leading)
            }
            Text(session.pending > 0 ? "⚠︎ \(session.pending) 项待处理" : [session.agent.rawValue, session.accountName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
              .font(Theme.meta).foregroundStyle(Theme.textFaint).lineLimit(1)
          }
          .padding(Theme.Space.lg).frame(maxWidth: .infinity, alignment: .leading)
          .overlay { if attention { Rectangle().strokeBorder(Theme.warn, lineWidth: 1) } }
        }
        .buttonStyle(PressRow(fill: Theme.surface))
      }
      if let children = session.subagents, !children.isEmpty {
        line
        ForEach(children) { child in
          line
          childRow(name: child.name, status: Self.childWord(child.status), lit: ["running", "starting"].contains(child.status), rail: ["running", "starting"].contains(child.status) ? Theme.accent : Theme.textFaint, preview: [child.preview, child.task].compactMap { $0 }.first { !$0.isEmpty }) {
            model.creating = nil
            model.push(.subagent(host: computer.id, sid: session.id, agent: child.id))
          }.accessibilityLabel("查看子 Agent \(child.name)")
        }
      }
      if let goal, !workers.isEmpty {
        let active = goal.run.isActive, shown = workersShown[goal.run.id] ?? active
        line
        Button { workersShown[goal.run.id] = !shown } label: {
          HStack(spacing: 8) {
            Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 12)).foregroundStyle(active ? Theme.accent : Theme.textDim)
            Text(active ? "Goal 工作会话" : "已完成 Goal 会话").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textDim).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text("\(workers.count)").font(.system(size: 10)).monospacedDigit().foregroundStyle(Theme.textFaint)
            Image(systemName: shown ? "chevron.down" : "chevron.right").font(.system(size: 10)).foregroundStyle(Theme.textFaint)
          }
          .padding(.leading, 31).padding(.trailing, Theme.Space.lg).padding(.vertical, 8).frame(minHeight: 44)
        }
        .buttonStyle(PressRow(fill: Theme.surface))
        .accessibilityLabel("\(active ? "进行中" : "已完成") Goal 的 \(workers.count) 个关联会话").accessibilityValue(shown ? "已展开" : "已折叠")
        if shown {
          line
          ForEach(workers) { worker in
            let busy = worker.session.isBusy, delivered = worker.status == "done"
            let label = delivered ? "已交付" : worker.status == "failed" ? "失败" : Self.word(worker.session)
            line
            SwipeRow(actions: swipes(worker.session)) {
              childRow(name: worker.title, status: label, lit: busy || delivered, rail: busy ? Theme.accent : delivered ? Theme.success : Theme.textFaint, preview: worker.session.title) { open(worker.session) }
                .accessibilityLabel("打开 Goal 工作会话：\(worker.title)，\(label)")
            }
          }
        }
      }
    }
    .background(Theme.surface)
    .clipShape(shape)
    // The cell is closed on its sides and below; above it is the line of what comes before.
    .overlay { shape.strokeBorder(Theme.border, lineWidth: Theme.hairline).mask(alignment: .bottom) { Rectangle().padding(.top, Theme.hairline) } }
  }

  private var line: some View { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }

  private func childRow(name: String, status: String, lit: Bool, rail: Color, preview: String?, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 9) {
        Circle().fill(rail).frame(width: 6, height: 6)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 8) {
            Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(status).font(.system(size: 9.5)).foregroundStyle(lit ? Theme.accent : Theme.textFaint)
          }
          if let preview { Text(preview).font(.system(size: 10.5)).foregroundStyle(Theme.textDim).lineLimit(1) }
        }
        Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Theme.textFaint)
      }
      .padding(.leading, 31).padding(.trailing, Theme.Space.lg).padding(.vertical, 8).frame(minHeight: 52)
    }
    .buttonStyle(PressRow(fill: Theme.surface))
  }
  private static func childWord(_ status: String) -> String {
    switch status {
    case "starting": "启动中"; case "running": "工作中"; case "waiting_input": "待回答"; case "idle": "可对话"
    case "completed": "已完成"; case "failed": "失败"; case "stopped": "已停止"; default: status
    }
  }

  private func swipes(_ session: WireSession) -> [SwipeAction] {
    let old = session.isArchived, resumable = session.kind == .structured || ["claude", "codex", "pi", "agy"].contains(session.agent.rawValue)
    return [
      SwipeAction(id: "toggle-archive", label: old ? (resumable ? "继续" : "历史") : "归档", symbol: "archivebox", color: Theme.warn) {
        if old, !resumable { open(session) } else if old, NativePicker.needed(session, computer) { binding = session } else { lifecycle = Lifecycle(session: session, archive: !old) }
      },
      SwipeAction(id: "open-files", label: "文件", symbol: "doc.on.doc", color: Theme.accent) { model.creating = nil; model.push(.files(host: computer.id, sid: session.id, path: "")) },
      SwipeAction(id: "end-session", label: "删除", symbol: "trash", color: Theme.danger) { deleting = session },
    ]
  }

  private var toolsSheet: some View {
    SheetScaffold(title: computer.paired.host.name) {
      ActionRow(label: "个人 Bot 助理", detail: "永续主对话、主动长期记忆与后台定时提醒", symbol: "bubble.left.and.text.bubble.right") { go { model.tab = .assistant } }
      if computer.has("terminal.remote.v1") || ["macos", "darwin", "windows", "win32", "linux"].contains(computer.info?.platform?.lowercased() ?? "") {
        ActionRow(label: "远程终端", detail: "新建或返回电脑终端，支持 Ctrl、Option 和方向键", symbol: "terminal") { go { model.tab = .terminals } }
      }
      if computer.has("agent.accounts.v1") {
        ActionRow(label: "账号与模型源", detail: "Codex 与 Claude Code 独立登录环境，可共享同一项目目录", symbol: "square.stack.3d.up") { go { model.push(.accounts(host: computer.id)) } }
      }
      if computer.has("orchestration.snapshot.v1") {
        ActionRow(label: "任务编排", detail: computer.has("orchestration.manual.v1") ? "手工创建 Run、任务依赖并指定 worker" : "查看 Run、worker 与人工 Gate", symbol: "point.3.connected.trianglepath.dotted") { go { model.tab = .orchestration } }
      }
    }
  }
  private func go(_ then: @escaping () -> Void) { tools = false; model.creating = nil; then() }

  // MARK: Doing

  /// Going to another session gives up the wait for the one being made, as the progress card says.
  private func open(_ session: WireSession) {
    model.creating = nil
    model.opened(computer.id, session.id)
    model.push(session.kind == .pty ? .terminal(host: computer.id, sid: session.id) : .session(host: computer.id, sid: session.id))
  }

  private func more() {
    guard !loading, computer.isOnline else { return }
    loading = true
    Task {
      defer { loading = false }
      do { next = try await computer.history(after: next).next } catch { model.banners[computer.id] = Words.error(error) }
    }
  }
}

/// The computer's name in the bar of its page and of the form on it, in the old app's weight.
struct HostTitle: View {
  var name: String
  var body: some View { Text(name).font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader) }
}

/// What a page has to say once, on the warning color; a touch takes it away.
struct Notice: View {
  var text: String
  var close: () -> Void
  var body: some View {
    Button(action: close) {
      Text(text + "(点击关闭)").font(.system(size: 12)).foregroundStyle(Theme.warn).multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Theme.Space.lg).padding(.vertical, Theme.Space.sm).background(Theme.warnBg)
    }.buttonStyle(.plain)
  }
}

/// The wait for the computer, said plainly: what was sent, for how long, and that leaving does not undo it.
struct CreateProgress: View {
  var started: Date
  /// Leaves the form for the list; nil where the list is already shown.
  var browse: (() -> Void)?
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
          .font(.system(size: 12)).lineHeight(.exact(points: 18)).foregroundStyle(Theme.textDim).padding(.top, Theme.Space.sm)
        HStack(spacing: Theme.Space.sm) {
          Spacer(minLength: 0)
          if let browse {
            Button(action: browse) { Text("查看会话列表").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent).padding(.horizontal, Theme.Space.sm).frame(minHeight: 44) }
              .buttonStyle(PressRow(radius: Theme.Radius.sm))
          }
          Button(action: stop) { Text("停止等待").font(.system(size: 13)).foregroundStyle(Theme.textDim).padding(.horizontal, Theme.Space.sm).frame(minHeight: 44) }
            .buttonStyle(PressRow(radius: Theme.Radius.sm)).accessibilityHint("停止手机等待，不撤销电脑上的创建请求")
        }
      }
      .padding(.horizontal, Theme.Space.md).padding(.top, 10)
      .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
      .padding(.horizontal, Theme.Space.md).padding(.vertical, Theme.Space.sm)
    }
  }
}

/// Said when a conversation cannot be taken up because the computer is writing to it.
struct ConflictSheet: View {
  var title: String
  var body: some View {
    SheetScaffold(title: "电脑正在使用这条对话") {
      SheetNote(text: "「\(title.isEmpty ? "Codex 对话" : title)」当前由电脑端占用。Codex 暂不支持两个进程同时写入同一条对话，请先在电脑端关闭该任务后再接回。")
    }
  }
}

/// The machine in one card: connected or not, how fast, how much memory is free, and for each subscription
/// how much of its tightest limit is left. A touch opens the details.
private struct HostSummary: View {
  var computer: Computer
  @State private var usage: WireUsage?
  @State private var open = false
  @State private var now = Date()
  /// What was last read of each computer, so that coming back does not show an empty card first.
  @MainActor private static var known: [String: WireUsage] = [:]

  var body: some View {
    if let info = computer.info {
      let online = computer.isOnline, way: String? = { if case .online(let relay) = computer.state { relay ? "中继" : "直连" } else { nil } }()
      let accounts = (usage?.accounts ?? []).filter { $0.source != "api" }.sorted { Self.tightest($0) > Self.tightest($1) }
      let harness = online && computer.has("agent.deepseek-harness.v1") && !accounts.contains { $0.agent.rawValue == "deepseek" }
      Button { open = true; now = Date() } label: {
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 7) {
            StatusDot(color: online ? Theme.success : Theme.textFaint, size: 7)
            Text((online ? "已连接" : "未连接") + (online ? (computer.latency.map { " · \($0)ms" } ?? "") + (way.map { " · " + $0 } ?? "") : ""))
              .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if let free = info.memFree, let total = info.memTotal, total > 0 { Text(Self.bytes(free) + " 可用").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.textFaint).lineLimit(1) }
            Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.textFaint)
          }
          if !accounts.isEmpty || harness {
            Flow(spacing: 6) {
              ForEach(accounts.prefix(3), id: \.self) { account in
                let left = Self.top(account).map { Self.left($0.utilization) }
                pill(account.agent.rawValue, left.map { "\($0)%" } ?? (account.available ? "无限流" : "—"), left.map(Self.tone) ?? Theme.textFaint)
              }
              if harness { pill("deepseek", nil, Theme.textFaint) }
            }
          }
        }
        .padding(.horizontal, Theme.Space.md).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
      }
      .buttonStyle(PressRow(radius: 16, fill: Theme.surface))
      .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
      .accessibilityLabel("查看机器状态与订阅额度详情")
      .sheet(isPresented: $open) { details(info, accounts, harness: harness, way: way) }
      // The limits are counted in hours; once a minute is far faster than they change.
      .task(id: online) {
        usage = usage ?? Self.known[computer.id]
        while online, !Task.isCancelled {
          if let found = try? await computer.usage() { usage = found; Self.known[computer.id] = found }
          try? await Task.sleep(for: .seconds(60))
          now = Date()
        }
      }
    }
  }

  private func pill(_ agent: String, _ value: String?, _ color: Color) -> some View {
    HStack(spacing: 5) {
      AgentGlyph(agent: agent, size: 12)
      Text(agent).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textDim)
      if let value { Text(value).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(color) }
    }
    .padding(.horizontal, 8).padding(.vertical, 4).background(Theme.surfaceRaised, in: Capsule())
  }

  private func details(_ info: HostInfo, _ accounts: [UsageAccount], harness: Bool, way: String?) -> some View {
    SheetScaffold(title: "这台机器") {
      SheetRow(label: "名称", value: info.name)
      if let platform = info.platform { SheetRow(label: "系统", value: platform + (info.osVersion.map { " " + $0 } ?? "")) }
      if let arch = info.arch { SheetRow(label: "架构", value: arch) }
      if let cpus = info.cpus { SheetRow(label: "CPU", value: "\(cpus) 核") }
      if let total = info.memTotal { SheetRow(label: "内存", value: info.memFree != nil && total > 0 ? "\(Self.bytes(info.memFree ?? 0)) 可用 / \(Self.bytes(total))" : Self.bytes(total)) }
      if let load = info.loadAvg, !load.isEmpty { SheetRow(label: "负载", value: load.map { String(format: "%.2f", $0) }.joined(separator: "  ")) }
      if let uptime = info.uptimeSec { SheetRow(label: "开机", value: Self.lasted(uptime)) }
      if let started = info.daemonStartedAt { SheetRow(label: "daemon 运行", value: Self.lasted(now.timeIntervalSince1970 - Double(started) / 1000)) }
      SheetRow(label: "daemon 版本", value: "\(info.daemonVersion) · 协议 v\(info.protocolVersion)")
      if computer.isOnline, let way { SheetRow(label: "当前路径", value: way) }
      if let kept = info.tmuxManaged { SheetRow(label: "会话托管", value: kept ? "tmux(daemon 重启不丢)" : "直接托管(重启即结束)") }
      Text("Code Agent").font(Theme.sub).foregroundStyle(Theme.textFaint).padding(.top, Theme.Space.xl).padding(.bottom, Theme.Space.xs)
      if accounts.isEmpty, !harness {
        note(computer.isOnline ? usage?.reason ?? "还没有对话型会话 —— 用量要有会话才问得到。" : "未连接。")
      }
      ForEach(accounts, id: \.self) { account in
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
          head(account.agent.rawValue, account.source == "api" ? "API Profile" : (account.subscription ?? "").isEmpty ? (account.source == "subscription" ? "ChatGPT 订阅" : "来源未知") : (account.subscription ?? "") + " 订阅")
          if account.windows.isEmpty {
            note(account.reason ?? (account.source == "api" ? "API Profile 按 API 用量计费，不提供订阅限流窗口。" : "Codex 暂未提供套餐限流窗口。开始一次 Codex 对话后再刷新。"))
          }
          ForEach(account.windows, id: \.label) { window in
            let left = Self.left(window.utilization), tint = Self.tone(left)
            VStack(alignment: .leading, spacing: 4) {
              HStack(spacing: 6) {
                Text(window.label).font(Theme.sub).foregroundStyle(Theme.textDim)
                Spacer(minLength: 0)
                Text("已用 \(Int(window.utilization.rounded()))% · 剩 \(left)%").font(Theme.meta).monospacedDigit().foregroundStyle(tint)
              }
              GeometryReader { box in
                Capsule().fill(Theme.surfaceRaised).overlay(alignment: .leading) { Capsule().fill(tint).frame(width: box.size.width * Double(left) / 100) }
              }.frame(height: 4)
              if let resets = window.resetsAt, let text = Self.until(resets, now), !text.isEmpty { Text(text).font(Theme.meta).foregroundStyle(Theme.textFaint) }
            }
          }
          if let input = account.inputTokens {
            Text("\(input.formatted()) 入 / \((account.outputTokens ?? 0).formatted()) 出" + (account.costUsd.flatMap { $0 > 0 ? String(format: " · $%.4f", $0) : nil } ?? "")).font(Theme.meta).foregroundStyle(Theme.textFaint)
          }
        }.padding(.vertical, Theme.Space.md)
      }
      if harness {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
          head("deepseek", "Harness")
          note("本机 DeepSeek Harness 已接入；模型、API Key 与额度由 dsh 对应的模型服务商管理。")
        }.padding(.vertical, Theme.Space.md)
      }
    }
  }
  private func head(_ agent: String, _ badge: String) -> some View {
    HStack(spacing: Theme.Space.sm) {
      AgentGlyph(agent: agent, size: 17).frame(width: 30.6, height: 30.6)
        .background(Agents.color(agent).opacity(0.133), in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
      Text(agent).font(Theme.body).foregroundStyle(Theme.text)
      Text(badge.uppercased()).font(Theme.meta).foregroundStyle(Theme.textDim).padding(.horizontal, 6).padding(.vertical, 1).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }
  }
  private func note(_ text: String) -> some View {
    Text(text).font(Theme.sub).lineHeight(.exact(points: 19)).foregroundStyle(Theme.textDim).padding(.vertical, Theme.Space.sm).frame(maxWidth: .infinity, alignment: .leading)
  }

  private static func top(_ account: UsageAccount) -> UsageWindow? { account.windows.max { $0.utilization < $1.utilization } }
  private static func tightest(_ account: UsageAccount) -> Double { top(account)?.utilization ?? -1 }
  /// The computer tells how much is used; the bars show what is left, from 100 down to 0.
  private static func left(_ used: Double) -> Int { max(0, min(100, Int((100 - used).rounded()))) }
  private static func tone(_ left: Int) -> Color { left < 15 ? Theme.danger : left < 35 ? Theme.warn : Theme.accent }
  /// "16.0 GB", "742 MB": one decimal from gigabytes up, none below.
  private static func bytes(_ count: Double) -> String {
    guard count.isFinite, count >= 0 else { return "—" }
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = count, unit = 0
    while value >= 1024, unit < units.count - 1 { value /= 1024; unit += 1 }
    return unit >= 3 ? String(format: "%.1f %@", value, units[unit]) : "\(Int(value.rounded())) \(units[unit])"
  }
  /// The two largest measures only: "3 天 4 小时", "2 小时 5 分", "40 秒".
  private static func lasted(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "—" }
    let whole = Int(seconds)
    if whole < 60 { return "\(whole) 秒" }
    let days = whole / 86400, hours = whole % 86400 / 3600, minutes = whole % 3600 / 60
    var parts: [String] = []
    if days > 0 { parts.append("\(days) 天") }
    if hours > 0 { parts.append("\(hours) 小时") }
    if minutes > 0, days == 0 { parts.append("\(minutes) 分") }
    return parts.prefix(2).joined(separator: " ")
  }
  private static func until(_ iso: String, _ now: Date) -> String? {
    let plain = ISO8601DateFormatter(), fine = ISO8601DateFormatter()
    fine.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = plain.date(from: iso) ?? fine.date(from: iso) else { return nil }
    let left = date.timeIntervalSince(now)
    return left <= 0 ? "即将重置" : lasted(left) + "后重置"
  }
}

/// The goals being worked on now, with the decisions that wait for a person.
private struct GoalPanel: View {
  var computer: Computer
  var board: Orchestration
  var open: (WireSession) -> Void
  @Environment(AppModel.self) private var model
  @State private var typed: [String: String] = [:]

  var body: some View {
    let active = board.runs.filter(\.isActive), ids = Set(active.map(\.id))
    let waiting = Dictionary(grouping: board.gates.filter { $0.status == "pending" && ids.contains($0.runId) }, by: \.runId)
    // Those with a decision waiting first, then the newest.
    let ordered = active.sorted { a, b in
      let gateA = waiting[a.id] != nil, gateB = waiting[b.id] != nil
      return gateA != gateB ? gateA : (b.updatedAt ?? 0, a.id) < (a.updatedAt ?? 0, b.id)
    }
    let shown = ordered.prefix(3), rest = ordered.dropFirst(3)
    if !ordered.isEmpty {
      VStack(alignment: .leading, spacing: Theme.Space.sm) {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.sm) {
          Text("Goal 编排").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
          Spacer(minLength: 0)
          Text("\(ordered.count) 个进行中 · \(waiting.values.reduce(0) { $0 + $1.count }) 个待处理 Gate").font(Theme.meta).foregroundStyle(Theme.accent).multilineTextAlignment(.trailing)
        }
        ForEach(shown) { run in
          let tasks = board.tasks.filter { $0.runId == run.id }, done = tasks.filter { $0.status == "done" }.count
          let busy = tasks.filter { ["dispatched", "blocked"].contains($0.status) }.count
          let lead = run.coordinatorSessionId.flatMap { computer.sessions[$0] }
          VStack(spacing: 0) {
            Button { if let lead { open(lead) } } label: {
              HStack(spacing: Theme.Space.sm) {
                VStack(alignment: .leading, spacing: 3) {
                  Text(run.objective).font(.system(size: 13, weight: .semibold)).lineHeight(.exact(points: 18)).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                  Text("任务 \(done)/\(tasks.count) 已完成" + (busy > 0 ? " · \(busy) 处理中" : "")).font(Theme.meta).foregroundStyle(Theme.textDim)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if run.coordinatorSessionId != nil { Image(systemName: "chevron.right").font(.system(size: 11.5)).foregroundStyle(Theme.textFaint) }
              }
              .padding(.horizontal, Theme.Space.md).padding(.vertical, Theme.Space.sm).frame(minHeight: 62)
            }
            .buttonStyle(PressRow()).disabled(lead == nil).accessibilityLabel("打开 Goal 协调者会话")
            ForEach(waiting[run.id] ?? []) { gate in
              Rectangle().fill(Theme.border).frame(height: Theme.hairline)
              VStack(alignment: .leading, spacing: Theme.Space.sm) {
                Text(gate.question).font(.system(size: 13, weight: .semibold)).lineHeight(.exact(points: 18)).foregroundStyle(Theme.text)
                if let options = gate.options, !options.isEmpty {
                  Flow(spacing: Theme.Space.sm) {
                    ForEach(options, id: \.self) { option in
                      Button { resolve(gate.id, option) } label: { Text(option).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent).padding(.horizontal, Theme.Space.md).frame(minHeight: 34) }
                        .buttonStyle(PressRow(radius: 17, fill: Theme.surface)).accessibilityLabel("选择 \(option)")
                    }
                  }
                } else {
                  let text = (typed[gate.id] ?? "").trimmingCharacters(in: .whitespaces)
                  HStack(spacing: Theme.Space.sm) {
                    TextField("", text: Binding(get: { typed[gate.id] ?? "" }, set: { typed[gate.id] = $0 }), prompt: Text("输入决定").foregroundStyle(Theme.textFaint))
                      .font(.system(size: 13)).foregroundStyle(Theme.text).tint(Theme.accent)
                      .padding(.horizontal, Theme.Space.md).frame(minHeight: 38).background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                      .accessibilityLabel("输入 Gate 决定")
                    Button { resolve(gate.id, text) } label: {
                      Text("确认").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.accent).frame(minWidth: 54, minHeight: 38).background(Theme.accentDim, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                    }.buttonStyle(PressFade()).disabled(text.isEmpty)
                  }
                }
              }
              .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading).background(Theme.warnBg)
            }
          }
          .background(Theme.surfaceRaised).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
        if !rest.isEmpty {
          let gates = rest.reduce(0) { $0 + (waiting[$1.id]?.count ?? 0) }
          Button { model.creating = nil; model.tab = .orchestration } label: {
            HStack(spacing: Theme.Space.sm) {
              VStack(alignment: .leading, spacing: 2) {
                Text("查看全部 Agent 编排").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.accent)
                Text("另有 \(rest.count) 个 Run 未显示" + (gates > 0 ? " · \(gates) 个待处理 Gate" : "")).font(Theme.meta).foregroundStyle(Theme.textDim)
              }.frame(maxWidth: .infinity, alignment: .leading)
              Image(systemName: "chevron.right").font(.system(size: 11.5)).foregroundStyle(Theme.textFaint)
            }
            .padding(.horizontal, Theme.Space.md).frame(minHeight: 52)
          }
          .buttonStyle(PressRow(radius: Theme.Radius.md, fill: Theme.accentBg))
          .accessibilityLabel("打开 Agent 编排中心；另有 \(rest.count) 个 Run 未显示")
        }
      }
      .padding(Theme.Space.md).card(Theme.Radius.lg)
    }
  }

  private func resolve(_ gate: String, _ decision: String) {
    Task {
      do { try await RunsFeed.of(computer).send("gate.resolve", ["gateId": .string(gate), "decision": .string(decision)], operation: false) }
      catch { model.banners[computer.id] = Words.error(error) }
    }
  }
}
