import ProsperoKit
import SwiftUI

/// The words the home screen says about a session, as the old app said them.
enum HomeWords {
  private static let short = ["codex": "Codex", "claude": "Claude", "agy": "Antigravity", "opencode": "OpenCode", "pi": "Pi", "deepseek": "DeepSeek", "grok": "Grok", "trae": "Trae", "shell": "Terminal"]

  static func status(_ session: WireSession) -> String {
    if session.isArchived { return "已归档" }
    let turn = session.attention()
    if turn.waiting { return session.needsApproval ? "需要授权" : "需要输入" }
    if turn.finished, !session.isOver { return "已完成" }
    if session.kind == .pty, session.status == .running, !turn.working { return "空闲" }
    switch session.status.rawValue {
    case "starting": return "启动中"; case "running": return "运行中"; case "waiting_approval": return "需要授权"; case "waiting_input": return "需要输入"
    case "idle": return "空闲"; case "completed": return "已完成"; case "done": return "已结束"; case "died": return "已退出"
    default: return session.isOver ? "已结束" : "空闲"
    }
  }

  private static func agent(_ session: WireSession) -> String { short[session.agent.rawValue.lowercased()] ?? session.agent.rawValue }
  private static func swap(_ text: String, _ pattern: String, _ with: String = "") -> String {
    text.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
  }

  /// The title without the folder's name and the agent's name, which the row already shows.
  static func label(_ session: WireSession) -> String {
    let folder = String(session.cwd.split { $0 == "/" || $0 == "\\" }.last ?? ""), fallback = agent(session)
    // "\u{FFFD}" alone is what an older daemon stored for a title it cut inside a character.
    let title = session.title.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FFFD}"))
    let raw = (title.isEmpty ? session.preview ?? "" : title).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else { return fallback }
    guard !folder.isEmpty else { return raw }
    let place = NSRegularExpression.escapedPattern(for: folder), name = session.agent.rawValue
    let stripped = swap(swap(raw, "^\(place)$"), "\\s*[·:—-]\\s*\(place)(\\s+副本|\\s+Copy)?$", "$1").trimmingCharacters(in: .whitespaces)
    guard !stripped.isEmpty else { return fallback }
    for copy in ["", " 副本", " Copy"] where stripped.caseInsensitiveCompare(name + copy) == .orderedSame { return fallback + copy }
    let bare = swap(stripped, "^\(NSRegularExpression.escapedPattern(for: name))(?:\\s+Code)?\\s*[·:—-]\\s*").trimmingCharacters(in: .whitespaces)
    return bare.isEmpty ? stripped : bare
  }

  private static func model(_ session: WireSession) -> String {
    let raw = (session.agentControls?.currentModel ?? session.model ?? "").trimmingCharacters(in: .whitespaces)
    return String(raw.split(separator: "/").last ?? "")
  }
  private static func preview(_ session: WireSession) -> String {
    (session.preview ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
  private static func stamp(_ time: Int64, short: Bool) -> String {
    guard time > 0 else { return "" }
    let date = Date(timeIntervalSince1970: Double(time) / 1000), parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
    let clock = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    if Calendar.current.isDateInToday(date) { return clock }
    let day = "\(parts.month ?? 0)/\(parts.day ?? 0)"
    return short ? day : day + " " + clock
  }

  /// "对话 · sonnet · 账号 · 摘要 · 08:27", with the workspace first when the row stands outside it.
  static func subtitle(_ session: WireSession, workspace: String? = nil) -> String {
    let model = model(session), preview = preview(session), generic = label(session).caseInsensitiveCompare(agent(session)) == .orderedSame
    let parts: [String?] = [
      workspace, session.isArchived ? "已归档" : nil, session.kind == .pty ? "TUI" : "对话", model, session.accountName?.trimmingCharacters(in: .whitespaces),
      generic && preview.isEmpty && model.isEmpty ? "#" + session.id.prefix(4) : nil, preview, stamp(session.createdAt, short: false),
    ]
    return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// One line for a pinned session: a title told apart from its siblings, and where and when.
  static func line(_ session: WireSession, folder: String?) -> (title: String, meta: String) {
    let label = label(session), model = model(session), preview = preview(session)
    let generic = ["", " 副本", " Copy"].contains { label.caseInsensitiveCompare(agent(session) + $0) == .orderedSame || label.caseInsensitiveCompare(session.agent.rawValue + $0) == .orderedSame }
    let mark = generic ? (!model.isEmpty ? model : !preview.isEmpty ? preview : "#" + session.id.prefix(4)) : ""
    return (mark.isEmpty ? label : label + " · " + mark, [folder, stamp(session.createdAt, short: true)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
  }

  static func reason(_ session: WireSession) -> String {
    let asks = session.pendingPermissions ?? 0, questions = session.pendingQuestions ?? 0
    if asks > 0 { return "\(asks) 项需要授权" }
    if session.status.rawValue == "waiting_approval" { return "需要授权" }
    if questions > 0 { return "\(questions) 项需要输入" }
    if session.status.rawValue == "waiting_input" { return "需要输入" }
    return "等待处理"
  }

  /// "~/…/code/app": the home as a tilde and only the last two folders.
  static func path(_ cwd: String) -> String {
    var parts = cwd.split(separator: "/", omittingEmptySubsequences: true).map(String.init), root = cwd.hasPrefix("/") ? "/" : ""
    if root == "/", parts.count >= 2, ["Users", "home"].contains(parts[0]), parts[1] != "Shared" { root = "~"; parts.removeFirst(2) }
    if parts.count > 2 { parts = ["…"] + parts.suffix(2) }
    return parts.isEmpty ? root : root + (root.isEmpty || root.hasSuffix("/") ? "" : "/") + parts.joined(separator: "/")
  }
}

/// A session in a table of the home screen: its agent, title, kind, a line about it, and its state.
struct SessionRow: View {
  var session: WireSession
  var pinned = false
  var unread = false
  /// The workspace's name, where the row is shown outside its workspace.
  var workspace: String?
  var dense = true
  var body: some View {
    let state = session.attention(), busy = state.working, waiting = state.waiting
    HStack(spacing: 10) {
      AgentMark(agent: session.agent.rawValue, size: 27)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(HomeWords.label(session)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
          Text(session.kind == .pty ? "TUI" : "对话").font(.custom("Menlo-Bold", size: 11)).foregroundStyle(Theme.textFaint)
            .padding(.horizontal, 5).padding(.vertical, 1).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 4)).fixedSize()
          if pinned { Image(systemName: "pin.fill").font(.system(size: 11)).foregroundStyle(Theme.textFaint) }
        }
        Text(HomeWords.subtitle(session, workspace: workspace)).font(.system(size: 13)).foregroundStyle(Theme.textFaint).lineLimit(1)
      }.frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 5) {
        StatusDot(color: waiting ? Theme.warn : unread ? Theme.accent : busy ? Theme.success : Theme.textFaint)
        Text(unread && !waiting ? "完成 · 未读" : HomeWords.status(session)).font(.system(size: 12.5, weight: busy || waiting ? .semibold : .regular)).foregroundStyle(busy ? Theme.success : waiting ? Theme.warn : Theme.textDim)
      }
      .padding(.horizontal, 7).padding(.vertical, 2.5)
      .background(busy ? Theme.successBg : waiting ? Theme.warnBg : Theme.surfaceRaised, in: Capsule()).fixedSize()
      Image(systemName: "chevron.right").font(.system(size: 12.5)).foregroundStyle(Theme.textFaint)
    }
    .padding(.horizontal, dense ? 10 : 12).padding(.vertical, dense ? 7 : 8).frame(minHeight: dense ? 44 : 48)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("打开会话 \(HomeWords.label(session))，\(HomeWords.status(session))")
  }
}

