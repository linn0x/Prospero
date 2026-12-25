import ProsperoKit
import SwiftUI

/// The top of every tab's list: which computer, and how it is reached.
struct HostButton: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    let state = LinkState(model.computer)
    Button { model.sheet = .hosts } label: {
      HStack(spacing: 6) {
        Circle().fill(state.color).frame(width: 8, height: 8)
        Text(model.computer?.paired.host.name ?? "电脑").font(.subheadline.weight(.medium)).lineLimit(1)
      }
    }
    .accessibilityLabel("电脑：\(model.computer?.paired.host.name ?? "")，\(state.text)")
  }
}

/// Shown instead of a list while the computer cannot be reached.
struct LinkGate<Content: View>: View {
  var computer: Computer
  @ViewBuilder var content: Content
  var body: some View {
    switch computer.state {
    case .online: content
    case .failed(let problem):
      ContentUnavailableView {
        Label("连接失败", systemImage: "wifi.exclamationmark")
      } description: { Text(Words.trouble(computer) ?? Words.problem(problem)) } actions: {
        Button("重新连接") { computer.connect() }.buttonStyle(.glassProminent)
      }
    case .idle:
      ContentUnavailableView { Label("未连接", systemImage: "wifi.slash") } actions: { Button("连接") { computer.connect() }.buttonStyle(.glassProminent) }
    case .connecting, .reconnecting:
      // What is known from before stays in view while the connection comes back.
      if computer.info != nil { content } else {
        VStack(spacing: 12) {
          ProgressView(); Text("正在连接…").foregroundStyle(.secondary)
          if let trouble = Words.trouble(computer) { Text(trouble).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
        }.padding(.horizontal, 32).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }
}

struct SessionsHome: View {
  @Environment(AppModel.self) private var model
  @State private var search = ""
  @State private var filter = Filter.all
  @State private var archived: [WireSession] = []
  @State private var next: String?
  @State private var loading = false
  @State private var prompt: Prompt?
  @State private var picking = false
  @State private var failure: Failure?
  @State private var ending: WireSession?
  @State private var binding: WireSession?

  enum Filter: String, CaseIterable { case all = "全部", running = "运行中", archived = "已归档" }

  var body: some View {
    Group {
      if let computer = model.computer { LinkGate(computer: computer) { list(computer) } } else { Empty(title: "没有电脑", symbol: "desktopcomputer") }
    }
    .navigationTitle("会话")
    .toolbar {
      ToolbarItem(placement: .topBarLeading) { HostButton() }
      ToolbarItemGroup(placement: .topBarTrailing) {
        menu
        Button("新建会话", systemImage: "plus") { model.sheet = .newSession(cwd: nil) }
      }
    }
    .searchable(text: $search, prompt: "搜索会话")
    .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    .sheet(isPresented: $picking) { if let computer = model.computer { FolderPicker(computer: computer, action: "添加工作区") { cwd in model.change(computer.id) { $0.hidden.remove(cwd); if !$0.workspaces.contains(cwd) { $0.workspaces.append(cwd) } } } } }
    .failure($failure)
    .sheet(item: $binding) { session in
      if let computer = model.computer { NativePicker(computer: computer, sid: session.id) { _ in model.open(.terminal(host: computer.id, sid: session.id)) } }
    }
    .confirmationDialog("结束“\(ending?.title ?? "")”？", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), titleVisibility: .visible) {
      Button("结束会话", role: .destructive) { if let ending, let computer = model.computer { computer.end(ending.id) } }
    } message: { Text("正在进行的工作会停止。") }
  }

  private var menu: some View {
    Menu("更多", systemImage: "ellipsis") {
      Picker("显示", selection: $filter) { ForEach(Filter.allCases, id: \.self) { Text(label($0)).tag($0) } }
      if let host = model.current {
        Picker("排序", selection: Binding(get: { model.prefs(host).sort }, set: { sort in model.change(host) { $0.sort = sort } })) {
          Text("最近使用").tag(HostPrefs.Sort.recent); Text("名称").tag(HostPrefs.Sort.name)
        }
        Button("添加工作区", systemImage: "folder.badge.plus") { if model.computer?.isOnline == true { picking = true } else { typeWorkspace(host) } }
        Divider()
        Button("这台电脑", systemImage: "desktopcomputer") { model.open(.computer(host: host)) }
        Button("账号与模型源", systemImage: "person.crop.circle") { model.open(.accounts(host: host)) }
      }
      Button("设置", systemImage: "gearshape") { model.sheet = .settings }
    }
  }

  /// "运行中 2": how many there are, where it is known.
  private func label(_ filter: Filter) -> String {
    let sessions = (model.computer?.sessions.values.filter { $0.agent != .shell }) ?? []
    switch filter {
    case .all: return filter.rawValue
    case .running: return "\(filter.rawValue) \(sessions.filter { !$0.isArchived && ($0.isBusy || $0.needsAttention) }.count)"
    case .archived:
      let count = Set(sessions.filter(\.isArchived).map(\.id)).union(archived.map(\.id)).count
      return count > 0 ? "\(filter.rawValue) \(count)\(next != nil ? "+" : "")" : filter.rawValue
    }
  }

  /// Without the computer its folders cannot be walked, so the path is typed.
  private func typeWorkspace(_ host: String) {
    prompt = Prompt(title: "添加工作区", message: "电脑不在线，请输入文件夹的完整路径。", placeholder: "/Users/me/project", action: "添加") { text in
      let cwd = RemoteWorkspace.normal(text)
      guard cwd.count <= 1024, cwd.hasPrefix("/") || cwd.dropFirst().hasPrefix(":\\") else { return "请输入完整路径，例如 /Users/me/project。" }
      model.change(host) { $0.hidden.remove(cwd); if !$0.workspaces.contains(cwd) { $0.workspaces.append(cwd) } }
      return nil
    }
  }

  private func matches(_ session: WireSession) -> Bool {
    guard !search.isEmpty else { return true }
    return [session.title, session.preview ?? "", session.agent.rawValue, SessionState(session).text, session.cwd].contains { $0.localizedCaseInsensitiveContains(search) }
  }

  @ViewBuilder private func list(_ computer: Computer) -> some View {
    let prefs = model.prefs(computer.id)
    let all = computer.sessions.values.filter { $0.agent != .shell && matches($0) }
    let open = all.filter { !$0.isArchived }.sorted { rank($0, prefs) > rank($1, prefs) }
    List {
      if filter == .archived {
        let rows = (all.filter(\.isArchived) + archived.filter { old in matches(old) && computer.sessions[old.id] == nil }).sorted { $0.createdAt > $1.createdAt }
        Section {
          ForEach(rows) { row($0, computer) }
          if next != nil { Button(loading ? "正在加载…" : "加载更多") { more(computer) }.disabled(loading) }
          else if rows.isEmpty { Text(loading ? "正在加载…" : "没有已归档的会话").foregroundStyle(.secondary) }
        }
      } else {
        let shown = filter == .running ? open.filter { $0.isBusy || $0.needsAttention } : open
        let waiting = shown.filter(\.needsAttention), pinned = shown.filter { prefs.pinnedSessions.contains($0.id) && !$0.needsAttention }
        if !waiting.isEmpty { Section("待处理") { ForEach(waiting) { row($0, computer) } } }
        if !pinned.isEmpty { Section("置顶") { ForEach(pinned) { row($0, computer) } } }
        if search.isEmpty, filter == .all {
          let recent = shown.filter { !$0.needsAttention && !prefs.pinnedSessions.contains($0.id) }.sorted { (prefs.opened[$0.id] ?? 0, $0.createdAt) > (prefs.opened[$1.id] ?? 0, $1.createdAt) }.prefix(model.settings.recentCount)
          // With one folder the list below is already the recent ones.
          if !recent.isEmpty, Set(shown.map(\.cwd)).count > 1 { Section("最近") { ForEach(Array(recent)) { row($0, computer) } } }
          let groups = workspaces(shown, prefs)
          ForEach(groups, id: \.cwd) { group in workspace(group, computer, prefs, among: groups.map(\.cwd)) }
        } else {
          let rest = shown.filter { !$0.needsAttention && !prefs.pinnedSessions.contains($0.id) }
          if !rest.isEmpty { Section { ForEach(rest) { row($0, computer) } } }
          if shown.isEmpty { Text(search.isEmpty ? "没有运行中的会话" : "没有找到会话").foregroundStyle(.secondary) }
        }
        if open.isEmpty, search.isEmpty, filter == .all, workspaces(shown, prefs).isEmpty {
          ContentUnavailableView { Label("还没有会话", systemImage: "bubble.left.and.text.bubble.right") } description: { Text("选一个文件夹，让 agent 在里面工作。") } actions: {
            Button("新建会话") { model.sheet = .newSession(cwd: nil) }.buttonStyle(.glassProminent)
          }.listRowBackground(Color.clear)
        }
      }
    }
    .listStyle(.insetGrouped)
    .refreshable { computer.wake(); try? await Task.sleep(for: .milliseconds(600)) }
    .onChange(of: filter) { _, now in if now == .archived, archived.isEmpty { more(computer) } }
    .onChange(of: computer.id) { archived = []; next = nil }
    .animation(.default, value: open.map(\.id))
  }

  /// What needs the user first, then what is running, then what was used last.
  private func rank(_ session: WireSession, _ prefs: HostPrefs) -> (Int, Double) {
    (session.needsAttention ? 3 : session.isBusy ? 2 : prefs.pinnedSessions.contains(session.id) ? 1 : 0, max(prefs.opened[session.id] ?? 0, Double(session.createdAt) / 1000))
  }

  private struct Folder { var cwd: String; var sessions: [WireSession] }
  private func workspaces(_ sessions: [WireSession], _ prefs: HostPrefs) -> [Folder] {
    var found = Dictionary(grouping: sessions, by: \.cwd)
    for cwd in prefs.workspaces where found[cwd] == nil { found[cwd] = [] }
    func title(_ cwd: String) -> String { prefs.aliases[cwd] ?? Words.name(cwd) }
    func latest(_ list: [WireSession]) -> Double { list.map { rank($0, prefs).1 }.max() ?? 0 }
    return found.filter { !prefs.hidden.contains($0.key) }.map { Folder(cwd: $0.key, sessions: $0.value) }.sorted { a, b in
      let pinA = prefs.pinned.contains(a.cwd), pinB = prefs.pinned.contains(b.cwd)
      if pinA != pinB { return pinA }
      return prefs.sort == .name ? title(a.cwd).localizedStandardCompare(title(b.cwd)) == .orderedAscending : latest(a.sessions) > latest(b.sessions)
    }
  }

  private func workspace(_ group: Folder, _ computer: Computer, _ prefs: HostPrefs, among all: [String]) -> some View {
    let host = computer.id, open = Binding(get: { !prefs.collapsed.contains(group.cwd) }, set: { yes in model.change(host) { if yes { $0.collapsed.remove(group.cwd) } else { $0.collapsed.insert(group.cwd) } } })
    return Section(isExpanded: open) {
      ForEach(group.sessions) { row($0, computer) }
      if group.sessions.isEmpty { Button("在这里新建会话") { model.sheet = .newSession(cwd: group.cwd) }.font(.subheadline) }
    } header: {
      HStack(spacing: 6) {
        if prefs.pinned.contains(group.cwd) { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.tint) }
        VStack(alignment: .leading, spacing: 1) {
          Text(prefs.aliases[group.cwd] ?? Words.name(group.cwd)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).textCase(nil)
          Text(Words.short(group.cwd) + (group.sessions.isEmpty ? "" : " · \(group.sessions.count) 个会话")).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head).textCase(nil)
        }
        Spacer()
        Menu("工作区操作", systemImage: "ellipsis") {
          Button("新会话", systemImage: "plus") { model.sheet = .newSession(cwd: group.cwd) }
          Button(prefs.pinned.contains(group.cwd) ? "取消置顶" : "置顶", systemImage: "pin") { model.change(host) { if !$0.pinned.insert(group.cwd).inserted { $0.pinned.remove(group.cwd) } } }
          Button("重命名", systemImage: "pencil") {
            prompt = Prompt(title: "工作区名称", message: "只在这台手机上显示。留空恢复原名。", placeholder: Words.name(group.cwd), text: prefs.aliases[group.cwd] ?? "") { name in
              guard name.count <= 60 else { return "最多 60 个字。" }
              model.change(host) { $0.aliases[group.cwd] = name.isEmpty ? nil : name }
              return nil
            }
          }
          Divider()
          Button("全部展开", systemImage: "rectangle.expand.vertical") { model.change(host) { $0.collapsed.subtract(all) } }.disabled(prefs.collapsed.isDisjoint(with: all))
          Button("全部收起", systemImage: "rectangle.compress.vertical") { model.change(host) { $0.collapsed.formUnion(all) } }.disabled(prefs.collapsed.isSuperset(of: all))
          if group.sessions.isEmpty { Button("从列表移除", systemImage: "minus.circle", role: .destructive) { model.change(host) { $0.workspaces.removeAll { $0 == group.cwd }; $0.hidden.insert(group.cwd) } } }
        }.labelStyle(.iconOnly).font(.subheadline)
      }
    }
  }

