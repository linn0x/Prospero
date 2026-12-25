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
  @State private var pane = Pane()
  @State private var failure: Failure?
  @State private var finding: Found?

  private var session: WireSession? { computer.sessions[sid] }

  var body: some View {
    let size = model.settings.terminalSize ?? 13
    VStack(spacing: 0) {
      TerminalHost(pane: pane, size: size, dark: scheme == .dark) { model.settings.terminalSize = $0 }
        .padding(.horizontal, 6)
        .overlay { cover }
      if pane.status.phase == .live || pane.status.phase == .connecting { KeyBar(pane: pane) }
    }
    .background(scheme == .dark ? Color.black : Color.white)
    .navigationTitle(session?.title.isEmpty == false ? session!.title : "终端").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu("更多", systemImage: "ellipsis") {
          Button("粘贴", systemImage: "doc.on.clipboard") { pane.paste() }
          Button("查找与链接", systemImage: "magnifyingglass") { finding = Found(text: pane.text()) }
          Button("复制全部", systemImage: "doc.on.doc") { UIPasteboard.general.string = pane.text(); Haptics.success(); model.say("已复制") }
          ControlGroup {
            Button("缩小", systemImage: "textformat.size.smaller") { model.settings.terminalSize = max(8, size - 1) }
            Button("放大", systemImage: "textformat.size.larger") { model.settings.terminalSize = min(20, size + 1) }
          }
          Button("跟随系统字号", systemImage: "arrow.counterclockwise") { model.settings.terminalSize = nil }
          Divider()
          Button("重新启动", systemImage: "arrow.clockwise") { restart() }
          Button("关闭终端", systemImage: "xmark.circle", role: .destructive) { computer.end(sid); dismiss() }
        }
      }
    }
    .failure($failure)
    .sheet(item: $finding) { FindSheet(found: $0) }
    .onAppear { pane.open(computer, sid) }
    .onDisappear { pane.close() }
  }

  @ViewBuilder private var cover: some View {
    switch pane.status.phase {
    case .reconnecting:
      VStack(spacing: 10) { ProgressView(); Text("连接中断，输入已暂停").font(.footnote); Button("重试连接") { computer.wake() }.buttonStyle(.glass) }.padding(20).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
    case .failed(let reason):
      VStack(spacing: 10) {
        Label(reason == RemoteTerminal.silent ? "电脑没有回应" : reason.isEmpty ? "无法打开这个终端" : reason, systemImage: "exclamationmark.triangle").font(.footnote)
        Button("重试") { pane.close(); pane.open(computer, sid) }.buttonStyle(.glass)
      }.padding(20).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
    case .exited:
      VStack { Spacer(); HStack { Text("终端已结束").font(.footnote.weight(.medium)); Button("重新启动") { restart() }.font(.footnote.weight(.medium)) }.padding(.horizontal, 14).padding(.vertical, 9).glassEffect(.regular, in: .capsule).padding(.bottom, 12) }
    default: EmptyView()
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
      } catch { failure = Failure(text: Words.error(error)) }
    }
  }
}

/// The terminal view and its connection, kept while the page is shown.
@MainActor @Observable final class Pane: NSObject, TerminalViewDelegate {
  private(set) var status = TerminalStatus()
  var control = false
  var option = false
  @ObservationIgnored private(set) var view: TerminalView?
  @ObservationIgnored private var source: RemoteTerminal?
  /// The other computer keeps its own size while someone there uses the terminal.
  @ObservationIgnored private var granted: TerminalSize?

  func attach(_ view: TerminalView) { self.view = view; view.terminalDelegate = self }

  func open(_ computer: Computer, _ sid: String) {
    guard source == nil else { return }
    status = TerminalStatus()
    let handlers = TerminalStream.Handlers(
      feed: { [weak self] bytes in
        let copy = Array(bytes)
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.view?.feed(byteArray: copy[...]) } }
      },
      grid: { [weak self] size in DispatchQueue.main.async { MainActor.assumeIsolated { self?.fit(size) } } },
      status: { [weak self] status in DispatchQueue.main.async { MainActor.assumeIsolated { self?.status = status } } })
    let terminal = computer.terminal(sid, handlers: handlers)
    source = terminal
    if let view { let grid = view.getTerminal(); terminal.resize(TerminalSize(cols: UInt16(clamping: grid.cols), rows: UInt16(clamping: grid.rows))) }
    terminal.open()
  }
  func close() { source?.close {}; source = nil }

  private func fit(_ size: TerminalSize) {
    granted = size
    guard let terminal = view?.getTerminal(), terminal.cols != Int(size.cols) || terminal.rows != Int(size.rows) else { return }
    view?.resize(cols: Int(size.cols), rows: Int(size.rows))
  }

  func send(_ bytes: [UInt8]) { if status.acceptsInput { source?.input(Data(bytes)) } }
  func type(_ text: String) { send(Array(text.utf8)) }
  func paste() {
    guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
    Haptics.light()
    let bracketed = view?.getTerminal().bracketedPasteMode == true
    send((bracketed ? Array("\u{1b}[200~".utf8) : []) + Array(text.utf8) + (bracketed ? Array("\u{1b}[201~".utf8) : []))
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
      let size = TerminalSize(cols: UInt16(clamping: newCols), rows: UInt16(clamping: newRows))
      if size != granted { self.source?.resize(size) }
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

  private func apply(_ view: TerminalView) {
    let font = UIFont(name: "JetBrainsMonoNFM-Regular", size: size) ?? UIFont(name: "JetBrainsMono Nerd Font Mono", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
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
  @State private var more = false

  var body: some View {
    VStack(spacing: 6) {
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
          sticky("更多", on: more) { more.toggle() }
        }.padding(.horizontal, 10)
      }
      if more {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            sticky("Opt", on: pane.option) { pane.option.toggle() }
            key("⇧Tab") { pane.type("\u{1b}[Z") }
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

  var body: some View {
    Group {
      if let computer = model.computer { LinkGate(computer: computer) { list(computer) } } else { Empty(title: "没有电脑", symbol: "desktopcomputer") }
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
          }.disabled(starting || !computer.isOnline)
        }
      }
    }
    .sheet(isPresented: $picking) { if let computer = model.computer { FolderPicker(computer: computer, action: "在这里打开终端") { start($0, computer) } } }
    .failure($failure)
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
      Button(session.isOver ? "删除" : "关闭", systemImage: session.isOver ? "trash" : "xmark.circle", role: .destructive) { Haptics.warning(); computer.end(session.id); if session.isOver { computer.forget(session.id) } }
      Button("重启", systemImage: "arrow.clockwise") { if !session.isOver { computer.end(session.id) }; start(session.cwd, computer) }.tint(.blue)
    }
  }

  private func start(_ cwd: String, _ computer: Computer) {
    starting = true
    Task {
      defer { starting = false }
      do {
        var new = Computer.NewSession(agent: "shell", cwd: cwd)
        new.kind = .pty
        let made = try await computer.create(new)
        Haptics.success()
        model.open(.terminal(host: computer.id, sid: made.id))
      } catch { failure = Failure(text: (error as? WireFailure)?.code == "shell_not_allowed" ? "这台手机的配对没有终端权限。请在电脑上重新配对并允许终端。" : Words.error(error)) }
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
