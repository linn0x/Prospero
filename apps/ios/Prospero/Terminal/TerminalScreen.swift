import ProsperoKit
import SwiftTerm
import SwiftUI

/// A terminal that runs on the computer.
struct TerminalScreen: View {
  var computer: Computer
  var sid: String
  @Environment(AppModel.self) private var model
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dismiss) private var dismiss
  /// Without a size of the user's own it follows the system's text size.
  @ScaledMetric(relativeTo: .body) private var scaled = 13.0
  @State private var pane = Pane()
  @State private var failure: Failure?
  @State private var finding: Found?
  @State private var asking: RunAsk?
  @State private var full = false
  @State private var binding = false

  private var session: WireSession? { computer.sessions[sid] }

  var body: some View {
    @Bindable var pane = pane
    let size = model.settings.terminalSize ?? min(20, max(8, scaled.rounded()))
    VStack(spacing: 0) {
      GeometryReader { space in
        TerminalHost(pane: pane, size: pane.wide ? TerminalHost.fitting(88, width: space.size.width, upTo: size) : pane.columns.map { TerminalHost.fitting($0, width: space.size.width, upTo: size) } ?? size, dark: scheme == .dark) { pane.wide = false; model.settings.terminalSize = $0 }
      }
      .padding(.horizontal, 6)
      .overlay { cover }
      .overlay(alignment: .topTrailing) {
        if full { Button("退出全屏", systemImage: "arrow.down.right.and.arrow.up.left") { full = false }.labelStyle(.iconOnly).buttonStyle(.glass).padding(10) }
      }
      if !full, pane.status.phase == .live || pane.status.phase == .connecting { KeyBar(pane: pane, newline: Self.newline(session?.agent.rawValue)) }
    }
    .background(scheme == .dark ? Color.black : Color.white)
    .navigationTitle(session?.title.isEmpty == false ? session!.title : "终端").navigationBarTitleDisplayMode(.inline)
    .toolbar(full ? .hidden : .automatic, for: .navigationBar)
    .statusBarHidden(full)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu("更多", systemImage: "ellipsis") {
          Button("粘贴", systemImage: "doc.on.clipboard") { pane.paste() }
          Button("查找与链接", systemImage: "magnifyingglass") { finding = Found(text: pane.text()) }
          Button("复制全部", systemImage: "doc.on.doc") { UIPasteboard.general.string = pane.text(); Haptics.success(); model.say("已复制") }
          ControlGroup {
            Button("缩小", systemImage: "textformat.size.smaller") { pane.wide = false; model.settings.terminalSize = max(8, size - 1) }
            Button("放大", systemImage: "textformat.size.larger") { pane.wide = false; model.settings.terminalSize = min(20, size + 1) }
          }
          Button("跟随系统字号", systemImage: "arrow.counterclockwise") { pane.wide = false; model.settings.terminalSize = nil }
          Toggle("88 列", systemImage: "arrow.left.and.right", isOn: $pane.wide)
          Button("全屏", systemImage: "arrow.up.left.and.arrow.down.right") { full = true }
          Divider()
          if let session, NativePicker.needed(session, computer) { Button("接回原生对话…", systemImage: "link") { binding = true } }
          Button("重新启动", systemImage: "arrow.clockwise") { restart() }
          Button(session?.isOver == true ? "删除终端" : "关闭终端", systemImage: session?.isOver == true ? "trash" : "xmark.circle", role: .destructive) { close() }
        }
      }
    }
    .failure($failure)
    .asking($asking)
    .sheet(item: $finding) { FindSheet(found: $0) }
    .sheet(isPresented: $binding) { NativePicker(computer: computer, sid: sid) { _ in pane.close(); pane.open(computer, sid) } }
    .onAppear {
      pane.problem = { failure = Failure(text: $0) }
      pane.pending = model.typing.removeValue(forKey: sid)
      pane.open(computer, sid)
    }
    .onDisappear { pane.close() }
  }

  /// What makes a new line in the agent's own input without sending it.
  private static func newline(_ agent: String?) -> String? {
    switch agent {
    case "claude", "shell": "\u{1b}\r"
    case "codex", "agy", "pi", "opencode", "grok", "trae", "deepseek": "\u{1b}[13;2u"
    default: nil
    }
  }

  @ViewBuilder private var cover: some View {
    switch pane.status.phase {
    case .reconnecting:
      VStack(spacing: 10) { ProgressView(); Text("连接中断，输入已暂停").font(.footnote); Button("重试连接") { computer.wake() }.buttonStyle(.glass) }.padding(20).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
    case .failed(let reason):
      VStack(spacing: 10) {
        Label(reason == RemoteTerminal.silent ? "电脑没有回应" : reason.isEmpty ? "无法打开这个终端" : reason.contains("not allowed") ? Words.noShell : reason, systemImage: "exclamationmark.triangle").font(.footnote)
        Button("重试") { pane.close(); pane.open(computer, sid) }.buttonStyle(.glass)
      }.padding(20).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 24)
    case .exited:
      VStack { Spacer(); HStack { Text("终端已结束").font(.footnote.weight(.medium)); Button("重新启动") { restart() }.font(.footnote.weight(.medium)) }.padding(.horizontal, 14).padding(.vertical, 9).glassEffect(.regular, in: .capsule).padding(.bottom, 12) }
    default: EmptyView()
    }
  }

  /// What runs in it would stop, so it is asked first.
  private func close() {
    let over = session?.isOver == true
    asking = RunAsk(title: over ? "删除这个终端？" : "关闭这个终端？", message: over ? "它的记录会从列表里移除。" : "正在里面运行的程序会被终止。", action: over ? "删除" : "关闭终端") {
      Haptics.warning()
      computer.end(sid)
      if over { computer.forget(sid) }
      dismiss()
    }
  }

  /// A new terminal in the same folder takes this one's place.
  private func restart() {
    guard let session else { return }
    Task {
      do {
        var new = Computer.NewSession(agent: session.agent.rawValue, cwd: session.cwd)
        new.kind = .pty
        let made = try await computer.create(new)
        if !session.isOver { computer.end(sid) }
        model.path = Array(model.path.dropLast()) + [.terminal(host: computer.id, sid: made.id)]
      } catch { failure = Failure(text: Words.terminal(error)) }
    }
  }
}

