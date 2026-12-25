import ProsperoKit
import SwiftUI

struct RootView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.scenePhase) private var phase
  @State private var failure: Failure?

  var body: some View {
    @Bindable var model = model
    Group {
      if model.computers.list.isEmpty { Welcome() } else { Tabs() }
    }
    .tint(Color.accent)
    .preferredColorScheme(model.settings.scheme)
    .sheet(item: $model.sheet) { sheet in
      switch sheet {
      case .pair: PairSheet()
      case .hosts: HostsSheet()
      case .newSession(let cwd): NewSessionSheet(cwd: cwd)
      case .settings: NavigationStack { SettingsScreen() }
      }
    }
    .toast($model.toast)
    .failure($failure)
    .onOpenURL(perform: open)
    .onChange(of: phase) { _, now in if now == .active { model.wake() } }
  }

  /// prospero://pair?d=… pairs; prospero://host/<id> shows a computer. With
  /// `create=shell` (and `cwd`, `cmd`) a shell is started there; with
  /// `quickCreate=conversation|directory` (and `cwd`, `authMode`, `accountId`)
  /// the new-session sheet opens, for `directory` on the folders.
  private func open(_ url: URL) {
    guard url.scheme == "prospero" else { return }
    if url.host == "pair" {
      do { try model.pair(code: url.absoluteString); model.sheet = nil; model.say("已配对") } catch { model.say(PairSheet.words(error)) }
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

struct Tabs: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    @Bindable var model = model
    TabView(selection: $model.tab) {
      Tab("助理", systemImage: "sparkles", value: HomeTab.assistant) { Column(tab: .assistant) { BotsHome() } }.badge(unread)
      Tab("会话", systemImage: "bubble.left.and.bubble.right", value: HomeTab.sessions) { Column(tab: .sessions) { SessionsHome() } }.badge(waiting)
      Tab("终端", systemImage: "apple.terminal", value: HomeTab.terminals) { Column(tab: .terminals) { TerminalsHome() } }
      Tab("编排", systemImage: "square.stack.3d.up", value: HomeTab.orchestration) { Column(tab: .orchestration) { RunsHome() } }
    }
    .tabBarMinimizeBehavior(.onScrollDown)
  }
  private var unread: Int { (model.computer?.bots ?? []).reduce(0) { $0 + $1.unread } }
  private var waiting: Int { (model.computer?.sessions.values.filter(\.needsAttention).count) ?? 0 }
}

/// A list and what is chosen from it: side by side when there is room, one over the other when not.
struct Column<Root: View>: View {
  var tab: HomeTab
  @ViewBuilder var root: Root
  @Environment(AppModel.self) private var model
  @Environment(\.horizontalSizeClass) private var size
  @State private var dragStart: Double?

  var body: some View {
    @Bindable var model = model
    let path = Binding(get: { model.paths[tab] ?? [] }, set: { model.paths[tab] = $0 })
    if size == .regular {
      GeometryReader { space in
        let wide = space.size.width >= 600 && space.size.height >= 420
        if wide {
          let width = min(380, max(256, space.size.width * model.settings.splitRatio))
          HStack(spacing: 0) {
            NavigationStack { root }.frame(width: width)
            Rectangle().fill(.separator).frame(width: 1).overlay {
              Color.clear.frame(width: 16).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { drag in
                  if dragStart == nil { dragStart = width; Haptics.select() }
                  model.settings.splitRatio = min(0.6, max(0.2, ((dragStart ?? width) + drag.translation.width) / space.size.width))
                }.onEnded { _ in dragStart = nil })
                .onTapGesture(count: 2) { model.settings.splitRatio = 0.38; Haptics.select() }
            }
            let rest = Binding(get: { Array(path.wrappedValue.dropFirst()) }, set: { path.wrappedValue = Array(path.wrappedValue.prefix(1)) + $0 })
            NavigationStack(path: rest) {
              Group {
                if let first = path.wrappedValue.first { Destination(route: first, fills: false) } else { Empty(title: "选择一项", symbol: "sidebar.left") }
              }.navigationDestination(for: Route.self) { Destination(route: $0, fills: false) }
            }.id(path.wrappedValue.first)
          }
        } else { stack(path) }
      }
    } else { stack(path) }
  }

  private func stack(_ path: Binding<[Route]>) -> some View {
    NavigationStack(path: path) { root.navigationDestination(for: Route.self) { Destination(route: $0) } }
  }
}

struct Destination: View {
  var route: Route
  /// Beside the list the tabs stay; alone on the screen the page takes their place.
  var fills = true
  @Environment(AppModel.self) private var model
  var body: some View {
    page.toolbar(fills ? .hidden : .automatic, for: .tabBar)
  }
  @ViewBuilder private var page: some View {
    switch route {
    case .session(let host, let sid): on(host) { SessionScreen(computer: $0, sid: sid, agent: nil) }
    case .subagent(let host, let sid, let agent): on(host) { SessionScreen(computer: $0, sid: sid, agent: agent) }
    case .terminal(let host, let sid): on(host) { TerminalScreen(computer: $0, sid: sid) }
    case .files(let host, let sid, let path): on(host) { FilesScreen(computer: $0, sid: sid, path: path) }
    case .preview(let host, let sid, let path, let line): on(host) { PreviewScreen(computer: $0, sid: sid, path: path, line: line) }
    case .git(let host, let sid): on(host) { GitScreen(computer: $0, sid: sid) }
    case .computer(let host): on(host) { ComputerScreen(computer: $0) }
    case .accounts(let host): on(host) { AccountsScreen(computer: $0) }
    case .run(let host, let run): on(host) { RunScreen(computer: $0, run: run) }
    case .bot(let host, let bot, let thread): on(host) { BotChatScreen(computer: $0, bot: bot, thread: thread) }
    case .settings: SettingsScreen()
    }
  }
  @ViewBuilder private func on<Content: View>(_ host: String, @ViewBuilder _ content: (Computer) -> Content) -> some View {
    if let computer = model.links[host] { content(computer) } else { Empty(title: "这台电脑已移除", symbol: "desktopcomputer.trianglebadge.exclamationmark") }
  }
}

/// Before any computer is paired.
struct Welcome: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    VStack(spacing: 28) {
      Spacer()
      Image(systemName: "desktopcomputer.and.iphone").font(.system(size: 64, weight: .light)).foregroundStyle(.tint)
      VStack(spacing: 8) {
        Text("连接你的电脑").font(.title.bold())
        Text("在电脑上的 Prospero 里打开“设备”，生成配对码，然后用手机扫一下。").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
      }
      Spacer()
      VStack(spacing: 12) {
        Button { model.sheet = .pair } label: { Label("扫码配对", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity).padding(.vertical, 6) }.buttonStyle(.glassProminent)
        Text("也可以在电脑终端运行 prospero pair 得到配对码").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
      }
    }.padding(28).frame(maxWidth: 480)
  }
}
