import ProsperoKit
import SwiftUI

/// A conversation with an agent, or with one of its subagents, laid out as the app before this one
/// (`apps/mobile/src/app/host/[hostId]/session/[sid].tsx` and `components/ChatView.tsx`).
struct SessionScreen: View {
  var computer: Computer
  var sid: String
  var agent: String?
  /// Held somewhere else, such as Feishu: nothing is sent from here.
  var readOnly = false
  /// An assistant's conversation: only what is said, its own empty page, progress line and field.
  var assistant: BotChat?
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @Environment(\.isPresented) private var pushed
  @State private var feed: ChatFeed?
  @State private var sub = ChatLog()
  @State private var position = ScrollPosition(edge: .bottom)
  @State private var atEnd = true
  /// Stays at the end while new text arrives, until the user scrolls away.
  @State private var following = true
  /// Something arrived while the user was reading further up.
  @State private var unread = false
  @State private var dragged = false
  /// Nil when the conversation is not being searched.
  @State private var search: String?
  @State private var kept = Kept()
  /// The conversation as it is drawn. An answer arrives in hundreds of small pieces a second, and drawing
  /// after each one keeps the page from doing anything else; it is drawn some thirty times a second.
  @State private var log = ChatLog()
  @State private var sheet: SessionSheet?
  /// The sheet to show once the one that is up has gone: one put straight in the place of another came up
  /// as the system's own sheet, over a page that was pushed back and blank.
  @State private var next: SessionSheet?
  @State private var failure: Failure?
  @State private var branching = false
  /// The quota that is nearest to its end, asked for once.
  @State private var tightest: UsageWindow?
  @FocusState private var searching: Bool

  /// What the computer said last about the model, the mode and the approvals. The state it sends when a
  /// conversation is opened leaves them out, and the chips under the field must not come and go.
  @State private var controls: AgentControls?
  @State private var approvals: String?
  /// A sub-agent as its own history describes it, for a computer that does not list sub-agents with the session.
  @State private var told: SubagentInfo?

  private var session: WireSession? {
    guard var found = computer.sessions[sid] else { return nil }
    if found.agentControls == nil { found.agentControls = controls }
    if found.approvalPolicy == nil { found.approvalPolicy = approvals }
    return found
  }
  private var subagent: SubagentInfo? { agent.flatMap { id in session?.subagents?.first { $0.id == id } ?? (told?.id == id ? told : nil) } }
  /// A bot's thread is shown inside the bot's own page, which has its header.
  private var embedded: Bool { readOnly || computer.bots?.contains { $0.threads.contains { $0.sessionId == sid } } == true }
  private var scale: Double { model.settings.chatSize / 15 }

  /// What the agent is doing, when it is doing something or waits for the user.
  private var working: String? {
    if agent != nil { return subagent.flatMap { ["running", "starting", "waiting_input"].contains($0.status) ? $0.status : nil } }
    guard let session, !session.isArchived else { return nil }
    return ["running", "starting", "waiting_approval", "waiting_input"].contains(session.status.rawValue) ? session.status.rawValue : nil
  }