/// The terminal view and its connection, kept while the page is shown.
@MainActor @Observable final class Pane: NSObject, TerminalViewDelegate {
  private(set) var status = TerminalStatus()
  var control = false
  var option = false
  /// 88 columns, in smaller letters when the screen is narrower than that.
  var wide = false
  /// The lines sent from the input row, the latest first; kept while the app runs.
  private(set) var history: [String] = []
  /// Says what could not be sent.
  @ObservationIgnored var problem: ((String) -> Void)?
  /// Typed once the terminal is open, and not run.
  @ObservationIgnored var pending: String?
  @ObservationIgnored private var sid = ""
  @ObservationIgnored private var asked = 0
  @ObservationIgnored private var waiting: [Int: (Bool) -> Void] = [:]
  private static var lines: [String: [String]] = [:]
  @ObservationIgnored private(set) var view: TerminalView?
  @ObservationIgnored private var source: RemoteTerminal?
  /// The other computer keeps its own size while someone there uses the terminal.
  @ObservationIgnored private var granted: TerminalSize?
  /// What fits the view, and whether that was asked of the computer.
  @ObservationIgnored private var natural: TerminalSize?
  @ObservationIgnored private var wanted: TerminalSize?
  @ObservationIgnored private var forcing = false
  @ObservationIgnored private var asks = 0
  /// Columns the computer keeps that do not fit at the chosen size.
  var columns: Int?

  func attach(_ view: TerminalView) { self.view = view; view.terminalDelegate = self }

