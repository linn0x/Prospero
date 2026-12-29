import ProsperoKit
import SwiftUI

struct RootView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.scenePhase) private var phase
  @State private var failure: Failure?
  @State private var pairing: (title: String, message: String)?

  var body: some View {
    @Bindable var model = model
    Group {
      if let error = model.computers.loadError {
        ContentUnavailableView {
          Label("无法读取配对", systemImage: "lock")
        } description: { Text(Words.error(error)) } actions: { Button("重试") { model.wake() } }
      } else if model.computers.list.isEmpty { WelcomeHome() } else { Shell() }
    }
    .tint(Theme.accent)
    .preferredColorScheme(model.settings.scheme)
    .sheet(item: $model.sheet) { sheet in
      switch sheet {
      case .hosts: HostsSheet()
      case .more: MoreSheet()
      default: EmptyView()
      }
    }
    .toast($model.toast)
    .failure($failure)
    .alert(pairing?.title ?? "", isPresented: Binding(get: { pairing != nil }, set: { if !$0 { pairing = nil } })) { Button("OK", role: .cancel) {} } message: { Text(pairing?.message ?? "") }
    .modifier(LiveSessionUpdates())
    .onOpenURL(perform: open)
    .onChange(of: model.links.mapValues { $0.listVersion }, initial: true) { _, _ in
      model.importReadTurns()
      SessionAlerts.shared.syncAll()
    }
    .onChange(of: phase == .active ? model.visibleTurn : nil, initial: true) { _, turn in model.read(turn) }
    .onChange(of: phase) { _, now in if now == .active { model.wake() } }
  }

  /// prospero://pair?d=… pairs; prospero://host/<id> shows a computer. With
  /// `create=shell` (and `cwd`, `cmd`) a shell is started there; with
  /// `quickCreate=conversation|directory` (and `cwd`, `authMode`, `accountId`)
  /// the new-session page opens, for `directory` on the folders.
  private func open(_ url: URL) {
    guard url.scheme == "prospero" else { return }
    if url.host == "pair" {
      do { try model.pair(code: url.absoluteString); model.sheet = nil; model.paired() } catch { pairing = PairScreen.notice(error) }
    } else if url.host == "host", let id = url.pathComponents.dropFirst().first, let computer = model.links[id] {
      model.current = id
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      func value(_ name: String) -> String? { query.first { $0.name == name }?.value.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
      let create = value("create"), cwd = value("cwd")?.trimmingCharacters(in: .whitespaces)
      if create == "shell" { model.tab = .terminals; return shell(computer, cwd: cwd, typing: value("cmd")) }
      model.tab = .sessions
      guard create != nil || value("quickCreate") != nil else { return }
      model.launch = .init(browse: value("quickCreate") == "directory", agent: create, auth: value("authMode"), account: value("accountId"))
      model.sheet = .newSession(cwd: cwd)
    }
  }

  /// A link starts a shell and may fill in a command; it never runs one, so
  /// nothing that could act as the return key is typed.
  private func shell(_ computer: Computer, cwd: String?, typing: String?) {
    Task {
      do {
        let folder = if let cwd { cwd } else { try await computer.folder(RemotePlace()).cwd }
        var new = Computer.NewSession(agent: "shell", cwd: folder)
        new.kind = .pty
        let grid = TerminalLook.grid(size: model.settings.terminalSize); new.cols = grid.cols; new.rows = grid.rows
        let made = try await computer.create(new)
        var text = String.UnicodeScalarView()
        text.append(contentsOf: (typing ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }.prefix(4000))
        if !text.isEmpty { model.typing[made.id] = String(text) }
        model.tab = .terminals
        model.open(.terminal(host: computer.id, sid: made.id))
      } catch { failure = Failure(text: Words.terminal(error)) }
    }
  }
}

/// The old app's shell: 助理 or 编码 at the top, and in 编码 the sessions, with a button in the corner for a new one.
/// Terminals, runs and everything else are pages on top of the sessions.
struct Shell: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    @Bindable var model = model
    if model.tab == .assistant {
      Column(path: Binding(get: { model.paths[.assistant] ?? [] }, set: { model.paths[.assistant] = $0 })) { BotsHome().homeHeader(switch: false) }
    } else {
      Column(path: $model.codePath) { SessionsHome() }
    }
  }
}

/// A list and what is chosen from it: side by side when there is room, one over the other when not.
struct Column<Root: View>: View {
  @Binding var path: [Route]
  @ViewBuilder var root: Root
  @Environment(AppModel.self) private var model
  @Environment(\.horizontalSizeClass) private var size
  @State private var dragStart: Double?