  var body: some View {
    let session = session, rows = assistant == nil ? rows(session) : [], lines = assistant.map { BotLine.lines(log.items, title: $0.title) } ?? [], sending = agent == nil && search == nil ? feed?.sending ?? [] : []
    let root = session?.cwd, codex = session?.agent == .codex, working = working
    ScrollView {
      // Each row brings the room above it, which is not the same for all.
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(assistant == nil ? kept.shown : []) { one in
          ChatRowView(row: one.row, actions: actions, live: false, root: root, codex: codex, piece: one.piece).equatable()
            // The parts of one answer stand as close as its paragraphs do.
            .padding(.top, one.piece?.first == false ? 8 : 16)
        }
        ForEach(lines) { line in
          switch line {
          case .item(let item): ChatRowView(row: .item(item), actions: actions, live: false, root: nil).equatable().padding(.top, 16)
          case .reply(_, let text): BotReplyView(text: text, actions: actions).equatable().padding(.top, 16)
          }
        }
        if !sending.isEmpty { VStack(spacing: 4) { ForEach(sending) { item in SendingBubble(message: item, online: computer.isOnline) { feed?.dismissFailure(item.id) } } }.padding(.top, 17) }
        if assistant != nil {
          // What waits for the user says so itself.
          if working != nil, !lines.contains(where: \.waits) { BotWorkingLine { Haptics.medium(); computer.interrupt(sid) }.padding(.top, 16) }
        } else if let session, let working { WorkingLine(agent: session.agent.rawValue, status: working, stop: agent == nil ? { Haptics.medium(); computer.interrupt(sid) } : nil).padding(.top, !sending.isEmpty ? 4 : afterReply(rows) ? 10 : 16) }
      }
      .padding(.horizontal, 16).padding(.bottom, working == nil ? 36 : 20)
      .frame(maxWidth: 880).frame(maxWidth: .infinity)
      .environment(\.chatScale, scale)
      // Where the list rests is the list's own affair: the code and tables inside it scroll sideways from their start.
      .defaultScrollAnchor(nil, for: .initialOffset).defaultScrollAnchor(nil, for: .alignment).defaultScrollAnchor(nil, for: .sizeChanges)
    }
    .background(Theme.bg)
    .scrollPosition($position)
    .defaultScrollAnchor(.bottom, for: .initialOffset).defaultScrollAnchor(.bottom, for: .alignment)
    // Not for a change of size: with rows whose heights the list only guesses, holding on to the end made
    // it lay itself out without end. At its end the list is sent there each time the conversation grows.
    .scrollDismissesKeyboard(.interactively)
    .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height >= $0.contentSize.height - 60 } action: { _, now in atEnd = now; if now { unread = false; if !dragged { following = true } } }
    // As the old list: a finger on it stops the following at once, and where it comes to rest decides.
    .onScrollPhaseChange { before, phase in
      let was = before == .interacting || before == .decelerating
      dragged = phase == .interacting || phase == .decelerating
      if dragged { following = false } else if was { following = atEnd }
    }
    .onChange(of: stamp(rows) &+ sending.count &+ lines.count) { if following { position.scrollTo(edge: .bottom) } else { unread = true } }
    .overlay { empty(rows.isEmpty && lines.isEmpty && sending.isEmpty && working == nil) }
    .overlay(alignment: .bottom) {
      if unread, !atEnd {
        Button { following = true; unread = false; withAnimation { position.scrollTo(edge: .bottom) } } label: {
          Text("查看新内容 ↓").font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.bg).padding(.horizontal, 15).padding(.vertical, 8)
            .background(Theme.text, in: RoundedRectangle(cornerRadius: 18, style: .continuous)).shadow(color: .black.opacity(0.32), radius: 4, y: 3)
        }.buttonStyle(JumpPress()).padding(.bottom, 14).transition(.opacity).accessibilityLabel("跳到最新内容")
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) { bottom(session) }
    .safeAreaInset(edge: .top, spacing: 0) { top(session) }
    .environment(\.loadPicture) { path in
      guard let content = try? await computer.read(sid, path), !content.truncated, content.size <= 6 << 20 else { return nil }
      return await Self.decode(content.data)
    }
    .navigationTitle(subagent?.name ?? session?.title ?? "会话").navigationBarTitleDisplayMode(.inline)
    .toolbar(embedded ? .automatic : .hidden, for: .navigationBar)
    .background { if !embedded { SwipeBack() } }
    .sheet(item: $sheet, onDismiss: { if let following = next { next = nil; sheet = following } }) { which in sheets(which) }
    .failure($failure)
    .onAppear { if feed == nil { feed = computer.open(sid) }; model.opened(computer.id, sid) }
    .onDisappear { if let feed { computer.close(feed) }; feed = nil }
    .task(id: feed?.sid) {
      guard let feed else { return }
      log = feed.log
      while !Task.isCancelled {
        // Not under a finger nor while the list still glides: a list that grows then lays itself out without end.
        if !dragged, log.revision != feed.log.revision { log = feed.log }
        await Self.changed(feed, since: log.revision)
        try? await Task.sleep(for: .milliseconds(33))
      }
    }
    // The switcher puts another conversation in place of this one without making the page anew.
    // What is found is read from its end, as the conversation is.
    .onChange(of: search) { following = true; unread = false; position.scrollTo(edge: .bottom) }
    .onChange(of: sid) { _, now in
      if let feed { computer.close(feed) }
      feed = computer.open(now)
      sub = ChatLog(); kept.subs += 1; told = nil; search = nil; tightest = nil; following = true; unread = false
      controls = computer.sessions[now]?.agentControls; approvals = computer.sessions[now]?.approvalPolicy
      model.opened(computer.id, now)
      position.scrollTo(edge: .bottom)
    }
    .task(id: agent) { await follow() }
    .onChange(of: computer.sessions[sid]?.agentControls, initial: true) { _, now in if let now { controls = now } }
    .onChange(of: computer.sessions[sid]?.approvalPolicy, initial: true) { _, now in if let now { approvals = now } }
    .task(id: sid + (computer.isOnline ? "+" : "-")) {
      guard agent == nil, tightest == nil, computer.isOnline, let usage = try? await computer.usage(sid) else { return }
      tightest = usage.windows?.max { $0.utilization < $1.utilization }
    }
  }

  /// Decoded away from the main thread, so that a large picture does not stop the scrolling.
  private static func decode(_ data: Data) async -> UIImage? {
    await Task.detached(priority: .userInitiated) { UIImage(data: data)?.preparingForDisplay() }.value
  }

  // MARK: Above the conversation

  @ViewBuilder private func top(_ session: WireSession?) -> some View {
    VStack(spacing: 0) {
      if !embedded { header(session) }
      if !computer.isOnline { reconnect }
      if agent == nil, assistant == nil, let subagents = session?.subagents, !subagents.isEmpty { rail(subagents) }
      if search != nil { searchBar }
      if let session, session.isArchived, !readOnly {
        Button { sheet = .lifecycle(archive: false) } label: {
          Text("已归档 · 查看历史不会运行任务 · 点击继续对话").font(.system(size: 15.5)).foregroundStyle(Theme.accent).frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }.buttonStyle(PressRow(fill: Theme.surface))
      }
    }
  }

  private func header(_ session: WireSession?) -> some View {
    // Only whether there is another one to go to: the list itself is made when the switcher opens.
    let others = agent == nil ? computer.sessions.count : 0
    return HStack(spacing: 8) {
      if pushed {
        Button { dismiss() } label: { Image(systemName: "chevron.left").font(.system(size: 17.5, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 28, height: 28).contentShape(Rectangle().inset(by: -10)) }
          .buttonStyle(HeaderPress()).accessibilityLabel("返回项目会话列表")
      }
      Button { sheet = .switcher } label: {
        VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 5) {
            Text(subagent?.name ?? session?.title ?? "会话").font(.system(size: 15, weight: .semibold)).tracking(-0.2).foregroundStyle(Theme.text).lineLimit(1)
            if others > 1 { Image(systemName: "chevron.down").font(.system(size: 12.5)).foregroundStyle(Theme.textDim) }
          }
          if let session {
            HStack(spacing: 4) {
              Circle().fill(dot(session)).frame(width: 5, height: 5)
              HeaderLine(session: session, subagent: subagent, tightest: tightest)
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }
      .buttonStyle(PressFade()).disabled(others <= 1)
      .accessibilityLabel(others > 1 ? "当前会话 \(session?.title ?? "")，切换到其他会话" : subagent?.name ?? session?.title ?? "会话")
      HStack(spacing: 2) {
        icon("folder.fill", "浏览项目文件") { model.push(.files(host: computer.id, sid: sid, path: "")) }
        icon("arrow.triangle.branch", "查看项目改动") { model.push(.git(host: computer.id, sid: sid)) }
        icon("ellipsis.circle", "更多会话操作") { sheet = .menu }
      }
    }
    .padding(.horizontal, 10).frame(minHeight: 40)
    .background(Theme.surface, ignoresSafeAreaEdges: .top)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
  }

  private func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: symbol).font(.system(size: 14.5)).foregroundStyle(Theme.textDim).frame(width: 28, height: 28).contentShape(Rectangle().inset(by: -8)) }
      .buttonStyle(HeaderPress()).accessibilityLabel(label)
  }

  private func dot(_ session: WireSession) -> Color {
    if let subagent { return subagent.status == "running" || subagent.status == "starting" ? Theme.accent : subagent.status == "failed" ? Theme.danger : Theme.textDim }
    return ["idle", "done"].contains(session.status.rawValue) ? Theme.textDim : Theme.status(session.status.rawValue)
  }

  /// The other conversations of this computer, newest first.
  private var switchable: [WireSession] {
    // As the old list: every session, what waits for approval first, then what runs, each the newest first.
    func rank(_ it: WireSession) -> Int { it.status.rawValue == "waiting_approval" ? 0 : ["running", "starting"].contains(it.status.rawValue) ? 1 : 2 }
    return computer.sessions.values.sorted { (rank($0), $1.createdAt, $0.id) < (rank($1), $0.createdAt, $1.id) }
  }

  private var reconnect: some View {
    HStack(spacing: 12) {
      HStack(spacing: 8) {
        Circle().fill(Theme.warn).frame(width: 7, height: 7)
        Text({ if case .failed(let problem) = computer.state { "连接失败 · " + Words.problem(problem) } else { "连接已中断 · 正在自动恢复" } }())
          .font(.system(size: 13.5)).lineSpacing(1).foregroundStyle(Theme.warn).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
      }
      Button("重试") { computer.connect() }.buttonStyle(PressFade()).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
    }
    .padding(.horizontal, 12).padding(.vertical, 8).background(Theme.warnBg)
  }

  private func rail(_ subagents: [SubagentInfo]) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(subagents) { child in
          let active = child.status == "running" || child.status == "starting"
          Button { model.push(.subagent(host: computer.id, sid: sid, agent: child.id)) } label: {
            HStack(spacing: 6) {
              Circle().fill(active ? Theme.accent : Theme.textFaint).frame(width: 7, height: 7)
              Text(child.name).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
              Text(SubagentWords.short(child.status)).font(.system(size: 10.5)).foregroundStyle(active ? Theme.accent : Theme.textFaint)
            }
            .padding(.horizontal, 10).frame(minHeight: 30).frame(maxWidth: 220)
            .background(active ? Theme.accentBg : Theme.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(active ? Theme.accent : Theme.border, lineWidth: Theme.hairline) }
          }
          .buttonStyle(PressFade(to: 0.68)).accessibilityLabel("查看子 Agent \(child.name) 的过程")
        }
      }.padding(.horizontal, 12).padding(.vertical, 8)
    }
    .background(Theme.bg)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
  }

  private var searchBar: some View {
    HStack(spacing: 9) {
      Image(systemName: "magnifyingglass").font(.system(size: 14.5)).foregroundStyle(Theme.textFaint)
      TextField("", text: Binding(get: { search ?? "" }, set: { search = $0 }), prompt: Text("在本会话中搜索…").foregroundStyle(Theme.textFaint))
        .font(.system(size: 15.5)).foregroundStyle(Theme.text).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search).focused($searching)
        .padding(.horizontal, 11).padding(.vertical, 7).frame(minHeight: 36).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      Button { search = nil } label: { Text("取消").font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.accent).frame(minWidth: 44, minHeight: 44) }
        .buttonStyle(PressFade()).accessibilityLabel("关闭消息搜索")
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(Theme.surface)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
    .onAppear { searching = true }
  }

  // MARK: The conversation

  /// An answer ends with its own row of small buttons, which already keeps the line of the working agent away.
  private func afterReply(_ rows: [ChatLog.Row]) -> Bool {
    if case .item(let item)? = rows.last, case .assistant = item.body { true } else { false }
  }

  /// Changes whenever the conversation grows.
  /// Returns when the conversation is no longer the one that was drawn, or when the task ends.
  private static func changed(_ feed: ChatFeed, since revision: Int) async {
    let once = Waiting()
    await withTaskCancellationHandler {
      await withCheckedContinuation { (wait: CheckedContinuation<Void, Never>) in
        once.set(wait)
        if feed.log.revision != revision || Task.isCancelled { once.go(); return }
        withObservationTracking { _ = feed.log.revision } onChange: { once.go() }
      }
    } onCancel: { once.go() }
  }
  private final class Waiting: @unchecked Sendable {
    private let lock = NSLock()
    private var wait: CheckedContinuation<Void, Never>?
    private var gone = false
    func set(_ wait: CheckedContinuation<Void, Never>) { lock.withLock { if gone { wait.resume() } else { self.wait = wait } } }
    func go() { lock.withLock { gone = true; wait?.resume(); wait = nil } }
  }

  private func stamp(_ rows: [ChatLog.Row]) -> Int {
    var hasher = Hasher()
    hasher.combine(rows.count)
    if case .item(let item)? = rows.last, case .assistant(let reply) = item.body { hasher.combine(reply.text.utf8.count); hasher.combine(reply.reasoning.utf8.count) }
    hasher.combine(session?.status)
    return hasher.finalize()
  }

  /// The rows as they were last made. The page is drawn again for much that leaves the conversation as
  /// it was, and making its rows anew takes longer the longer it is.
  private final class Kept {
    var key: [String] = []
    var rows: [ChatLog.Row] = []
    var shown: [Shown] = []
    /// Counts the histories of a sub-agent that were taken: each is made anew and counts its changes from nothing.
    var subs = 0
  }
  /// A row as the list draws it: a long answer is several of them.
  private struct Shown: Identifiable {
    var row: ChatLog.Row
    var piece: ReplyPiece?
    var id: String { row.id }
  }
  private static func shown(_ rows: [ChatLog.Row]) -> [Shown] {
    var all: [Shown] = []
    all.reserveCapacity(rows.count)
    for row in rows {
      guard case .item(let item) = row, case .assistant(let reply) = item.body, case let parts = ReplyPiece.cut(reply.text), parts.count > 1 else { all.append(Shown(row: row)); continue }
      for (place, part) in parts.enumerated() {
        var one = item, text = reply
        text.text = String(part)
        if place > 0 { one.id += "#\(place)"; text.reasoning = "" }
        one.body = .assistant(text)
        let last = place == parts.count - 1
        all.append(Shown(row: .item(one), piece: ReplyPiece(first: place == 0, last: last, whole: last ? reply.text : "")))
      }
    }
    return all
  }

  private func rows(_ session: WireSession?) -> [ChatLog.Row] {
    let byTurn = session?.agent == .codex, own = agent != nil && !sub.items.isEmpty
    let query = search?.trimmingCharacters(in: .whitespaces) ?? ""
    let key = [sid, agent ?? "", own ? "own" : "", "\(own ? kept.subs : log.revision)", byTurn ? "turns" : "", query]
    if kept.key == key { return kept.rows }
    let all = agent == nil ? log.rows(byTurn: byTurn) : own ? sub.allRows(byTurn: byTurn) : log.rows(agent: agent, byTurn: byTurn)
    // Each step on its own: what is looked for may sit inside a folded group.
    let found = query.isEmpty ? all : all.flatMap { row -> [ChatLog.Item] in switch row { case .item(let item): [item]; case .group(_, let items, _, _): items } }
      .filter { Self.text($0).localizedCaseInsensitiveContains(query) }.map(ChatLog.Row.item)
    kept.key = key; kept.rows = found; kept.shown = Self.shown(found)
    return found
  }
  private static func text(_ item: ChatLog.Item) -> String {
    switch item.body {
    case .user(let text, _): text
    case .assistant(let reply): reply.text + reply.reasoning
    case .tool(let tool): tool.tool + " " + tool.input + " " + (tool.result ?? "")
    case .permission(let it): it.action + " " + it.resources.joined(separator: " ")
    case .question(let it): it.questions.map(\.question).joined(separator: " ")
    case .subagent(let it): [it.name, it.role ?? "", it.task ?? "", it.preview ?? ""].joined(separator: " ")
    case .trajectory(let it): it.title + " " + (it.detail ?? "")
    case .changes(_, let files): files.map(\.path).joined(separator: " ")
    case .error(let text): text
    case .turnEnd: ""
    }
  }

  /// Why nothing is shown: still connecting, cannot connect, or nothing was said yet.
  @ViewBuilder private func empty(_ empty: Bool) -> some View {
    if empty {
      if feed?.loaded != true, search == nil {
        if computer.isOnline { ProgressView().tint(Theme.accent) }
      } else if let assistant {
        VStack(spacing: 8) {
          Image(systemName: "sparkles").font(.system(size: 26)).foregroundStyle(BotTheme.accent).frame(height: 32)
          Text("有什么想聊的？").font(.system(size: 17.5, weight: .semibold)).tracking(-0.2).foregroundStyle(Theme.text)
          Text("给 \(assistant.name) 发消息，开始对话。").font(.system(size: 14.5)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
        }.padding(.horizontal, 16).frame(height: 260).padding(.bottom, 37).frame(maxHeight: .infinity, alignment: .bottom)
      } else {
        VStack(spacing: 8) {
          Image(systemName: search != nil ? "magnifyingglass" : "bubble.left.and.text.bubble.right").font(.system(size: 15.5)).foregroundStyle(Theme.textFaint)
            .frame(width: 48, height: 48).background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous)).padding(.bottom, 4)
          Text(search != nil ? "没有找到消息" : "准备好了").font(.system(size: 17.5, weight: .semibold)).tracking(-0.2).foregroundStyle(Theme.text)
          Text(search != nil ? "换个关键词试试" : "直接描述需求，或点击左下角 ＋ 使用快捷指令").font(.system(size: 14.5)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
        }.padding(.horizontal, 16).frame(height: 260).padding(.bottom, 37).frame(maxHeight: .infinity, alignment: .bottom)
      }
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
    actions.picture = { message, attachment in
      guard let data = try? await computer.picture(sid, message: message, attachment: attachment) else { return nil }
      return await Self.decode(data)
    }
    actions.copy = { text, what in UIPasteboard.general.string = text; Haptics.success(); model.say("已复制\(what)") }
    actions.select = { sheet = .select($0) }
    return actions
  }

  /// A subagent's own history is asked for again and again while it is looked at.
  private func follow() async {
    guard let agent, computer.has("subagent.history.v1") || computer.has("subagents.history.v1") else { return }
    while !Task.isCancelled {
      if computer.isOnline, let found = try? await computer.snapshot(sid, subagent: agent) {
        var log = ChatLog()
        log.reset(found.events, seq: 0)
        if log.items != sub.items { sub = log; kept.subs += 1 }
        if found.info != told { told = found.info }
      }
      try? await Task.sleep(for: .milliseconds(1200))
    }
  }

  // MARK: Under the conversation

  @ViewBuilder private func bottom(_ session: WireSession?) -> some View {
    if let agent {
      Composer(computer: computer, sid: sid, session: session, subagent: subagent?.name ?? "子 Agent", busy: working != nil) { text, _, _ in computer.tell(sid, subagent: agent, text) }.equatable()
    } else if readOnly {
      Text("此对话仅供查看，请在飞书中回复。").font(.system(size: 13.5)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.horizontal, 16).padding(.vertical, 10)
        .background { Theme.surface.ignoresSafeArea(.all, edges: .bottom) }
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
    } else if let assistant {
      BotComposer(sid: sid, name: assistant.name, quick: assistant.quick) { text, pictures in
        computer.send(sid, text, pictures: pictures)
        following = true
        withAnimation { position.scrollTo(edge: .bottom) }
      }
    } else if let session {
      Composer(computer: computer, sid: sid, session: session, busy: working != nil) { text, pictures, delivery in
        if handled(text, pictures) { return }
        computer.send(sid, text, pictures: pictures, delivery: delivery)
        following = true
        withAnimation { position.scrollTo(edge: .bottom) }
      } settings: { sheet = .agent } policy: { sheet = .policy }.equatable()
    }
  }

  /// Commands the app answers itself.
  private func handled(_ text: String, _ pictures: [Computer.Picture]) -> Bool {
    guard pictures.isEmpty else { return false }
    switch text.trimmingCharacters(in: .whitespaces) {
    case "/compact": act { try await computer.compact(sid) }; model.say("正在压缩上下文"); return true
    case "/model": sheet = .agent; return true
    case "/plan": act { let done = try await computer.setMode(sid, "plan"); model.say(done.ok ? "已切换到 Plan 模式" : done.message ?? "没有成功") }; return true
    default: return false
    }
  }

  private func go(_ which: SessionSheet) { next = which; sheet = nil }

  private func act(_ work: @escaping () async throws -> Void) { Task { do { try await work() } catch { failure = Failure(text: Words.error(error)) } } }

  // MARK: Sheets

  @ViewBuilder private func sheets(_ which: SessionSheet) -> some View {
    switch which {
    case .menu: menu
    case .agent: AgentSheet(computer: computer, sid: sid, known: controls)
    case .usage: UsageSheet(computer: computer, sid: sid)
    case .policy:
      SheetScaffold(title: "审批策略") {
        SheetNote(text: "决定哪些操作需要你点头。").padding(.top, 14).padding(.bottom, 1)
        ActionRow(label: "逐条批准", detail: "文件修改、命令和联网操作均请求确认", symbol: "checkmark.circle.fill") { computer.setPolicy(sid, "strict"); sheet = nil }
        ActionRow(label: "半自动", detail: "只读操作自动放行，其余操作请求确认", symbol: "command") { computer.setPolicy(sid, "standard"); sheet = nil }
        ActionRow(label: "YOLO", detail: "全部操作自动批准", symbol: "exclamationmark.triangle.fill", destructive: true) { go(.yolo) }
      }
    case .yolo:
      SheetScaffold(title: "确认开启 YOLO") {
        SheetNote(text: "Agent 修改文件、执行命令和联网都不再询问；Codex 沙箱也会切到完整访问。操作仍会记录在聊天里。").padding(.top, 14).padding(.bottom, 1)
        ActionRow(label: "我明白，开启 YOLO", detail: "立即应用到当前会话", symbol: "exclamationmark.triangle.fill", destructive: true) { computer.setPolicy(sid, "yolo"); sheet = nil }
      }
    case .kill:
      SheetScaffold(title: "结束会话") {
        SheetNote(text: "电脑端会话进程会被终止，未完成的工作可能丢失。").padding(.top, 14).padding(.bottom, 1)
        ActionRow(label: "结束电脑端会话", detail: "此操作无法撤销", symbol: "trash", destructive: true) { sheet = nil; computer.end(sid); dismiss() }
      }
    case .switcher: SessionSwitcher(sessions: switchable, current: sid) { next in sheet = nil; if !model.path.isEmpty { model.path[model.path.count - 1] = computer.sessions[next]?.kind == .pty ? .terminal(host: computer.id, sid: next) : .session(host: computer.id, sid: next) } }
    case .lifecycle(let archive):
      LifecycleSheet(computer: computer, sid: sid, archive: archive) { sheet = nil; if archive { dismiss() } }
    case .select(let text): SelectionSheet(source: text, size: model.settings.chatSize) { text, what in UIPasteboard.general.string = text; Haptics.success(); model.say("已复制\(what)"); sheet = nil }
    }
  }

  private var menu: some View {
    let host = computer.id, pinned = model.prefs(host).pinnedSessions.contains(sid), session = session
    let forks = computer.has("sessions.fork.v1") || computer.has("session.fork.v1")
    @Bindable var model = model
    return SheetScaffold(title: session?.title.isEmpty == false ? session?.title ?? "会话" : "会话") {
      if agent == nil {
        ActionRow(label: pinned ? "取消置顶会话" : "置顶会话", detail: "固定在首页与工作区侧栏顶部，方便快速切回", symbol: pinned ? "pin.fill" : "pin") {
          model.change(host) { if !$0.pinnedSessions.insert(sid).inserted { $0.pinnedSessions.remove(sid) } }
          sheet = nil
        }
      }
      if agent == nil, assistant == nil, !readOnly, let session { LiveSessionAction(computer: computer, session: session) { sheet = nil } }
      ActionRow(label: search == nil ? "搜索会话内容" : "关闭搜索", detail: "在当前对话历史中查找关键词", symbol: "magnifyingglass") { sheet = nil; search = search == nil ? "" : nil }
      if agent == nil, let session, ["claude", "codex", "pi"].contains(session.agent.rawValue) {
        ActionRow(label: branching ? "正在创建分支…" : "创建会话分支", detail: forks ? "复制当前对话历史，在独立会话继续" : "需要更新电脑端才能使用会话分支", symbol: "doc.on.doc", disabled: branching || !computer.isOnline || !forks) {
          branching = true
          Task {
            defer { branching = false }
            do { let made = try await computer.fork(sid); sheet = nil; model.open(.session(host: host, sid: made.id)) } catch { sheet = nil; failure = Failure(text: Words.error(error)) }
          }
        }
      }
      FontControl(value: $model.settings.chatSize)
      if agent == nil, let session {
        if session.agentControls != nil {
          ActionRow(label: session.agent.rawValue == "deepseek" ? "模型与推理强度" : "模型与 Plan 模式", detail: session.agent.rawValue == "deepseek" ? "切换当前会话的模型和推理强度" : "切换当前会话的模型、推理强度和工作模式", symbol: "command") { go(.agent) }
        }
      }
      if let session {
        ActionRow(label: tightest.map { "用量与限流 · \($0.label) \(Int($0.utilization.rounded()))%" } ?? "用量与限流", detail: "查看套餐窗口、剩余额度和重置时间", symbol: "arrow.clockwise") { go(.usage) }
        if session.agent.chatApprovals {
          ActionRow(label: "审批策略 · \(Policy.label(session.approvalPolicy ?? "strict"))", detail: "决定哪些操作需要你确认", symbol: "checkmark.circle.fill") { go(.policy) }
        } else { SheetNote(text: "Antigravity 对话在执行模式下直接调用工具。如需交互确认，请使用终端。") }
        ActionRow(label: "浏览项目文件", detail: "查看工作区目录结构与文件内容", symbol: "folder.fill") { sheet = nil; model.push(.files(host: host, sid: sid, path: "")) }
        ActionRow(label: "查看项目改动", detail: "查看 Git 分支、工作树状态与代码改动", symbol: "arrow.triangle.branch") { sheet = nil; model.push(.git(host: host, sid: sid)) }
        let shell = computer.sessions.values.first { $0.kind == .pty && $0.agent.rawValue == "shell" && $0.cwd == session.cwd && !$0.isOver && !$0.isArchived }
        ActionRow(label: shell == nil ? "打开工作区终端" : "切换到工作区终端", detail: shell == nil ? "在当前项目目录启动或管理 Shell 终端" : "进入当前项目正在运行的 Shell 终端", symbol: "terminal") {
          sheet = nil
          if let shell { return model.push(.terminal(host: host, sid: shell.id)) }
          Task {
            var new = Computer.NewSession(agent: "shell", cwd: session.cwd)
            new.kind = .pty
            let grid = TerminalLook.grid(size: model.settings.terminalSize); new.cols = grid.cols; new.rows = grid.rows
            do { let made = try await computer.create(new); model.push(.terminal(host: host, sid: made.id)) } catch { failure = Failure(text: Words.terminal(error)) }
          }
        }
        if agent == nil {
          ActionRow(label: session.isArchived ? "继续对话" : "停止并归档", detail: session.isArchived ? "恢复原生对话上下文" : "停止执行、释放资源并保留历史", symbol: "archivebox") { go(.lifecycle(archive: !session.isArchived)) }
          ActionRow(label: "结束会话", detail: "终止电脑端会话进程", symbol: "trash", destructive: true) { go(.kill) }
        }
      }
    }
  }
}