  func open(_ computer: Computer, _ sid: String) {
    guard source == nil else { return }
    self.sid = sid
    history = Self.lines[sid] ?? []
    status = TerminalStatus()
    let handlers = TerminalStream.Handlers(
      feed: { [weak self] bytes in
        let copy = Array(bytes)
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.view?.feed(byteArray: copy[...]) } }
      },
      grid: { [weak self] size in DispatchQueue.main.async { MainActor.assumeIsolated { self?.fit(size) } } },
      status: { [weak self] status in DispatchQueue.main.async { MainActor.assumeIsolated { self?.took(status) } } })
    let terminal = computer.terminal(sid, handlers: handlers)
    source = terminal
    granted = nil; columns = nil
    if let natural { wanted = natural; terminal.resize(natural) }
    terminal.open()
  }
  func close() { source?.close {}; source = nil }

  private func took(_ next: TerminalStatus) {
    status = next
    if next.acceptsInput, let text = pending { pending = nil; type(text) }
  }

  /// The phone shows what fits its own screen and asks the computer for that. Only when the computer
  /// keeps a wider grid (someone uses the terminal there) do the letters shrink to show it whole.
  private func fit(_ size: TerminalSize) {
    granted = size
    guard let natural, size != natural else { return }
    // What arrives first is the grid from before this phone asked; ask again a few times before giving in.
    if !status.observing, wanted != natural || asks < 3 {
      asks = wanted == natural ? asks + 1 : 0
      wanted = natural
      source?.resize(natural)
      return
    }
    if size.cols > natural.cols { columns = Int(size.cols) }
    forcing = true
    view?.resize(cols: Int(size.cols), rows: Int(size.rows))
    forcing = false
  }

  func send(_ bytes: [UInt8]) { if status.acceptsInput { source?.input(Data(bytes)) } }
  func type(_ text: String) { send(Array(text.utf8)) }
  func paste() {
    guard let text = UIPasteboard.general.string, !text.isEmpty else { problem?("剪贴板是空的。"); return }
    Haptics.light()
    deliver(pasted(text))
  }
  /// Text as one piece, marked as pasted for a program that asks for the marks.
  private func pasted(_ text: String) -> [UInt8] {
    let bracketed = view?.getTerminal().bracketedPasteMode == true
    return (bracketed ? Array("\u{1b}[200~".utf8) : []) + Array(text.utf8) + (bracketed ? Array("\u{1b}[201~".utf8) : [])
  }
  /// Sends something that matters as a whole, and says so when it did not all go.
  func deliver(_ bytes: [UInt8], done: @escaping (Bool) -> Void = { _ in }) {
    guard !bytes.isEmpty else { return done(true) }
    guard status.acceptsInput, let source else { problem?("终端没有连接，内容没有发送。"); return done(false) }
    asked += 1
    let id = asked, count = bytes.count
    waiting[id] = done
    source.input(Data(bytes)) { [weak self] sent in
      DispatchQueue.main.async { MainActor.assumeIsolated {
        guard let self else { return }
        if sent == 0 { self.problem?("终端没有连接，内容没有发送。") }
        else if sent < count { self.problem?("发送过程中连接中断，部分内容可能已送达；请检查终端后再操作。") }
        self.waiting.removeValue(forKey: id)?(sent == count)
      } }
    }
  }
  /// A whole line from the input row. The return key follows a moment later,
  /// so that a program does not take it for part of what was pasted.
  func line(_ text: String, enter: Bool, done: @escaping (Bool) -> Void) {
    guard !text.isEmpty else { return deliver(enter ? [13] : [], done: done) }
    deliver(pasted(text)) { [weak self] went in
      guard went, let self else { return done(false) }
      let kept = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !kept.isEmpty {
        history = Array(([kept] + history.filter { $0 != kept }).prefix(30))
        Self.lines[sid] = history
      }
      guard enter else { return done(true) }
      Task { try? await Task.sleep(for: .milliseconds(50)); self.deliver([13], done: done) }
    }
  }
  func text() -> String { view.map { String(decoding: $0.getTerminal().getBufferAsData(), as: UTF8.self) } ?? "" }
  /// An arrow or the like, as the program on the other side expects it now.
  func key(_ normal: String, application: String? = nil) {
    type(view?.getTerminal().applicationCursor == true ? application ?? normal : normal)
  }

  // MARK: TerminalViewDelegate

  nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
    let bytes = Array(data)
    MainActor.assumeIsolated {
      var bytes = bytes
      // Ctrl and Opt from the key bar apply to the next key and then let go.
      if control, bytes.count == 1, let first = bytes.first, (0x40...0x7e).contains(first) { bytes = [first & 0x1f] }
      else if option, !bytes.isEmpty { bytes = [0x1b] + bytes }
      if control || option { control = false; option = false }
      send(bytes)
    }
  }
  nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
    MainActor.assumeIsolated {
      guard !forcing else { return }
      let size = TerminalSize(cols: UInt16(clamping: newCols), rows: UInt16(clamping: newRows))
      natural = size
      if size != granted { wanted = size; asks = 0; self.source?.resize(size) }
    }
  }
  nonisolated func clipboardCopy(source: TerminalView, content: Data) { MainActor.assumeIsolated { UIPasteboard.general.string = String(decoding: content, as: UTF8.self) } }
  nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
    MainActor.assumeIsolated { if let url = ChatLink.url(link) { UIApplication.shared.open(url) } }
  }
  nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
  nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
  nonisolated func scrolled(source: TerminalView, position: Double) {}
  nonisolated func bell(source: TerminalView) { MainActor.assumeIsolated { Haptics.light() } }
  nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
  nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

