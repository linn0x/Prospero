import ProsperoKit
import SwiftUI

/// A terminal that runs on the computer: the page of the old app, with its own bar at the top,
/// the terminal, and the key bar under it.
struct TerminalScreen: View {
  var computer: Computer
  var sid: String
  @Environment(AppModel.self) private var model
  @Environment(\.displayScale) private var displayScale
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dismiss) private var dismiss
  /// Without a size of the user's own the terminal follows the system's text size.
  @ScaledMetric(relativeTo: .body) private var scale = 1.0
  @State private var pane = Pane()
  @State private var failure: Failure?
  @State private var full = false
  @State private var keyboard = false
  /// The bars are away until the screen is tapped.
  @State private var shown = true
  @State private var touched = false
  /// Where the page ends and where the keys begin, on the screen: what lies between is covered.
  @State private var bottom = 0.0
  @State private var keysTop = 0.0
  /// How far the terminal is moved up under the keyboard.
  @State private var lift = 0.0
  @State private var binding = false
  @State private var menu = false
  @State private var switching = false
  @State private var archiving = false
  @State private var resuming = false
  @State private var closing = false
  @State private var deleting = false
  @State private var restarting = false
  @State private var searching = false
  @State private var query = ""
  @State private var extract: TerminalText?
  @State private var composer = true
  @AppStorage("prospero.perfHud.v1") private var reading = false
  @FocusState private var typing: Bool
  @FocusState private var finding: Bool

  private var session: WireSession? { computer.sessions[sid] }
  private var shell: Bool { session?.agent == .shell && session?.kind == .pty }
  private var ended: Bool {
    if session?.isOver == true { return true }
    if case .exited = pane.status.phase { return true }
    return false
  }
  /// Keys go nowhere while the terminal is not open on the computer.
  private var frozen: Bool { !ended && pane.status.phase != .live && pane.status.phase != .connecting }

  var body: some View {
    ZStack(alignment: .bottom) {
      VStack(spacing: 0) {
        if !full {
          if !computer.isOnline { lost }
          if searching { search }
          if session?.isArchived == true {
            Text("已归档 · 终端历史只读").font(.system(size: 14.5)).foregroundStyle(Theme.accent)
              .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).background(TerminalLook.background)
          }
        }
        // The keys and the keyboard lie over the terminal. A program that draws the whole screen is given the
        // room that is left; anything else keeps its grid and is moved up, so nothing in it is drawn again.
        screen.padding(.bottom, keyboard && !ended && pane.whole ? cover : 0)
      }
      .onGeometryChange(for: Double.self) { $0.frame(in: .global).maxY } action: { bottom = $0 }
      .ignoresSafeArea(.keyboard, edges: .bottom)
      if !ended {
        // Kept in the tree while hidden: the field in it must be there to take the keyboard.
        let visible = shown || keyboard || frozen
        KeyBar(pane: pane, agent: session?.agent.rawValue ?? "shell", frozen: frozen, composer: $composer, typing: $typing,
               system: model.settings.terminalSize == nil,
               resize: { step in pane.wide = false; model.settings.terminalSize = step == 0 ? nil : TerminalLook.step(size(UIScreen.main.bounds.width), by: step) },
               find: { searching = true; finding = true },
               extract: { extract = pane.text() },
               retry: retry)
          .background { TerminalLook.background.ignoresSafeArea(edges: .bottom) }
          .onGeometryChange(for: Double.self) { $0.frame(in: .global).minY } action: { keysTop = $0 }
          .opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
      }
    }
    .overlay(alignment: .top) {
      if !full, shown, !keyboard { bar.background { TerminalLook.background.ignoresSafeArea(edges: .top) }.transition(.opacity) }
    }
    // One colour to every edge: the bars are part of the terminal, not frames around it.
    .background { TerminalLook.background.ignoresSafeArea() }
    .overlay(alignment: .topTrailing) {
      // In full screen the two controls float where the status bar was.
      if full {
        HStack(spacing: 0) {
          Button { menu = true } label: { Sym("ellipsis.circle", 18).foregroundStyle(Theme.textDim).frame(width: 44, height: 44) }.accessibilityLabel("更多会话操作")
          Button { full = false } label: { Sym("arrow.down.right.and.arrow.up.left", 17).foregroundStyle(Theme.textDim).frame(width: 44, height: 44) }.accessibilityLabel("退出终端全屏")
        }
        .buttonStyle(PressFade(to: 0.5)).card(10).padding(.trailing, 8).padding(.top, 14).ignoresSafeArea(edges: .top)
      }
    }
    .toolbar(.hidden, for: .navigationBar)
    // Seen once on arriving, so that the way back is known; then out of the way.
    .task { try? await Task.sleep(for: .seconds(2.5)); if !touched, !keyboard, !ended { withAnimation(.easeOut(duration: 0.3)) { shown = false } } }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in withAnimation(.easeOut(duration: 0.2)) { keyboard = true } }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in withAnimation(.easeOut(duration: 0.2)) { keyboard = false } }
    .statusBarHidden(full)
    .failure($failure)
    .sheet(isPresented: $menu) { more }
    .sheet(isPresented: $closing) { confirm(shell ? "关闭终端" : "结束会话", "电脑端会话进程会被终止，未完成的工作可能丢失。", shell ? "关闭终端" : "结束电脑端会话") { computer.end(sid); closing = false; dismiss() } }
    .sheet(isPresented: $deleting) { confirm("删除终端", "删除这个已结束的终端记录，工作目录中的文件会保留。", "删除终端") { computer.end(sid); computer.forget(sid); deleting = false; dismiss() } }
    .sheet(item: $extract) { ExtractSheet(text: $0) }
    .sheet(isPresented: $archiving) {
      if let session, NativePicker.needed(session, computer) {
        NativePicker(computer: computer, sid: sid, archiving: true) { _ in archiving = false; dismiss() }
      } else { LifecycleSheet(computer: computer, sid: sid, archive: true) { archiving = false; dismiss() } }
    }
    .sheet(isPresented: $resuming) { LifecycleSheet(computer: computer, sid: sid, archive: false) { resuming = false; retry() } }
    .sheet(isPresented: $switching) {
      SessionSwitcher(sessions: switchable, current: sid) { next in
        switching = false
        guard !model.path.isEmpty, let chosen = computer.sessions[next] else { return }
        model.path[model.path.count - 1] = chosen.kind == .pty ? .terminal(host: computer.id, sid: next) : .session(host: computer.id, sid: next)
      }
    }
    .sheet(isPresented: $binding) { NativePicker(computer: computer, sid: sid) { _ in pane.close(); pane.open(computer, sid) } }
    .onAppear {
      pane.say = { model.say($0) }
      pane.tapped = { mouse, _ in
        touched = true
        if keyboard, composer { typing = false; withAnimation(.easeOut(duration: 0.18)) { shown = false } }
        // A tap that the program takes as a click only ever brings the bars, so that they can always be reached.
        else { withAnimation(.easeOut(duration: 0.18)) { shown = mouse ? true : !shown } }
      }
      pane.pending = model.typing.removeValue(forKey: sid)
      pane.open(computer, sid)
    }
    .onDisappear { pane.close(); pane.tapped = nil; pane.say = nil }
  }

  private var cover: Double { max(0, bottom - keysTop) }
  private func size(_ width: Double) -> Double { model.settings.terminalSize.map(TerminalLook.snap) ?? TerminalLook.standard(width: width, scale: scale) }

  // MARK: The bar at the top

  private var displayTitle: String {
    if !pane.title.isEmpty { return pane.title }
    if let title = session?.title, !title.isEmpty { return title }
    return shell ? "Shell 终端" : "终端"
  }

  private var bar: some View {
    HStack(spacing: 8) {
      Button { dismiss() } label: { Sym("chevron.left", 16, .semibold).foregroundStyle(Theme.text).frame(width: 28, height: 28).contentShape(Rectangle().inset(by: -8)) }
        .buttonStyle(PressFade(to: 0.5)).accessibilityLabel("返回项目会话列表")
      let name = displayTitle, others = switchable.count > 1
      Button { switching = true } label: {
        VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 5) {
            Text(name).font(.system(size: 15, weight: .semibold)).tracking(-0.2).foregroundStyle(Theme.text).lineLimit(1)
            if others { Image(systemName: "chevron.down").font(.system(size: 12.5)).foregroundStyle(Theme.textDim) }
          }
          HStack(spacing: 4) {
            Circle().fill(Theme.status(ended ? "done" : session?.status.rawValue ?? "starting")).frame(width: 5, height: 5)
            Text(meta).font(.system(size: 12)).foregroundStyle(Theme.textDim).lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }
      .buttonStyle(PressFade()).disabled(!others)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(others ? "当前会话 \(name)，切换到其他会话" : "\(name)，\(meta)")
      HStack(spacing: 2) {
        // Files, changes and closing are in the menu: the bar keeps what is used while reading.
        tool("arrow.up.left.and.arrow.down.right", 14, Theme.textDim, "终端全屏") { full = true }
        tool("ellipsis.circle", 15, Theme.textDim, "更多会话操作") { menu = true }
      }
    }
    .padding(.horizontal, 10).frame(minHeight: 36)
  }
  /// Every session of the computer, as the old title's switcher listed them: those that wait or run first, then the newest.
  private var switchable: [WireSession] {
    func rank(_ session: WireSession) -> Int { session.status == .waitingApproval ? 0 : session.status == .running || session.status == .starting ? 1 : 2 }
    return computer.sessions.values.filter { !$0.isArchived || $0.id == sid }.sorted { (rank($0), $1.createdAt) < (rank($1), $0.createdAt) }
  }
  private func tool(_ symbol: String, _ points: Double, _ tint: Color, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Sym(symbol, points).foregroundStyle(tint).frame(width: 28, height: 28).contentShape(Rectangle().inset(by: -6)) }
      .buttonStyle(PressFade(to: 0.5)).accessibilityLabel(label)
  }
  private var meta: String {
    guard let session else { return "终端" }
    let words = ["starting": "启动中", "running": "运行中", "waiting_approval": "待审批", "waiting_input": "待回答", "idle": "空闲就绪", "completed": "运行完毕", "done": "会话结束", "died": "已退出"]
    let status = shell && !ended ? "终端已打开" : words[session.status.rawValue] ?? (ended ? "会话结束" : session.status.rawValue)
    return [session.agent.rawValue, session.accountName ?? "", status, session.pending > 0 ? "\(session.pending) 项待处理" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  private var lost: some View {
    HStack(spacing: 8) {
      Circle().fill(Theme.warn).frame(width: 7, height: 7)
      Text({ if case .failed(let problem) = computer.state { "连接失败 · \(Words.trouble(computer) ?? Words.problem(problem))" } else { "连接已中断 · 正在自动恢复" } }())
        .font(.system(size: 13.5)).foregroundStyle(Theme.warn).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
      Button("重试") { retry() }.font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text).buttonStyle(PressFade())
    }
    .padding(.horizontal, 12).padding(.vertical, 8).background(Theme.warnBg)
  }

  private var search: some View {
    HStack(spacing: 8) {
      Sym("magnifyingglass", 16).foregroundStyle(Theme.textFaint)
      TextField("查找终端内容", text: $query).font(.system(size: 15.5)).foregroundStyle(Theme.text).focused($finding)
        .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
        .onSubmit { pane.search(query, step: 1) }
        .onChange(of: query) { _, now in pane.search(now) }
      if let found = pane.found { Text(found.of == 0 ? "无结果" : "\(found.at)/\(found.of)").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Theme.textFaint) }
      HStack(spacing: 0) {
        glyph("↑", "上一个匹配") { pane.search(query, step: 1) }
        glyph("↓", "下一个匹配") { pane.search(query, step: -1) }
        glyph("×", "关闭查找") { searching = false; query = ""; pane.search("") }
      }
    }
    .padding(.leading, 12).frame(minHeight: 48)
    .background(Theme.surface)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
  }
  private func glyph(_ text: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Text(text).font(.system(size: 20)).foregroundStyle(Theme.textDim).frame(width: 44, height: 44) }.buttonStyle(PressFade(to: 0.5)).accessibilityLabel(label)
  }

  // MARK: The terminal

  private var screen: some View {
    GeometryReader { space in
      let chosen = size(space.size.width)
      let points = pane.wide ? TerminalLook.fitting(TerminalLook.wideColumns, width: space.size.width - 9, upTo: chosen) : chosen
      let cell = TerminalLook.cell(size: points, scale: displayScale)
      let grid = TerminalLook.grid(in: space.size, cell: cell)
      let proposed = TerminalSize(cols: UInt16(clamping: grid.cols), rows: UInt16(clamping: grid.rows))
      let drawn = pane.desktop ?? proposed
      let width = Double(drawn.cols) * cell.width + 0.5, height = Double(drawn.rows) * cell.height + 0.5
      let zoom = pane.desktop == nil ? 1.0 : max(0.01, min(1, (space.size.width - TerminalLook.gutter) / width, space.size.height / height))
      // Up by what the keyboard covers, less the rows at the foot that hold nothing. Only ever further up
      // while the keyboard stays: a program that draws its last lines again and again, now more of them
      // and now fewer, would otherwise move the whole picture each time.
      let need = keyboard && !ended && !pane.whole ? max(0, cover - Double(pane.empty) * cell.height * zoom) : 0
      let active = keyboard && !ended && !pane.whole
      TerminalHost(pane: pane, size: points, dark: scheme == .dark, direct: !composer && !ended) { pane.wide = false; model.settings.terminalSize = $0 }
        .frame(width: width, height: height)
        .scaleEffect(zoom, anchor: .bottomLeading)
        .onChange(of: proposed, initial: true) { _, size in pane.layout(size) }
        .padding(.leading, TerminalLook.inset.leading).padding(.bottom, TerminalLook.inset.bottom)
        .offset(y: -lift).animation(.easeOut(duration: 0.2), value: lift)
        .frame(width: space.size.width, height: space.size.height, alignment: .bottomLeading)
        .clipped()
        .onChange(of: need, initial: true) { _, need in
          // Back down only when the keyboard has gone, or when so little is left (a cleared screen) that
          // half of what can be seen would be empty.
          if !active || need > lift || lift - need > (space.size.height - cover) / 2 { lift = need }
        }
        .onChange(of: active) { _, active in if !active { lift = 0 } }
    }
    .background(TerminalLook.background.ignoresSafeArea(.container, edges: .horizontal))
    .overlay { if ended { over } else if frozen { stopped } }
    .overlay(alignment: .topTrailing) { if reading { gauge } }
    .onAppear { pane.metered = reading }
    .onChange(of: reading) { pane.metered = reading }
  }

  /// Frames, throughput and what draws the terminal, in its top right corner.
  private var gauge: some View {
    HStack(spacing: 10) {
      if let perf = pane.perf {
        Text(verbatim: "\(perf.fps) fps").foregroundStyle(perf.fps >= 50 ? Theme.success : perf.fps >= 40 ? Theme.warn : Theme.danger)
        Text(verbatim: "\(perf.kb) KB/s").foregroundStyle(Theme.text)
        Text(pane.renderer).foregroundStyle(pane.renderer == "metal" ? Theme.success : Theme.warn)
      } else {
        Text("等待终端输出…").foregroundStyle(Theme.textDim)
      }
    }
    .font(.custom("Menlo", size: 12.5))
    .padding(.horizontal, 10).padding(.vertical, 5)
    .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous).strokeBorder(Theme.border, lineWidth: 1 / UIScreen.main.scale) }
    .padding(8).allowsHitTesting(false)
    .accessibilityElement(children: .combine).accessibilityLabel("终端性能读数")
  }

  /// Over a terminal that takes no keys: why, and the way back.
  private var stopped: some View {
    let text: String = switch pane.status.phase {
    case .failed(let reason): reason == RemoteTerminal.silent ? "电脑没有回应；终端输入已冻结。" : reason.isEmpty ? "无法打开这个终端。" : reason.contains("not allowed") ? Words.noShell : reason
    default: "主机未连接；终端输入已冻结，断线期间的按键不会自动重放。"
    }
    return ZStack {
      (scheme == .dark ? Color(red: 11 / 255, green: 13 / 255, blue: 18 / 255).opacity(0.72) : Color(red: 242 / 255, green: 244 / 255, blue: 247 / 255).opacity(0.82))
      VStack(spacing: 12) {
        Text(text).font(.system(size: 14.5)).lineSpacing(3).foregroundStyle(Theme.warn).multilineTextAlignment(.center)
        Button(action: retry) {
          Text("重试连接").font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.onAccent).padding(.horizontal, 13).padding(.vertical, 8)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }.buttonStyle(PressFade(to: 0.7))
      }
      .padding(16).frame(maxWidth: 340).card(14, fill: Theme.warnBg).padding(24)
    }
  }

  /// A terminal that has ended keeps its last screen; what can still be done with it stands at the top.
  private var over: some View {
    VStack(spacing: 12) {
      Text("终端已结束。").font(.system(size: 14.5)).foregroundStyle(Theme.warn)
      Wrap(spacing: 10) {
        act("选词/链接") { extract = pane.text() }
        act("复制全部") { pane.copyAll() }
        act("查找") { searching = true; finding = true }
        if shell { act(restarting ? "正在重启…" : "重启终端", "arrow.clockwise") { restart() }.disabled(restarting) }
        else if let session, session.isArchived, computer.has("session.lifecycle.v1") {
          act("继续终端", "arrow.uturn.backward") { resume(session) }.disabled(!computer.isOnline)
        }
        act("删除", "trash") { deleting = true }
        if !computer.isOnline { act("重连设备") { retry() } }
      }
    }
    .padding(16).frame(maxWidth: 340).card(14, fill: Theme.warnBg)
    .padding(.top, 12).padding(.horizontal, 24)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
  private func act(_ title: String, _ symbol: String? = nil, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if let symbol { Sym(symbol, 18) }
        Text(title).font(.system(size: 15.5, weight: .semibold))
      }
      .foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 44)
      .background(Color(red: 0x3A / 255, green: 0x5B / 255, blue: 0xA8 / 255), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }.buttonStyle(PressFade(to: 0.7))
  }

  // MARK: Sheets

  private var more: some View {
    let pinned = model.prefs(computer.id).pinnedSessions.contains(sid)
    return SheetScaffold(title: session?.title.isEmpty == false ? session!.title : "终端") {
      ActionRow(label: pinned ? "取消置顶会话" : "置顶会话", detail: "固定在首页与工作区侧栏顶部，方便快速切回", symbol: pinned ? "pin.fill" : "pin") {
        model.change(computer.id) { if !$0.pinnedSessions.insert(sid).inserted { $0.pinnedSessions.remove(sid) } }
        menu = false
      }
      if !ended, pane.status.canSizePhone, pane.status.acceptsInput {
        let held = pane.status.phoneSizing
        ActionRow(label: held ? "恢复电脑尺寸" : "适配手机", detail: held ? "继续按电脑的宽度查看" : "调整终端行列，离开时恢复", symbol: held ? "desktopcomputer" : "iphone") {
          menu = false
          if held { pane.returnSize() } else { pane.fitPhone() }
        }
      }
      if !ended, let session { LiveSessionAction(computer: computer, session: session) { menu = false } }
      ActionRow(label: searching ? "关闭搜索" : "搜索会话内容", detail: "在终端缓冲区中查找内容", symbol: "magnifyingglass") {
        menu = false
        if searching { searching = false; query = ""; pane.search("") } else { searching = true; finding = true }
      }
      ActionRow(label: reading ? "关闭性能读数" : "显示性能读数", detail: "终端右上角显示帧率、吞吐和实际渲染器", symbol: "speedometer") { menu = false; reading.toggle() }
      ActionRow(label: "浏览项目文件", detail: "查看工作区目录结构与文件内容", symbol: "folder.fill") { menu = false; model.push(.files(host: computer.id, sid: sid, path: "")) }
      ActionRow(label: "查看项目改动", detail: "查看 Git 分支、工作树状态与代码改动", symbol: "arrow.triangle.branch") { menu = false; model.push(.git(host: computer.id, sid: sid)) }
      if let session, session.isArchived, !shell, computer.has("session.lifecycle.v1") {
        ActionRow(label: "继续终端", detail: "使用原来的工作区、账号和模型", symbol: "arrow.uturn.backward", disabled: !computer.isOnline) { menu = false; resume(session) }
      }
      if !shell, !ended { ActionRow(label: "重新启动", detail: "在同一目录重新打开这个终端", symbol: "arrow.clockwise") { menu = false; restart() } }
      if let session, !session.isArchived, !ended {
        ActionRow(label: "停止并归档", detail: "停止执行、释放资源并保留历史", symbol: "archivebox") { menu = false; archiving = true }
      }
      if ended {
        ActionRow(label: "删除终端", detail: "删除这条已结束的终端记录", symbol: "trash", destructive: true) { menu = false; deleting = true }
      } else {
        ActionRow(label: "关闭终端", detail: "终止电脑端会话进程", symbol: "trash", destructive: true) { menu = false; closing = true }
      }
    }
  }

  private func confirm(_ title: String, _ note: String, _ action: String, run: @escaping () -> Void) -> some View {
    SheetScaffold(title: title) {
      SheetNote(text: note)
      Button { Haptics.warning(); run() } label: {
        Text(action).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.danger)
          .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
          .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
      }.buttonStyle(PressFade(to: 0.7)).accessibilityLabel("确认" + action)
    }
  }

  private func retry() {
    if computer.isOnline { pane.close(); pane.open(computer, sid) } else { computer.wake(); computer.connect() }
  }

  private func resume(_ session: WireSession) {
    if NativePicker.needed(session, computer) { binding = true } else { resuming = true }
  }

  /// A new terminal in the same folder takes this one's place.
  private func restart() {
    guard let session, !restarting else { return }
    restarting = true
    Task {
      defer { restarting = false }
      do {
        var new = Computer.NewSession(agent: session.agent.rawValue, cwd: session.cwd)
        new.kind = .pty
        new.accountId = session.accountId; new.approvalPolicy = session.approvalPolicy
        new.model = session.model; new.effort = session.effort
        let grid = TerminalLook.grid(size: model.settings.terminalSize)
        new.cols = grid.cols; new.rows = grid.rows
        let made = try await computer.create(new)
        if !session.isOver { computer.end(sid) }
        if shell { computer.forget(sid) }
        model.path = Array(model.path.dropLast()) + [.terminal(host: computer.id, sid: made.id)]
      } catch { failure = Failure(text: Words.terminal(error)) }
    }
  }
}