  var body: some View {
    if size == .regular {
      GeometryReader { space in
        let wide = space.size.width >= 600 && space.size.height >= 420
        if wide {
          let width = min(380, max(256, space.size.width * model.settings.splitRatio))
          // A list of terminals or runs stays with the home column; what is opened from it goes beside.
          let lead = path.prefix { if case .home = $0 { true } else { false } }, detail = Array(path.dropFirst(lead.count))
          HStack(spacing: 0) {
            NavigationStack(path: Binding(get: { Array(lead) }, set: { if $0.count < lead.count { path = $0 } })) {
              root.navigationDestination(for: Route.self) { Destination(route: $0) }
            }.frame(width: width)
            Rectangle().fill(Theme.border).frame(width: 1).overlay {
              Color.clear.frame(width: 16).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { drag in
                  if dragStart == nil { dragStart = width; Haptics.select() }
                  model.settings.splitRatio = min(0.6, max(0.2, ((dragStart ?? width) + drag.translation.width) / space.size.width))
                }.onEnded { _ in dragStart = nil })
                .onTapGesture(count: 2) { model.settings.splitRatio = 0.38; Haptics.select() }
            }
            let rest = Binding(get: { Array(detail.dropFirst()) }, set: { path = Array(lead) + Array(detail.prefix(1)) + $0 })
            NavigationStack(path: rest) {
              Group {
                if let first = detail.first { Destination(route: first) } else { Empty(title: "选择一项", symbol: "sidebar.left") }
              }.navigationDestination(for: Route.self) { Destination(route: $0) }
            }.id(detail.first)
          }
        } else { stack }
      }
    } else { stack }
  }

  private var stack: some View {
    NavigationStack(path: $path) { root.navigationDestination(for: Route.self) { Destination(route: $0) } }
  }
}

struct Destination: View {
  var route: Route
  @Environment(AppModel.self) private var model
  var body: some View {
    switch route {
    case .session(let host, let sid): on(host) { SessionScreen(computer: $0, sid: sid, agent: nil) }
    case .subagent(let host, let sid, let agent): on(host) { SessionScreen(computer: $0, sid: sid, agent: agent) }
    case .terminal(let host, let sid): on(host) { TerminalScreen(computer: $0, sid: sid) }
    case .files(let host, let sid, let path): on(host) { FilesScreen(computer: $0, sid: sid, path: path) }
    case .preview(let host, let sid, let path, let line): on(host) { PreviewScreen(computer: $0, sid: sid, path: path, line: line) }
    case .git(let host, let sid): on(host) { GitScreen(computer: $0, sid: sid) }
    case .computer(let host): on(host) { ComputerScreen(computer: $0) }
    case .host(let host): on(host) { HostScreen(computer: $0) }
    case .accounts(let host): on(host) { AccountsScreen(computer: $0) }
    case .bot(let host, let bot, let thread): on(host) { BotChatScreen(computer: $0, bot: bot, thread: thread) }
    case .settings: SettingsScreen()
    case .home: TerminalsHome()
    case .pair(let manual): PairScreen(manual: manual)
    case .create(let host, let cwd): on(host) { NewSessionSheet(computer: $0, cwd: cwd) }
    }
  }
  @ViewBuilder private func on<Content: View>(_ host: String, @ViewBuilder _ content: (Computer) -> Content) -> some View {
    if let computer = model.links[host] { content(computer) } else { Empty(title: "这台电脑已移除", symbol: "desktopcomputer.trianglebadge.exclamationmark") }
  }
}

/// Before any computer is paired: the welcome, with the settings one tap away.
struct WelcomeHome: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    @Bindable var model = model
    NavigationStack(path: $model.path) {
      GeometryReader { space in
        ScrollView {
          Welcome(scan: { model.push(.pair(manual: false)) }, manual: { model.push(.pair(manual: true)) })
            .padding(.horizontal, Theme.Space.xl).padding(.vertical, Theme.Space.xl)
            .frame(maxWidth: .infinity, minHeight: space.size.height)
        }
      }
      .scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
      .background(Theme.bg)
      .navigationTitle("Prospero").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button { model.push(.settings) } label: { Image(systemName: "gearshape.fill").font(.system(size: 14.5)).foregroundStyle(Theme.text) }
            .accessibilityLabel("设置").accessibilityHint("打开应用、首页和设备连接设置")
        }
      }
      .navigationDestination(for: Route.self) { Destination(route: $0) }
    }
  }
}