private struct TerminalHost: UIViewRepresentable {
  var pane: Pane
  var size: Double
  var dark: Bool
  var resized: (Double) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(resized: resized) }
  func makeUIView(context: Context) -> TerminalView {
    let view = TerminalView(frame: .zero)
    view.inputAccessoryView = nil
    view.addGestureRecognizer(UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinch)))
    context.coordinator.view = view
    pane.attach(view)
    apply(view)
    return view
  }
  func updateUIView(_ view: TerminalView, context: Context) { context.coordinator.resized = resized; context.coordinator.size = size; apply(view) }

  static func font(_ size: Double) -> UIFont {
    UIFont(name: "JetBrainsMonoNFM-Regular", size: size) ?? UIFont(name: "JetBrainsMono Nerd Font Mono", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
  }
  /// The largest size, no larger than the given one, at which so many columns fit.
  static func fitting(_ columns: Int, width: Double, upTo size: Double) -> Double {
    var size = size
    while size > 6, width > 0, Double(columns) * ("W" as NSString).size(withAttributes: [.font: font(size)]).width > width { size -= 0.5 }
    return size
  }

  private func apply(_ view: TerminalView) {
    let font = Self.font(size)
    if view.font.pointSize != font.pointSize || view.font.fontName != font.fontName { view.font = font }
    let back: UIColor = dark ? .black : .white, text: UIColor = dark ? UIColor(white: 0.92, alpha: 1) : UIColor(white: 0.1, alpha: 1)
    if view.nativeBackgroundColor != back { view.nativeBackgroundColor = back; view.nativeForegroundColor = text; view.backgroundColor = back }
  }

  @MainActor final class Coordinator: NSObject {
    var resized: (Double) -> Void
    var size = 13.0
    weak var view: TerminalView?
    private var start = 13.0
    init(resized: @escaping (Double) -> Void) { self.resized = resized }
    @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
      if gesture.state == .began { start = size }
      let next = min(20, max(8, (start * gesture.scale).rounded()))
      if next != size { size = next; Haptics.select(); resized(next) }
    }
  }
}