/// Children side by side, going on to a new line when the row is full; each line is centered.
struct Wrap: Layout {
  var spacing = 8.0
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let lines = lines(proposal.width ?? .infinity, subviews)
    return CGSize(width: lines.map(\.width).max() ?? 0, height: lines.reduce(0) { $0 + $1.height } + spacing * Double(max(0, lines.count - 1)))
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    for line in lines(bounds.width, subviews) {
      var x = bounds.minX + (bounds.width - line.width) / 2
      for index in line.items {
        let size = subviews[index].sizeThatFits(.unspecified)
        subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
      y += line.height + spacing
    }
  }
  private func lines(_ width: Double, _ subviews: Subviews) -> [(items: [Int], width: Double, height: Double)] {
    var lines: [(items: [Int], width: Double, height: Double)] = []
    for index in subviews.indices {
      let size = subviews[index].sizeThatFits(.unspecified)
      if let last = lines.last, last.width + spacing + size.width <= width {
        lines[lines.count - 1] = (last.items + [index], last.width + spacing + size.width, max(last.height, size.height))
      } else { lines.append(([index], size.width, size.height)) }
    }
    return lines
  }
}

/// The text of the terminal and the links in it, to copy or to open.
private struct ExtractSheet: View {
  var text: TerminalText
  @Environment(AppModel.self) private var model