/// The button that goes to the newest message shrinks a little while pressed.
private struct JumpPress: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1) }
}

/// A button of the header: a soft square appears behind it while it is pressed.
private struct HeaderPress: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.background(configuration.isPressed ? Theme.pressed : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
  }
}

/// Under the title: who it is, how it is doing and for how long, what waits for the user, and a quota that is nearly used up.
/// Only this line is drawn again each second, not the page.
private struct HeaderLine: View {
  var session: WireSession
  var subagent: SubagentInfo?
  var tightest: UsageWindow?

  private static let states = ["starting": "启动中", "running": "运行中", "waiting_approval": "待审批", "waiting_input": "待回答", "idle": "空闲就绪", "completed": "运行完毕", "done": "会话结束", "died": "已退出"]

  var body: some View {
    let status = session.status.rawValue, timed = subagent == nil && !session.isArchived && ["running", "starting", "waiting_approval"].contains(status) ? session.busySince : nil
    if let timed { TimelineView(.periodic(from: .now, by: 1)) { now in line(Self.elapsed(since: timed, now: now.date)) } } else { line("") }
  }

  private func line(_ elapsed: String) -> some View {
    let status = session.status.rawValue
    var parts = [session.agent.rawValue]
    if let subagent { parts += ["子 Agent", SubagentWords.short(subagent.status)] }
    else {
      if let account = session.accountName, !account.isEmpty { parts.append(account) }
      parts.append((Self.states[status] ?? status) + (elapsed.isEmpty ? "" : " " + elapsed))
      if session.pending > 0 { parts.append("\(session.pending) 项待处理") }
      if let tightest, tightest.utilization >= 80 { parts.append("\(tightest.label) \(Int(tightest.utilization.rounded()))%") }
    }
    return Text(parts.joined(separator: " · ")).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.textDim).lineLimit(1)
  }

  private static func elapsed(since: Int64, now: Date) -> String {
    let seconds = max(0, Int(now.timeIntervalSince1970 - Double(since) / 1000)), minutes = seconds / 60
    return seconds < 60 ? "\(seconds)s" : minutes < 60 ? "\(minutes)m \(seconds % 60)s" : "\(minutes / 60)h \(minutes % 60)m"
  }
}