/// Keys a phone's keyboard does not have.
private struct KeyBar: View {
  var pane: Pane
  var newline: String?
  @State private var more = false
  @State private var typing = false
  @State private var text = ""
  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 6) {
      if typing { input }
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          sticky("Ctrl", on: pane.control) { pane.control.toggle() }
          key("Esc") { pane.type("\u{1b}") }
          key("Tab") { pane.type("\t") }
          key("↑", repeats: true) { pane.key("\u{1b}[A", application: "\u{1b}OA") }
          key("↓", repeats: true) { pane.key("\u{1b}[B", application: "\u{1b}OB") }
          key("←", repeats: true) { pane.key("\u{1b}[D", application: "\u{1b}OD") }
          key("→", repeats: true) { pane.key("\u{1b}[C", application: "\u{1b}OC") }
          key("⏎") { pane.type("\r") }
          key("粘贴") { pane.paste() }
          sticky("输入", on: typing) { typing.toggle(); if !typing { _ = pane.view?.becomeFirstResponder() } }
          sticky("更多", on: more) { more.toggle() }
        }.padding(.horizontal, 10)
      }
      if more {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            sticky("Opt", on: pane.option) { pane.option.toggle() }
            key("⇧Tab") { pane.type("\u{1b}[Z") }
            if let newline { key("换行") { pane.type(newline) } }
            key("⌫", repeats: true) { pane.type("\u{7f}") }
            key("Del", repeats: true) { pane.type("\u{1b}[3~") }
            key("Home") { pane.type("\u{1b}[H") }; key("End") { pane.type("\u{1b}[F") }
            key("PgUp", repeats: true) { pane.type("\u{1b}[5~") }; key("PgDn", repeats: true) { pane.type("\u{1b}[6~") }
            ForEach(["/", "-", "~", "|"], id: \.self) { sign in key(sign) { pane.type(sign) } }
            ForEach(["C", "D", "Z", "L", "R", "O", "A", "E", "K"], id: \.self) { letter in key("^" + letter) { pane.send([letter.utf8.first! & 0x1f]) } }
            key("收起键盘") { pane.view?.resignFirstResponder() }
          }.padding(.horizontal, 10)
        }
      }
    }
    .padding(.vertical, 6)
    .background(.bar)
  }

  /// A whole line typed with the phone's own keyboard, dictation included, and sent at once.
  private var input: some View {
    HStack(spacing: 6) {
      if !pane.history.isEmpty {
        Menu("发送过的", systemImage: "clock.arrow.circlepath") { ForEach(pane.history, id: \.self) { line in Button(line) { text = line; focused = true } } }.labelStyle(.iconOnly)
      }
      TextField("输入一行", text: $text).focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never)
        .font(.callout.monospaced()).submitLabel(.send).onSubmit { submit(enter: true) }
        .padding(.horizontal, 10).padding(.vertical, 7).background(.quaternary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      if !text.isEmpty { Button("填入") { submit(enter: false) }.accessibilityHint("只填进终端，不按回车") }
      Button(text.isEmpty ? "回车" : "发送", systemImage: "return") { submit(enter: true) }.labelStyle(.titleAndIcon)
    }
    .font(.subheadline.weight(.medium)).padding(.horizontal, 10)
    .onAppear { focused = true }
  }
  private func submit(enter: Bool) {
    focused = true
    let sent = text
    pane.line(sent, enter: enter) { went in if went, text == sent { text = "" } }
  }

  private func key(_ label: String, repeats: Bool = false, _ action: @escaping @MainActor () -> Void) -> some View {
    Key(label: label, on: false, repeats: repeats, action: action)
  }
  private func sticky(_ label: String, on: Bool, _ action: @escaping @MainActor () -> Void) -> some View { Key(label: label, on: on, repeats: false, action: action) }

  /// A held key repeats after 260 ms, every 68 ms.
  private struct Key: View {
    var label: String
    var on: Bool
    var repeats: Bool
    var action: @MainActor () -> Void
    @State private var holding: Task<Void, Never>?
    var body: some View {
      Text(label).font(.system(size: 14, weight: .medium, design: label.count <= 2 ? .monospaced : .default))
        .frame(minWidth: 34).padding(.horizontal, 9).padding(.vertical, 8)
        .background(on ? AnyShapeStyle(Color.accent) : AnyShapeStyle(.quaternary), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .foregroundStyle(on ? .white : .primary)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0, maximumDistance: 30) {} onPressingChanged: { down in
          holding?.cancel(); holding = nil
          guard down else { return }
          Haptics.select(); action()
          guard repeats else { return }
          holding = Task { try? await Task.sleep(for: .milliseconds(260)); while !Task.isCancelled { action(); try? await Task.sleep(for: .milliseconds(68)) } }
        }
        .accessibilityLabel(label).accessibilityAddTraits(.isButton)
    }
  }
}

/// The terminals that run on the computer.
struct TerminalsHome: View {
  @Environment(AppModel.self) private var model
  @State private var picking = false
  @State private var failure: Failure?
  @State private var starting = false
  @State private var prompt: Prompt?
  @State private var asking: RunAsk?