  var body: some View {
    SheetScaffold(title: "终端文字与链接") {
      VStack(alignment: .leading, spacing: 12) {
        if !text.links.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            caption("识别到的链接（可一键打开登录或预览）")
            ForEach(text.links.prefix(6), id: \.self) { link in
              VStack(alignment: .leading, spacing: 8) {
                Text(link).font(.custom("Menlo", size: 13.5)).lineSpacing(3).foregroundStyle(Theme.accent).lineLimit(2).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                  Spacer(minLength: 0)
                  small("复制") { UIPasteboard.general.string = link; model.say("已复制链接") }.accessibilityLabel("复制链接 \(link)")
                  Button { if let url = ChatLink.url(link) { UIApplication.shared.open(url) } else { model.say("无法打开该链接") } } label: {
                    Text("打开").font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.bg).padding(.horizontal, 12).frame(minHeight: 32)
                      .background(Theme.text, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                  }.buttonStyle(PressFade(to: 0.7)).accessibilityLabel("打开链接 \(link)")
                }
              }
              .padding(10).card(10, fill: Theme.bg)
            }
          }
        }
        HStack(spacing: 8) {
          caption("长按可自由划选复制文字")
          Spacer(minLength: 0)
          small("复制近期") { if !text.recent.isEmpty { UIPasteboard.general.string = text.recent; model.say("已复制近期输出") } }
          small("复制全部") { if !text.full.isEmpty { UIPasteboard.general.string = text.full; model.say("已复制全部输出") } }
        }
        ScrollView {
          Text(text.recent.isEmpty ? "当前终端暂无可提取文字。" : text.recent).font(.custom("Menlo", size: 13.5)).lineSpacing(3.5).foregroundStyle(Theme.text)
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxHeight: 280).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      }
    }
  }
  private func caption(_ text: String) -> some View { Text(text).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textDim) }
  private func small(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text).padding(.horizontal, 10).frame(minHeight: 32).card(8, fill: Theme.surfaceRaised)
    }.buttonStyle(PressFade(to: 0.7))
  }
}