  private func row(_ session: WireSession, _ computer: Computer) -> some View {
    let pinned = model.prefs(computer.id).pinnedSessions.contains(session.id)
    return Button {
      model.opened(computer.id, session.id)
      model.open(session.kind == .pty ? .terminal(host: computer.id, sid: session.id) : .session(host: computer.id, sid: session.id))
    } label: { SessionRow(session: session, pinned: pinned).contentShape(Rectangle()) }
    .buttonStyle(.plain)
    .swipeActions(edge: .leading) {
      Button(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash" : "pin") { Haptics.medium(); model.change(computer.id) { if !$0.pinnedSessions.insert(session.id).inserted { $0.pinnedSessions.remove(session.id) } } }.tint(.orange)
      if !session.isArchived { Button("文件", systemImage: "folder") { model.open(.files(host: computer.id, sid: session.id, path: "")) } }
    }
    .swipeActions(edge: .trailing) {
      if session.isArchived {
        Button("继续", systemImage: "arrow.uturn.backward") { if NativePicker.needed(session, computer) { binding = session } else { act { try await computer.resume(session.id) } } }.tint(.green)
      } else {
        Button("结束", systemImage: "stop.circle") { Haptics.warning(); ending = session }.tint(.red)
        if session.kind == .structured { Button("归档", systemImage: "archivebox") { Haptics.medium(); act { try await computer.archive(session.id) } }.tint(.indigo) }
      }
    }
  }

  private func act(_ work: @escaping () async throws -> Void) { Task { do { try await work() } catch { failure = Failure(text: Words.error(error)) } } }

  private func more(_ computer: Computer) {
    guard !loading else { return }
    loading = true
    Task {
      defer { loading = false }
      do {
        let page = try await computer.history(after: next)
        archived += page.sessions.filter { new in !archived.contains { $0.id == new.id } }
        next = page.next
      } catch { failure = Failure(text: Words.error(error)) }
    }
  }
}

struct SessionRow: View {
  var session: WireSession
  var pinned = false
  var body: some View {
    let state = SessionState(session)
    HStack(spacing: 12) {
      AgentMark(agent: session.agent.rawValue)
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(session.title.isEmpty ? Agents.name(session.agent.rawValue) : session.title).font(.body).foregroundStyle(.primary).lineLimit(1)
          if session.kind == .pty { Text("TUI").font(.caption2.weight(.semibold)).padding(.horizontal, 5).padding(.vertical, 1).background(.quaternary, in: Capsule()).foregroundStyle(.secondary) }
          if pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.orange) }
        }
        Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 4)
      if session.needsAttention || session.isBusy {
        HStack(spacing: 4) {
          if session.isBusy, !session.needsAttention { ProgressView().controlSize(.mini) }
          Text(session.pending > 1 ? "\(state.text) \(session.pending)" : state.text).font(.caption.weight(.medium)).foregroundStyle(state.color)
        }
      }
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .combine)
  }
  private var subtitle: String {
    if let preview = session.preview?.trimmingCharacters(in: .whitespacesAndNewlines), !preview.isEmpty { return preview.replacingOccurrences(of: "\n", with: " ") }
    return [Agents.name(session.agent.rawValue), session.model, Words.ago(session.createdAt)].compactMap { $0 }.joined(separator: " · ")
  }
}