  var body: some View {
    Group {
      if let computer = model.computer {
        LinkGate(computer: computer) {
          if serves(computer) { list(computer) } else { Empty(title: "这台电脑没有终端服务", symbol: "terminal", text: "电脑上的 Prospero 不支持远程终端。升级电脑端后再试，配对会保留。") }
        }
      } else { Empty(title: "没有电脑", symbol: "desktopcomputer") }
    }
    .navigationTitle("终端")
    .toolbar {
      ToolbarItem(placement: .topBarLeading) { HostButton() }
      ToolbarItem(placement: .topBarTrailing) {
        if let computer = model.computer {
          Menu("新建终端", systemImage: "plus") {
            Button("主目录", systemImage: "house") { Task { if let home = try? await computer.folder(RemotePlace()).cwd { start(home, computer) } else { failure = Failure(text: "读不到主目录。") } } }
            ForEach(folders(computer), id: \.self) { cwd in Button(Words.short(cwd)) { start(cwd, computer) } }
            Divider()
            Button("浏览…", systemImage: "folder") { picking = true }
            Button("输入路径…", systemImage: "character.cursor.ibeam") {
              prompt = Prompt(title: "新建终端", message: "电脑上一个文件夹的完整路径。", placeholder: "/Users/me/project", action: "打开") { path in
                guard !path.isEmpty else { return "请输入路径。" }
                do { try await make(path, computer); return nil } catch { return Words.terminal(error) }
              }
            }
          }.disabled(starting || !computer.isOnline || !serves(computer))
        }
      }
    }
    .sheet(isPresented: $picking) { if let computer = model.computer { FolderPicker(computer: computer, action: "在这里打开终端") { start($0, computer) } } }
    .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    .failure($failure)
    .asking($asking)
  }

  /// Computers from before the capability had a name serve terminals too.
  private func serves(_ computer: Computer) -> Bool {
    guard let info = computer.info else { return true }
    return computer.has("terminal.remote.v1") || ["macos", "darwin", "windows", "win32", "linux"].contains(info.platform?.lowercased() ?? "")
  }

  private func folders(_ computer: Computer) -> [String] {
    var seen = Set<String>()
    return computer.sessions.values.sorted { $0.createdAt > $1.createdAt }.map(\.cwd).filter { seen.insert($0).inserted }.prefix(10).map { $0 }
  }

  private func list(_ computer: Computer) -> some View {
    let all = computer.sessions.values.filter { $0.agent == .shell && $0.kind == .pty && !$0.isArchived }.sorted { $0.createdAt > $1.createdAt }
    let running = all.filter { !$0.isOver }, ended = all.filter(\.isOver)
    return List {
      if !running.isEmpty { Section("运行中") { ForEach(running) { row($0, computer) } } }
      if !ended.isEmpty { Section("已结束") { ForEach(ended) { row($0, computer) } } }
      if all.isEmpty {
        ContentUnavailableView { Label("没有终端", systemImage: "terminal") } description: { Text("在电脑的任意文件夹里打开一个 shell。") }.listRowBackground(Color.clear)
      }
    }
    .column(860)
    .refreshable { computer.wake(); try? await Task.sleep(for: .milliseconds(600)) }
  }