/// At the end of the conversation: who is at work or waits for the user, and the way to stop it.
private struct WorkingLine: View {
  var agent: String
  var status: String
  var stop: (() -> Void)?

  private static let names = ["claude": "Claude", "codex": "Codex", "deepseek": "DeepSeek Harness", "opencode": "OpenCode", "pi": "Pi", "agy": "Antigravity", "grok": "Grok", "trae": "Trae", "shell": "Shell"]

  var body: some View {
    let name = Self.names[agent] ?? "Agent", waiting = status == "waiting_approval" || status == "waiting_input", tint = Agents.color(agent)
    let label = status == "waiting_input" ? "\(name) 等待你的回答" : status == "waiting_approval" ? "\(name) 等待你的批准" : status == "starting" ? "正在启动 \(name)" : "\(name) 正在工作"
    HStack(spacing: 7) {
      AgentGlyph(agent: agent, size: 14).frame(width: 25, height: 25)
        .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
      if !waiting { ProgressView().tint(tint) }
      Text(label).font(.system(size: 14, weight: .semibold)).foregroundStyle(waiting ? Theme.warn : tint).lineLimit(1).layoutPriority(1)
      Text(waiting ? "处理后自动继续" : "可继续排队或引导").font(.system(size: 12)).foregroundStyle(Theme.textFaint).lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
      if let stop {
        Button(action: stop) {
          HStack(spacing: 4) {
            Image(systemName: "stop.circle").font(.system(size: 14.5)).foregroundStyle(Theme.danger)
            Text("停止").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.danger)
          }.padding(.horizontal, 7).padding(.vertical, 5).background(Theme.dangerBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous)).contentShape(Rectangle().inset(by: -8))
        }.buttonStyle(PressFade(to: 0.68)).accessibilityLabel("停止 \(name) 当前任务")
      }
    }
    .padding(.horizontal, 2).padding(.top, 10).frame(minHeight: 42)
    .accessibilityElement(children: .contain)
  }
}

/// The system turns off the swipe from the left edge when its navigation bar is hidden. This turns it on again
/// while the page is shown, and gives the gesture back as it was afterwards.
private struct SwipeBack: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> Holder { Holder() }
  func updateUIViewController(_ controller: Holder, context: Context) {}

  final class Holder: UIViewController {
    private weak var gesture: UIGestureRecognizer?
    private weak var owner: (any UIGestureRecognizerDelegate)?

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      guard let found = navigationController?.interactivePopGestureRecognizer, gesture == nil else { return }
      gesture = found
      owner = found.delegate
      found.delegate = nil
      found.isEnabled = true
    }
    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      if let gesture, gesture.delegate == nil { gesture.delegate = owner }
      gesture = nil
    }
  }
}