/// The coding home: the workspaces of the chosen computer and the sessions in them.
struct SessionsHome: View {
  @Environment(AppModel.self) private var model
  @State private var search = ""
  @State private var filter = Filter.all
  @State private var archives = false
  @State private var prompt: Prompt?
  @State private var picking = false
  @State private var options = false
  @State private var failure: Failure?
  @State private var ending: WireSession?
  @State private var binding: WireSession?
  /// A folder's path when it was opened; "collapsed:" before it when the only folder was shut.
  @State private var expanded: Set<String> = []
  @FocusState private var searching: Bool

  enum Filter: Hashable { case all, running, terminals, archived }

  private struct Project: Identifiable {
    var path: String
    var sessions: [WireSession] = []
    var running = 0, pending = 0
    var id: String { path }
    var name: String { Words.name(path).isEmpty ? path : Words.name(path) }
  }

  var body: some View {
    GeometryReader { space in
      ScrollView {
        if let computer = model.computer { page(computer, height: space.size.height) }
      }
      .scrollDismissesKeyboard(.interactively)
      .refreshable { model.computer?.wake(); try? await Task.sleep(for: .milliseconds(600)) }
    }
    .background(Theme.bg)
    // No bar of tabs: terminals are sessions in this list, and a new one starts from the button in the corner.
    .overlay(alignment: .bottomTrailing) { if !searching, model.computer != nil { create } }
    .ignoresSafeArea(.keyboard, edges: .bottom)
    .navigationBarTitleDisplayMode(.inline)
    .homeHeader()
    .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    .sheet(isPresented: $picking) { if let computer = model.computer { FolderPicker(computer: computer, title: "添加工作区", action: "添加此工作区") { add($0, computer.id) } } }
    .sheet(isPresented: $options) { optionsSheet }
    .sheet(isPresented: $archives) { archivedSheet }
    .sheet(item: $binding) { session in
      if let computer = model.computer {
        if NativePicker.needed(session, computer) {
          NativePicker(computer: computer, sid: session.id, archiving: !session.isArchived) { _ in
            if session.isArchived { open(session, computer) }
          }
        } else {
          LifecycleSheet(computer: computer, sid: session.id, archive: !session.isArchived) {
            binding = nil
            if session.isArchived { open(session, computer) }
          }
        }
      }
    }
    .failure($failure)
    .confirmationDialog("结束“\(ending?.title ?? "")”？", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), titleVisibility: .visible) {
      Button("结束会话", role: .destructive) { if let ending, let computer = model.computer { computer.end(ending.id) } }
    } message: { Text("正在进行的工作会停止。") }
    .onChange(of: model.current) { filter = .all; search = ""; expanded = [] }
    .task(id: archiveLoad) {
      guard let computer = model.computer, archiveLoad.wanted, !computer.readArchive else { return }
      if filter != .archived && !archives { try? await Task.sleep(for: .milliseconds(300)) }
      if !Task.isCancelled { more(computer) }
    }
  }

  private struct ArchiveLoad: Equatable { let host: String?, version: Int?, wanted: Bool }
  private var archiveLoad: ArchiveLoad {
    let computer = model.computer
    let wanted = archives || filter == .archived || !search.trimmingCharacters(in: .whitespaces).isEmpty
    return ArchiveLoad(host: computer?.id, version: computer?.listVersion, wanted: wanted && computer?.isOnline == true)
  }

  private var create: some View {
    Button { Haptics.select(); model.sheet = .newSession(cwd: nil) } label: {
      Image(systemName: "plus").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 56, height: 56)
    }
    .buttonStyle(PressFade(to: 0.6))
    .glassEffect(.regular.interactive(), in: Circle())
    .padding(.trailing, 20).padding(.bottom, 6)
    .accessibilityLabel("新建会话")
  }

  // MARK: What is shown

  private func isLive(_ session: WireSession) -> Bool {
    let turn = session.attention()
    return turn.working || turn.waiting
  }
  private func title(_ path: String, _ prefs: HostPrefs) -> String { prefs.aliases[path] ?? (Words.name(path).isEmpty ? path : Words.name(path)) }

  private func projects(_ live: [WireSession], _ prefs: HostPrefs) -> [Project] {
    var found: [String: Project] = [:]
    for session in live {
      let path = RemoteWorkspace.normal(session.cwd)
      found[path, default: Project(path: path)].sessions.append(session)
      if isLive(session) { found[path]?.running += 1 }
      found[path]?.pending += session.needsAttention ? max(1, session.pending) : 0
    }
    for saved in prefs.workspaces where found[saved] == nil { found[saved] = Project(path: saved) }
    func latest(_ project: Project) -> Int64 { project.sessions.map(\.createdAt).max() ?? 0 }
    return found.values.sorted { a, b in
      let rankA = a.sessions.first.map { prefs.attention($0).rank } ?? 3
      let rankB = b.sessions.first.map { prefs.attention($0).rank } ?? 3
      if prefs.sort != .name && rankA != rankB { return rankA < rankB }
      let pinA = prefs.pinned.contains(a.path), pinB = prefs.pinned.contains(b.path)
      if pinA != pinB { return pinA }
      if prefs.sort == .name { return title(a.path, prefs).compare(title(b.path, prefs), locale: Locale(identifier: "zh-Hans-CN")) == .orderedAscending }
      let activeA = a.pending > 0 ? 2 : a.running > 0 ? 1 : 0, activeB = b.pending > 0 ? 2 : b.running > 0 ? 1 : 0
      return (activeA, latest(a), b.path) > (activeB, latest(b), a.path)
    }
  }

  @ViewBuilder private func page(_ computer: Computer, height: Double) -> some View {
    let prefs = model.prefs(computer.id), pinned = prefs.pinnedSessions
    let all = Array(computer.sessions.values)
    let live = prefs.ordered(all.filter { !$0.isArchived })
    let running = live.filter(isLive), shells = live.filter { $0.agent == .shell }
    let old = all.filter(\.isArchived).sorted { $0.createdAt > $1.createdAt }
    let inbox = live.filter { prefs.attention($0).rank < 2 }
    let groups = projects(live, prefs)
    let query = search.trimmingCharacters(in: .whitespaces), finding = !query.isEmpty
    LazyVStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 8) {
        if !computer.isOnline { banner(computer) }
        VStack(alignment: .leading, spacing: 6) {
          heading(computer)
          field
          if finding {
            let hits = all.filter { [$0.title, $0.preview ?? "", $0.agent.rawValue, $0.status.rawValue, $0.cwd].joined(separator: " ").localizedCaseInsensitiveContains(query) }.sorted { $0.createdAt > $1.createdAt }
            table(hits, computer, prefs, empty: computer.hasMoreArchive ? "已加载的会话中没有匹配项" : "没有匹配的会话")
            if computer.hasMoreArchive { moreButton(computer) }
          }
        }
        if !finding {
          HStack(spacing: 6) {
            chip("全部", .all)
            chip("运行中 \(running.count)", .running)
            chip("终端 \(shells.count)", .terminals, name: "终端")
            chip("已归档 \(old.count)", .archived)
          }
          switch filter {
          case .all:
            if !inbox.isEmpty { inboxSection(inbox, computer, prefs) }
            let pins = live.filter { pinned.contains($0.id) && prefs.attention($0).rank >= 2 }
            if !pins.isEmpty { pinnedSection(pins, computer, prefs) }
            let waiting = Set(inbox.map(\.id))
            let recent = live.filter { !waiting.contains($0.id) }.sorted { latest($0, prefs) > latest($1, prefs) }.prefix(model.settings.recentCount)
            if !recent.isEmpty { recentStrip(Array(recent), computer, prefs) }
          case .running: table(running, computer, prefs, empty: "当前没有运行中的会话")
          case .terminals:
            table(shells, computer, prefs, empty: "还没有打开的 Shell 终端")
            Button { model.tab = .terminals } label: {
              HStack(spacing: 8) {
                Image(systemName: "terminal").font(.system(size: 15, weight: .semibold))
                Text("新建或管理 Shell 终端").font(.system(size: 15.5, weight: .semibold))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textFaint)
              }
              .foregroundStyle(Theme.text).padding(.horizontal, 14).frame(minHeight: 46)
            }
            .buttonStyle(PressRow(radius: Theme.Radius.md, fill: Theme.surface)).accessibilityLabel("打开终端页")
          case .archived:
            table(old, computer, prefs, empty: "当前没有已归档会话")
            if computer.hasMoreArchive { moreButton(computer) }
          }
        }
      }
      .padding(.bottom, 14)
      if !finding, filter == .all {
        ForEach(groups) { project in
          workspace(project, computer, prefs, alone: groups.count == 1).padding(.bottom, 10)
        }
        if groups.isEmpty { empty(computer).frame(minHeight: max(200, height - (computer.isOnline ? 258 : 308))) }
      }
      // Room for the button in the corner under the last row.
      Color.clear.frame(height: 64)
    }
    .padding(.horizontal, Theme.Space.md).padding(.top, Theme.Space.xs).padding(.bottom, Theme.Space.md)
    .frame(maxWidth: 720).frame(maxWidth: .infinity)
    .animation(.snappy(duration: 0.2), value: expanded)
  }

  private func latest(_ session: WireSession, _ prefs: HostPrefs) -> Double {
    max(Double(session.createdAt), Double(session.busySince ?? 0), (prefs.opened[session.id] ?? 0) * 1000)
  }

  // MARK: Pieces

  private func banner(_ computer: Computer) -> some View {
    let state = LinkState(computer), name = computer.paired.host.name
    let text = state.phase == .failed ? Words.trouble(computer) ?? name + " 连接失败" : name + " · " + (state.detail.components(separatedBy: " · ").first ?? "未连接")
    return HStack(spacing: 10) {
      HStack(spacing: 8) {
        StatusDot(color: state.color)
        Text(text).font(.system(size: 14)).foregroundStyle(Theme.textDim).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
      }
      Button("重试") { retry(computer) }.font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.accent).buttonStyle(PressFade()).accessibilityLabel("重新连接")
    }
    .padding(.horizontal, 12).padding(.vertical, 8).card(8)
  }
  private func retry(_ computer: Computer) { computer.connect(); computer.wake() }
  private func moreButton(_ computer: Computer) -> some View {
    Button(computer.readingArchive ? "正在读取…" : computer.readArchive ? "显示更多归档" : "读取归档会话") { more(computer) }.font(Theme.meta).foregroundStyle(Theme.textFaint).frame(maxWidth: .infinity).frame(minHeight: 44).disabled(computer.readingArchive)
  }

  private func heading(_ computer: Computer) -> some View {
    HStack(spacing: 0) {
      Text("工作区").font(.system(size: 24, weight: .bold)).tracking(-0.4).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
      Button { addWorkspace(computer) } label: { Image(systemName: "folder.badge.plus").font(.system(size: 17)).foregroundStyle(Theme.accent).frame(width: 46, height: 40) }
        .buttonStyle(PressRow(radius: 23)).accessibilityLabel("添加工作区")
      Button { options = true } label: { Image(systemName: "ellipsis.circle").font(.system(size: 17)).foregroundStyle(Theme.textDim).frame(width: 46, height: 40) }
        .buttonStyle(PressRow(radius: 23)).accessibilityLabel("工作区更多操作")
    }.frame(minHeight: 40)
  }

  private var field: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").font(.system(size: 15.5)).foregroundStyle(Theme.textFaint)
      TextField("", text: $search, prompt: Text("搜索会话、状态或路径").foregroundStyle(Theme.textFaint))
        .font(.system(size: 17.5)).foregroundStyle(Theme.text).tint(Theme.accent)
        .autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search).focused($searching)
        .frame(minHeight: 38).accessibilityLabel("搜索会话、状态或路径")
      if !search.isEmpty {
        Button { search = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(Theme.textFaint).frame(width: 28, height: 40) }
          .buttonStyle(.plain).accessibilityLabel("清空搜索")
      }
    }
    .padding(.horizontal, 12).frame(minHeight: 40)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .contentShape(Rectangle()).onTapGesture { searching = true }
  }

  private func chip(_ title: String, _ value: Filter, name: String? = nil) -> some View {
    let on = filter == value
    return Button { filter = value } label: {
      Text(title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(on ? Theme.accent : Theme.textDim).lineLimit(1)
        .padding(.horizontal, 14).frame(minHeight: 36)
    }
    .buttonStyle(PressRow(radius: 22, fill: on ? Theme.accentBg : .clear))
    .accessibilityLabel(name ?? title).accessibilityAddTraits(on ? [.isSelected] : [])
  }

  private func sectionHead(_ title: String, symbol: String? = nil, badge: Int? = nil) -> some View {
    HStack(spacing: 6) {
      if let symbol { Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Theme.textFaint) }
      Text(title).font(.system(size: 14.5, weight: .bold)).tracking(0.3).foregroundStyle(Theme.textDim)
      if let badge {
        Text("\(badge)").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.warn).padding(.horizontal, 6).padding(.vertical, 1).background(Theme.warnBg, in: Capsule())
      }
    }.padding(.horizontal, 6).padding(.vertical, 2)
  }

  private func inboxSection(_ sessions: [WireSession], _ computer: Computer, _ prefs: HostPrefs) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      sectionHead("待处理", badge: sessions.count)
      ForEach(sessions) { session in
        let approval = session.needsApproval, finished = prefs.attention(session).finished
        Button { open(session, computer) } label: {
          HStack(spacing: 8) {
            AgentMark(agent: session.agent.rawValue, size: 25)
            VStack(alignment: .leading, spacing: 1) {
              Text(HomeWords.label(session)).font(.system(size: 16.5, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
              Text((finished ? "完成 · 未读" : HomeWords.reason(session)) + " · " + title(RemoteWorkspace.normal(session.cwd), prefs)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(approval ? Theme.warn : Theme.accent).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: finished ? "checkmark.circle.fill" : approval ? "exclamationmark.triangle.fill" : "bubble.left.and.text.bubble.right").font(.system(size: 13.5)).foregroundStyle(approval ? Theme.warn : Theme.accent)
          }
          .padding(.horizontal, 8).padding(.vertical, 6).frame(minHeight: 38)
        }
        .buttonStyle(PressRow(radius: 8, fill: approval ? Theme.warnBg : Theme.accentBg))
        .accessibilityLabel("打开收件箱会话 \(HomeWords.label(session))，\(finished ? "完成，未读" : HomeWords.reason(session))")
      }
    }.padding(.top, 4)
  }

  private func pinnedSection(_ sessions: [WireSession], _ computer: Computer, _ prefs: HostPrefs) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      sectionHead("置顶会话", symbol: "pin.fill")
      ForEach(sessions) { session in
        let line = HomeWords.line(session, folder: title(RemoteWorkspace.normal(session.cwd), prefs))
        Button { open(session, computer) } label: {
          HStack(spacing: 6) {
            AgentGlyph(agent: session.agent.rawValue, size: 13)
            Text(line.title).font(.system(size: 16.5, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if !line.meta.isEmpty { Text(line.meta).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.textFaint).lineLimit(1).layoutPriority(1) }
            StatusDot(color: Theme.status(session.status.rawValue))
          }
          .padding(.horizontal, 7).padding(.vertical, 4).frame(minHeight: 44)
        }
        .buttonStyle(PressRow(radius: 6))
        .contextMenu { menu(session, computer, prefs) }
        .accessibilityLabel("打开会话 \(line.title)，\(HomeWords.status(session))")
      }
    }.padding(.top, 4)
  }

  private func recentStrip(_ sessions: [WireSession], _ computer: Computer, _ prefs: HostPrefs) -> some View {
    ScrollView(.horizontal) {
      HStack(spacing: 6) {
        Text("最近").font(.system(size: 12.5, weight: .bold)).foregroundStyle(Theme.textFaint).padding(.trailing, 2)
        ForEach(sessions) { session in
          Button { open(session, computer) } label: {
            HStack(spacing: 6) {
              AgentMark(agent: session.agent.rawValue, size: 21.6)
              Text(title(RemoteWorkspace.normal(session.cwd), prefs) + " · " + HomeWords.label(session)).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textDim).lineLimit(1)
              StatusDot(color: Theme.status(session.status.rawValue))
            }
            .padding(.horizontal, 8).frame(maxWidth: 190).frame(height: 26)
          }
          .buttonStyle(PressRow(radius: 7, fill: Theme.surface))
          .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
          .accessibilityLabel("打开最近会话 \(HomeWords.label(session))")
        }
      }.padding(.trailing, 8)
    }
    .scrollIndicators(.hidden).frame(minHeight: 28)
  }

  /// Sessions as rows of one card, a hairline between them.
  @ViewBuilder private func table(_ sessions: [WireSession], _ computer: Computer, _ prefs: HostPrefs, empty: String) -> some View {
    VStack(spacing: 0) {
      if sessions.isEmpty { Text(empty).font(Theme.meta).foregroundStyle(Theme.textFaint).frame(maxWidth: .infinity).padding(.vertical, 20) }
      rows(sessions, computer, prefs, outside: true)
    }
    .card(10).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private func rows(_ sessions: [WireSession], _ computer: Computer, _ prefs: HostPrefs, outside: Bool, before: @escaping () -> Void = {}) -> some View {
    ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
      let pinned = prefs.pinnedSessions.contains(session.id)
      if index > 0 { Rectangle().fill(Theme.border).frame(height: Theme.hairline).padding(.leading, 38) }
      let pinning = SwipeAction(id: "pin-session", label: pinned ? "取消置顶" : "置顶", symbol: pinned ? "pin.fill" : "pin", color: pinned ? Theme.surfaceRaised : Theme.accent, foreground: pinned ? Theme.text : Theme.onAccent) { pin(session, computer) }
      // Beside the pin, one swipe away: what the long-press menu calls 归档.
      let archiving = SwipeAction(id: "archive-session", label: "归档", symbol: "archivebox", color: Theme.warn) { Haptics.medium(); act { try await computer.archive(session.id) } }
      SwipeRow(actions: session.kind == .structured && !session.isArchived ? [pinning, archiving] : [pinning]) {
        Button { before(); open(session, computer) } label: {
          SessionRow(session: session, pinned: pinned, unread: prefs.attention(session).unread, workspace: outside ? title(RemoteWorkspace.normal(session.cwd), prefs) : nil)
        }
        .buttonStyle(PressRow(fill: Theme.surface))
        .contextMenu { menu(session, computer, prefs) }
      }
    }
  }

  private func workspace(_ project: Project, _ computer: Computer, _ prefs: HostPrefs, alone: Bool) -> some View {
    let host = computer.id, name = title(project.path, prefs), pinned = prefs.pinned.contains(project.path), saved = prefs.workspaces.contains(project.path)
    let open = alone ? !expanded.contains("collapsed:" + project.path) : expanded.contains(project.path)
    var actions = [
      SwipeAction(id: "create-session", label: "新会话", symbol: "plus", color: Theme.text, foreground: Theme.bg) { model.sheet = .newSession(cwd: project.path) },
      SwipeAction(id: "pin-workspace", label: pinned ? "取消置顶" : "置顶", symbol: pinned ? "pin.fill" : "pin", color: Theme.accent) { model.change(host) { if !$0.pinned.insert(project.path).inserted { $0.pinned.remove(project.path) } } },
      SwipeAction(id: "edit-workspace", label: "编辑", symbol: "pencil", color: Theme.surfaceRaised, foreground: Theme.text) { rename(project, name, host) },
    ]
    if project.sessions.isEmpty, saved { actions.append(SwipeAction(id: "forget-workspace", label: "移除", symbol: "trash", color: Theme.danger) { forget(project.path, host) }) }
    return VStack(spacing: 0) {
      SwipeRow(actions: actions, radius: 10) {
        HStack(spacing: 8) {
          Button {
            let key = alone ? "collapsed:" + project.path : project.path
            if !expanded.insert(key).inserted { expanded.remove(key) }
          } label: {
            HStack(spacing: 8) {
              Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 12.5)).foregroundStyle(Theme.textFaint).frame(width: 12)
              FolderGlyph(open: open)
              VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                  Text(name).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                  if pinned { Image(systemName: "pin.fill").font(.system(size: 11)).foregroundStyle(Theme.textFaint) }
                }
                Text(HomeWords.path(project.path)).font(.custom("Menlo", size: 12.5)).foregroundStyle(Theme.textFaint).lineLimit(1).truncationMode(.middle)
              }.frame(maxWidth: .infinity, alignment: .leading)
              if project.pending > 0 || project.running > 0 { StatusDot(color: project.pending > 0 ? Theme.warn : Theme.success) }
              Text("\(project.sessions.count)").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Theme.textFaint)
            }
            .padding(.leading, 10).padding(.vertical, 7).frame(minHeight: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("\(name)，\(project.sessions.count) 个会话，\(project.path)").accessibilityValue(open ? "已展开" : "已折叠")
          Button { model.sheet = .newSession(cwd: project.path) } label: {
            Image(systemName: "plus").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.textDim).frame(width: 24, height: 24).contentShape(Rectangle().inset(by: -8))
          }
          .buttonStyle(PressRow(radius: 6)).padding(.trailing, 10)
          .accessibilityLabel("在 \(name) 中新建会话")
        }
        .background(Theme.surface)
      }
      if open {
        Rectangle().fill(Theme.border).frame(height: Theme.hairline)
        if project.sessions.isEmpty {
          VStack(spacing: 8) {
            Text("此工作区暂无活跃会话").font(.system(size: 14)).foregroundStyle(Theme.textFaint)
            HStack(spacing: 8) {
              Button { model.sheet = .newSession(cwd: project.path) } label: {
                HStack(spacing: 4) { Image(systemName: "plus").font(.system(size: 13.5, weight: .semibold)); Text("新建会话").font(.system(size: 13.5, weight: .semibold)) }
                  .foregroundStyle(Theme.bg).padding(.horizontal, 12).frame(minHeight: 30).background(Theme.text, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
              }.buttonStyle(PressFade(to: 0.82))
              if saved {
                Button { forget(project.path, host) } label: { Text("从列表移除").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.textDim).padding(.horizontal, 12).frame(minHeight: 30) }
                  .buttonStyle(PressRow(radius: 8, fill: Theme.surfaceRaised))
              }
            }
          }.padding(14).frame(maxWidth: .infinity)
        } else { rows(project.sessions, computer, prefs, outside: false) }
      }
    }
    .card(16).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private func empty(_ computer: Computer) -> some View {
    let name = computer.paired.host.name
    return Group {
      switch LinkState(computer).phase {
      case .connecting, .reconnecting:
        NoticeCard(symbol: "folder.fill", title: "正在连接 \(name)", detail: "建立连接后会自动同步工作区与会话。", action: "添加工作区") { addWorkspace(computer) }
      case .failed:
        NoticeCard(symbol: "exclamationmark.triangle.fill", tint: Theme.warn, title: "暂时无法读取工作区", detail: Words.trouble(computer) ?? "连接失败，请检查网络后重试。", action: "重新连接") { retry(computer) }
      case .idle:
        NoticeCard(symbol: "exclamationmark.triangle.fill", tint: Theme.warn, title: "暂时无法读取工作区", detail: "连接电脑后，这里会按工作区整理全部会话。", action: "重新连接") { retry(computer) }
      case .online:
        NoticeCard(symbol: "folder.fill", title: "还没有工作区", detail: "添加一个电脑文件夹作为工作区，或直接新建会话。", action: "添加工作区") { addWorkspace(computer) }
      }
    }
  }

  /// The archived sessions as the old app listed them from the workspace menu: in a sheet, not on the page.
  private var archivedSheet: some View {
    let computer = model.computer, old = (computer.map { Array($0.sessions.values) } ?? []).filter(\.isArchived).sorted { $0.createdAt > $1.createdAt }
    return SheetScaffold(title: "已归档会话") {
      if let computer, !old.isEmpty {
        let prefs = model.prefs(computer.id)
        VStack(spacing: 0) { rows(old, computer, prefs, outside: true) { archives = false } }
          .card(10).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      } else {
        Text("当前电脑上没有已归档会话。在会话菜单中选择「停止并归档」后，历史记录会保存在这里。").font(Theme.sub).lineHeight(.exact(points: 20)).foregroundStyle(Theme.textDim).padding(.vertical, 16)
      }
      if let computer, computer.hasMoreArchive { moreButton(computer).padding(.top, Theme.Space.sm) }
    }
  }

  private var optionsSheet: some View {
    let computer = model.computer, prefs = computer.map { model.prefs($0.id) } ?? HostPrefs()
    let all = computer.map { Array($0.sessions.values) } ?? []
    let paths = projects(all.filter { !$0.isArchived }, prefs).map(\.path)
    let old = all.filter(\.isArchived).count
    let open = paths.count > 1 && paths.allSatisfy(expanded.contains)
    return SheetScaffold(title: "工作区选项") {
      ActionRow(label: "添加工作区", detail: "浏览电脑文件夹并加入工作区列表（无会话也会保留）", symbol: "folder.badge.plus") {
        options = false
        if let computer { after { addWorkspace(computer) } }
      }
      ActionRow(label: "已归档会话", detail: old > 0 ? "查看或继续 \(old) 个已归档会话" : "当前没有已归档会话", symbol: "archivebox") { options = false; after { archives = true } }
      ActionRow(label: "排序方式：" + (prefs.sort == .recent ? "最近使用" : "名称"), detail: "点按切换为按" + (prefs.sort == .recent ? "名称" : "最近使用") + "排序（置顶工作区始终在前）", symbol: "arrow.up.arrow.down") {
        if let computer { model.change(computer.id) { $0.sort = prefs.sort == .recent ? .name : .recent } }
        options = false
      }
      if paths.count > 1 {
        ActionRow(label: open ? "全部折叠" : "全部展开", detail: "展开或折叠当前所有工作区", symbol: "square.stack.3d.up") { expanded = open ? [] : Set(paths); options = false }
      }
    }
  }

  @ViewBuilder private func menu(_ session: WireSession, _ computer: Computer, _ prefs: HostPrefs) -> some View {
    let pinned = prefs.pinnedSessions.contains(session.id)
    Button(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash" : "pin") { pin(session, computer) }
    if session.isArchived {
      Button("继续", systemImage: "arrow.uturn.backward") {
        if archives { archives = false; after { binding = session } }
        else { binding = session }
      }
    } else {
      Button("文件", systemImage: "folder") { model.open(.files(host: computer.id, sid: session.id, path: "")) }
      if session.kind == .structured { Button("归档", systemImage: "archivebox") { Haptics.medium(); act { try await computer.archive(session.id) } } }
      else if computer.has("session.lifecycle.v1") { Button("停止并归档", systemImage: "archivebox") { binding = session } }
      Button("结束会话", systemImage: "stop.circle", role: .destructive) { Haptics.warning(); ending = session }
    }
  }

  // MARK: Doing

  private func open(_ session: WireSession, _ computer: Computer) {
    searching = false
    model.opened(computer.id, session.id)
    model.open(session.kind == .pty ? .terminal(host: computer.id, sid: session.id) : .session(host: computer.id, sid: session.id))
  }
  private func pin(_ session: WireSession, _ computer: Computer) {
    model.change(computer.id) { if !$0.pinnedSessions.insert(session.id).inserted { $0.pinnedSessions.remove(session.id) } }
  }
  private func add(_ cwd: String, _ host: String) {
    let path = RemoteWorkspace.normal(cwd)
    guard !path.isEmpty else { return }
    model.change(host) { $0.hidden.remove(path); if !$0.workspaces.contains(path) { $0.workspaces.append(path) } }
    filter = .all
    expanded.insert(path); expanded.remove("collapsed:" + path)
  }
  private func forget(_ path: String, _ host: String) { model.change(host) { $0.workspaces.removeAll { $0 == path }; $0.pinned.remove(path) } }

  /// With the computer its folders are walked; without it the path is typed.
  private func addWorkspace(_ computer: Computer) {
    if computer.isOnline { picking = true; return }
    prompt = Prompt(title: "添加工作区路径", message: "输入电脑上的完整文件夹路径，添加到工作区列表。", action: "添加工作区", validate: { $0.isEmpty ? "请输入文件夹路径" : nil }) { text in
      add(text, computer.id)
      return nil
    }
  }
  private func rename(_ project: Project, _ name: String, _ host: String) {
    prompt = Prompt(title: "编辑工作区名称", message: project.path + "\n\n只修改这台手机上的显示名称，清空可恢复目录原名。", text: name, action: "保存", validate: { $0.count > 60 ? "名称不能超过 60 个字符" : nil }) { text in
      model.change(host) { $0.aliases[project.path] = text.isEmpty || text == project.name ? nil : text }
      return nil
    }
  }

  /// One sheet has to be gone before the next can come.
  private func after(_ work: @escaping () -> Void) { Task { try? await Task.sleep(for: .milliseconds(380)); work() } }
  private func act(_ work: @escaping () async throws -> Void) { Task { do { try await work() } catch { failure = Failure(text: Words.error(error)) } } }

  private func more(_ computer: Computer) {
    Task {
      do { try await computer.moreArchive() }
      catch { if model.computer === computer { failure = Failure(text: Words.error(error)) } }
    }
  }
}