  private func row(_ session: WireSession, _ computer: Computer) -> some View {
    Button { model.open(.terminal(host: computer.id, sid: session.id)) } label: {
      HStack(spacing: 12) {
        AgentMark(agent: "shell")
        VStack(alignment: .leading, spacing: 3) {
          Text(session.title.isEmpty ? Words.name(session.cwd) : session.title).lineLimit(1)
          Text("\(Words.short(session.cwd)) · \(Words.ago(session.createdAt))").font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
        }
        Spacer()
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .swipeActions(edge: .trailing) {
      Button(session.isOver ? "删除" : "关闭", systemImage: session.isOver ? "trash" : "xmark.circle") {
        let over = session.isOver, name = String((session.title.isEmpty ? Words.name(session.cwd) : session.title).prefix(40))
        asking = RunAsk(title: over ? "删除“\(name)”？" : "关闭“\(name)”？", message: over ? "它的记录会从列表里移除。" : "正在里面运行的程序会被终止。", action: over ? "删除" : "关闭终端") {
          Haptics.warning(); computer.end(session.id); if over { computer.forget(session.id) }
        }
      }.tint(.red)
      Button("重启", systemImage: "arrow.clockwise") { if !session.isOver { computer.end(session.id) }; start(session.cwd, computer) }.tint(.blue)
    }
  }

  private func start(_ cwd: String, _ computer: Computer) {
    Task { do { try await make(cwd, computer) } catch { failure = Failure(text: Words.terminal(error)) } }
  }
  private func make(_ cwd: String, _ computer: Computer) async throws {
    starting = true
    defer { starting = false }
    var new = Computer.NewSession(agent: "shell", cwd: cwd)
    new.kind = .pty
    let made = try await computer.create(new)
    Haptics.success()
    model.open(.terminal(host: computer.id, sid: made.id))
  }
}

/// An agent's terminal that was archived without its conversation being known
/// goes on only once the conversation is named: the computer finds those that fit.
struct NativePicker: View {
  var computer: Computer
  var sid: String
  var done: (WireSession?) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var found: [ResumableConversation]?
  @State private var problem: String?
  @State private var busy = false

  static func needed(_ session: WireSession, _ computer: Computer) -> Bool {
    session.isArchived && session.kind == .pty && ["claude", "codex", "pi", "agy"].contains(session.agent.rawValue)
      && session.nativeSession?.managed != true && session.nativeSession?.nativeId == nil && computer.has("session.lifecycle.v1")
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          if let found {
            if found.isEmpty { Text("没有匹配的对话，可以粘贴原生对话 ID 查询。").foregroundStyle(.secondary) }
            ForEach(found) { item in
              Button { resume(item.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                  Text(item.title).foregroundStyle(.primary).lineLimit(2)
                  Text("\(item.id) · \(Words.ago(item.updatedAt))").font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
              }.disabled(busy)
            }
          } else if problem == nil { HStack { Spacer(); ProgressView(); Spacer() } }
        } footer: {
          if let problem { Text(problem).foregroundStyle(.red) } else { Text("选这个终端用过的那段对话，会从它接着做；不会重发上次中断的指令。") }
        }
      }
      .navigationTitle("接回原生对话").navigationBarTitleDisplayMode(.inline)
      .searchable(text: $query, prompt: "搜索标题或粘贴原生对话 ID")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
    }
    .interactiveDismissDisabled(busy)
    .task(id: query) {
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { return }
      do { found = try await computer.nativeCandidates(sid, query: query); problem = nil } catch { if !Task.isCancelled { found = nil; problem = Words.error(error) } }
    }
  }

  private func resume(_ native: String) {
    busy = true
    Task {
      defer { busy = false }
      do { let session = try await computer.resume(sid, native: native); Haptics.success(); dismiss(); done(session) } catch { problem = Words.error(error) }
    }
  }
}

/// What the terminal holds, to look through: the lines with a word, and the links.
struct Found: Identifiable { var id = UUID(); var text: String }

private struct FindSheet: View {
  var found: Found
  @Environment(\.dismiss) private var dismiss
  @Environment(AppModel.self) private var model
  @State private var query = ""

  private var lines: [(id: Int, text: String)] {
    let word = query.trimmingCharacters(in: .whitespaces)
    guard !word.isEmpty else { return [] }
    return found.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().filter { $0.element.localizedCaseInsensitiveContains(word) }.suffix(200).map { ($0.offset, String($0.element)) }
  }
  private var links: [String] {
    var seen = Set<String>()
    return found.text.matches(of: /https?:\/\/[^\s"'<>)\]]+/).map { String($0.0) }.reversed().filter { seen.insert($0).inserted }.prefix(6).map { $0 }
  }

  var body: some View {
    NavigationStack {
      List {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
          if links.isEmpty { ContentUnavailableView("输入要找的文字", systemImage: "magnifyingglass").listRowBackground(Color.clear) }
          else { Section("链接") { ForEach(links, id: \.self) { link in Button(link) { if let url = URL(string: link) { UIApplication.shared.open(url) } }.lineLimit(2).font(.callout.monospaced()) } } }
        } else if lines.isEmpty { ContentUnavailableView.search(text: query).listRowBackground(Color.clear) }
        else {
          Section("\(lines.count) 行") {
            ForEach(lines, id: \.id) { line in
              Button { UIPasteboard.general.string = line.text; Haptics.success(); model.say("已复制这一行") } label: { Text(line.text.trimmingCharacters(in: .whitespaces)).font(.caption.monospaced()).foregroundStyle(.primary).lineLimit(3) }
            }
          }
        }
      }
      .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "在终端内容里查找")
      .navigationTitle("查找").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
    .presentationDetents([.medium, .large])
  }
}
