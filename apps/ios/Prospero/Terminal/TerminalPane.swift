import ProsperoKit
import SwiftTerm
import SwiftUI

/// The terminal view. While the input row is where typing goes, a tap on the screen must not bring
/// up a second keyboard target, so the view can be told not to take the keyboard.
final class TermView: TerminalView {
  var takesKeyboard = true
  weak var pane: Pane?
  // A system paste (including Cmd-V) must use the same framing and error handling as the bar.
  override func paste(_ sender: Any?) { pane?.paste() }
  override var canBecomeFirstResponder: Bool { takesKeyboard && super.canBecomeFirstResponder }
}

/// What the computer sent and the page has not drawn yet, in the order it came.
final class Inbox: @unchecked Sendable {
  enum Item: Sendable {
    case bytes([UInt8]), replay([UInt8]), grid(TerminalSize)
    case replace, applied(@Sendable () -> Void)
  }
  private let lock = NSLock()
  private var items: [Item?] = []
  private var next = 0
  private var idle = true
  /// True when nobody is drawing, so the caller has to start it.
  func put(_ item: Item) -> Bool {
    lock.lock(); defer { lock.unlock() }
    if case .replace = item { items.removeAll(keepingCapacity: true); next = 0 }
    items.append(item)
    defer { idle = false }
    return idle
  }
  func take() -> Item? {
    lock.lock(); defer { lock.unlock() }
    guard next < items.count else { return nil }
    // Release each buffer even if output never stops long enough to empty the queue.
    defer {
      items[next] = nil; next += 1
      if next == items.count { items.removeAll(keepingCapacity: true); next = 0 }
      else if next >= 256, next >= items.count / 2 { items.removeFirst(next); next = 0 }
    }
    return items[next]
  }
  /// True when nothing is left, and then the next arrival has to start the drawing again.
  func rest() -> Bool {
    lock.lock(); defer { lock.unlock() }
    idle = next >= items.count
    return idle
  }
}

/// What the terminal holds as text: the last screens, all of it, and the links in it.
struct TerminalText: Identifiable {
  var id = UUID()
  var recent, full: String
  var links: [String]
}

/// The terminal view and its connection, kept while the page is shown.
@MainActor @Observable final class Pane: NSObject, TerminalViewDelegate {
  private(set) var status = TerminalStatus()
  /// Ctrl and Opt from the key bar apply to the next key and then let go.
  var control = false
  var option = false
  /// 88 columns, in smaller letters when the screen is narrower than that.
  var wide = false
  /// The lines sent from the input row, the latest first; kept while the app runs.
  private(set) var history: [String] = []
  /// Which of the lines that hold the searched word is shown, and how many there are.
  private(set) var found: (at: Int, of: Int)?
  /// Says what could not be done, or what was.
  @ObservationIgnored var say: ((String) -> Void)?
  /// A tap on the screen that no program in it wants: whether the program takes the mouse, and how far down it was.
  @ObservationIgnored var tapped: ((_ mouse: Bool, _ height: Double) -> Void)?
  /// Typed once the terminal is open, and not run.
  @ObservationIgnored var pending: String?
  @ObservationIgnored private var sid = ""
  @ObservationIgnored private var asked = 0
  @ObservationIgnored private var waiting: [Int: (Bool) -> Void] = [:]
  private static var lines: [String: [String]] = [:]
  @ObservationIgnored private(set) weak var view: TermView?
  @ObservationIgnored private var source: RemoteTerminal?
  /// The other computer keeps its own size while someone there uses the terminal.
  @ObservationIgnored private var granted: TerminalSize?
  /// What fits the view, and whether that was asked of the computer.
  @ObservationIgnored private var natural: TerminalSize?
  @ObservationIgnored private var matches: [Int] = []
  @ObservationIgnored private var mark: UIView?
  /// Keeps letters readable on the page's background, as the old terminal did.
  @ObservationIgnored var legible = Legible()
  /// Frames drawn and kilobytes received in the last second that had output, while the reading is shown.
  private(set) var perf: (fps: Int, kb: Int)?
  var metered = false { didSet { if metered != oldValue { meter() } } }
  @ObservationIgnored private var ticker: CADisplayLink?
  @ObservationIgnored private var inbox = Inbox()
  @ObservationIgnored private var replaying = false
  private(set) var title = ""
  @ObservationIgnored private var pump: CADisplayLink?
  @ObservationIgnored private var frames = 0
  @ObservationIgnored private var received = 0
  @ObservationIgnored private var since = 0.0
  var renderer: String { view?.isUsingMetalRenderer == true ? "metal" : "coregraphics" }
  private func meter() {
    ticker?.invalidate(); ticker = nil
    frames = 0; received = 0; since = 0
    guard metered else { perf = nil; return }
    let link = CADisplayLink(target: self, selector: #selector(tick))
    link.add(to: .main, forMode: .common)
    ticker = link
  }
  @objc private func tick(_ link: CADisplayLink) {
    frames += 1
    if since == 0 { since = link.timestamp; return }
    let span = link.timestamp - since
    guard span >= 1 else { return }
    if received > 0 { perf = (Int((Double(frames) / span).rounded()), Int((Double(received) / 1024).rounded())) }
    frames = 0; received = 0; since = link.timestamp
  }
  /// A Mac controller can keep its own grid. Drawing it never changes what the phone asks for.
  private(set) var desktop: TerminalSize?
  @ObservationIgnored private var feeding = false
  /// Rows at the foot of the screen with nothing in them and no cursor: the page moves the picture up
  /// by less when the keyboard covers only these.
  private(set) var empty = 0
  /// A program that draws the whole screen itself is given a smaller screen under the keyboard; anything else keeps its grid.
  private(set) var whole = false
  @ObservationIgnored private var settling: Task<Void, Never>?
  @ObservationIgnored private var asking: Task<Void, Never>?
  /// More rows in use count at once; fewer only once they have stayed so, since a program that redraws
  /// its frame clears rows for a moment.
  private func measure(settled: Bool = false) {
    guard let terminal = view?.getTerminal() else { return }
    let alternate = terminal.isCurrentBufferAlternate
    if alternate != whole { whole = alternate }
    var last = min(terminal.rows - 1, max(0, terminal.getCursorLocation().y)), row = terminal.rows - 1
    while row > last {
      if let line = terminal.getLine(row: row), !line.translateToString(trimRight: true).allSatisfy({ $0 == " " || $0 == "\0" }) { last = row; break }
      row -= 1
    }
    let next = terminal.rows - 1 - last
    if next <= empty || settled {
      settling?.cancel(); settling = nil
      if next != empty { empty = next }
    } else if settling == nil {
      settling = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled, let self else { return }
        self.settling = nil; self.measure(settled: true)
      }
    }
  }

  func attach(_ view: TermView) {
    self.view = view
    view.terminalDelegate = self
    view.pane = self
    // SwiftTerm's long press provides selection, copy and the system paste menu.
    drain()
  }

  func open(_ computer: Computer, _ sid: String) {
    guard source == nil else { return }
    self.sid = sid
    title = ""
    history = Self.lines[sid] ?? []
    status = TerminalStatus()
    legible.reset()
    meter()
    let enqueue: @Sendable (Inbox.Item) -> Void = { [weak self, inbox] item in
      if inbox.put(item) { DispatchQueue.main.async { MainActor.assumeIsolated { if self?.inbox === inbox { self?.drain() } } } }
    }
    var handlers = TerminalStream.Handlers(
      feed: { enqueue(.bytes(Array($0))) },
      grid: { enqueue(.grid($0)) },
      status: { [weak self, inbox] status in DispatchQueue.main.async { MainActor.assumeIsolated { if self?.inbox === inbox { self?.took(status) } } } })
    handlers.replay = { enqueue(.replay(Array($0))) }
    handlers.replace = { enqueue(.replace) }
    handlers.afterDraw = { enqueue(.applied($0)) }
    let terminal = computer.terminal(sid, handlers: handlers)
    source = terminal
    granted = nil; desktop = nil
    if let natural { terminal.resize(natural) }
    terminal.open()
  }
  /// Draws what has arrived, for a few milliseconds at a time: a program that floods the terminal
  /// would otherwise keep the main thread busy and the page would stop answering touches.
  private func drain() {
    guard let view else { pump?.invalidate(); pump = nil; return }
    let until = CACurrentMediaTime() + 0.008
    while let item = inbox.take() {
      switch item {
      case .grid(let size): fit(size)
      case .replace: legible.reset(); title = ""
      case .applied(let done): done()
      case .bytes(let bytes), .replay(let bytes):
        if case .replay = item { replaying = true }
        if metered { received += bytes.count }
        feeding = true
        view.feed(byteArray: legible.pass(bytes)[...])
        feeding = false
        replaying = false
      }
      if CACurrentMediaTime() > until { break }
    }
    measure()
    if inbox.rest() { pump?.invalidate(); pump = nil }
    else if pump == nil {
      let link = CADisplayLink(target: self, selector: #selector(turn))
      link.add(to: .main, forMode: .common)
      pump = link
    }
  }
  @objc private func turn() { drain() }

  func close() {
    source?.close {}; source = nil; control = false; option = false
    ticker?.invalidate(); ticker = nil; pump?.invalidate(); pump = nil
    // A detach is asynchronous. Late frames and the last status belong to the old pane.
    inbox = Inbox()
    settling?.cancel(); settling = nil; asking?.cancel(); asking = nil
    let callbacks = waiting.values
    waiting.removeAll()
    callbacks.forEach { $0(false) }
  }

  private func took(_ next: TerminalStatus) {
    status = next
    if !next.acceptsInput { control = false; option = false }
    if next.acceptsInput, let text = pending { pending = nil; send(Array(text.utf8)) }
  }

  /// Measure the available space independently of the emulator. SwiftTerm also
  /// reports programmatic resizes on the next run loop, after a synchronous guard is gone.
  func layout(_ size: TerminalSize) {
    guard size.isAcceptable, natural != size else { return }
    natural = size
    asking?.cancel()
    if granted == nil { source?.resize(size); return }
    asking = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(160))
      guard !Task.isCancelled, let self else { return }
      self.source?.resize(size)
      self.followDesktop()
    }
  }

  private func fit(_ size: TerminalSize) {
    granted = size
    // TerminalView.resize also sends a soft reset, losing application cursor mode.
    // Resize the buffers and notify the view exactly as a normal layout pass does.
    if let view {
      let terminal = view.getTerminal()
      if terminal.cols != Int(size.cols) || terminal.rows != Int(size.rows) {
        terminal.resize(cols: Int(size.cols), rows: Int(size.rows))
        view.sizeChanged(source: terminal)
        view.setNeedsDisplay()
      }
    }
    followDesktop()
  }

  private func followDesktop() {
    guard let granted, let natural, granted != natural else { desktop = nil; return }
    desktop = granted
  }

  func fitPhone() {
    guard status.canSizePhone, status.acceptsInput, let natural else { return }
    source?.resize(natural)
    source?.takeControl()
  }

  func returnSize() { source?.release() }

  // MARK: Sending

  private func send(_ bytes: [UInt8]) { if status.acceptsInput, !bytes.isEmpty { source?.input(Data(bytes)) } }

  /// A key of the bar or of the keyboard, with Ctrl and Opt applied when they are held; they let go after it.
  @discardableResult func key(_ sequence: String) -> Bool {
    guard status.acceptsInput else { say?(Self.offline); return false }
    let terminal = view?.getTerminal()
    let encoded = TerminalKey.bound(sequence, control: control, option: option,
      application: terminal?.applicationCursor == true, kitty: terminal?.keyboardEnhancementFlags.rawValue ?? 0)
    send(Array(encoded.utf8))
    control = false; option = false
    return true
  }
  /// A sequence that is already whole, such as Ctrl-C from its own key: sent as it is.
  @discardableResult func raw(_ sequence: String) -> Bool {
    guard status.acceptsInput else { say?(Self.offline); return false }
    send(Array(sequence.utf8))
    control = false; option = false
    return true
  }
  static let offline = "终端未连接，内容没有发送。"

  func paste() {
    guard let text = UIPasteboard.general.string, !text.isEmpty else { say?("剪贴板是空的"); return }
    deliver(pasted(text)) { [weak self] went in
      guard went else { return }
      Haptics.light()
      self?.say?("已提交 \(text.count) 字到终端")
    }
  }
  /// Text as one piece, marked as pasted for a program that asks for the marks.
  private func pasted(_ text: String) -> [UInt8] {
    let bracketed = view?.getTerminal().bracketedPasteMode == true
    return (bracketed ? Array("\u{1b}[200~".utf8) : []) + Array(text.utf8) + (bracketed ? Array("\u{1b}[201~".utf8) : [])
  }
  /// Sends something that matters as a whole, and says so when it did not all go.
  private func deliver(_ bytes: [UInt8], done: @escaping (Bool) -> Void = { _ in }) {
    guard !bytes.isEmpty else { return done(true) }
    guard status.acceptsInput, let source else { say?(Self.offline); return done(false) }
    control = false; option = false
    asked += 1
    let id = asked, count = bytes.count
    waiting[id] = done
    source.input(Data(bytes)) { [weak self] sent in
      DispatchQueue.main.async { MainActor.assumeIsolated {
        guard let self, let callback = self.waiting.removeValue(forKey: id) else { return }
        if sent == 0 { self.say?(Self.offline) }
        else if sent < count { self.say?("发送过程中连接中断，部分内容可能已送达；请检查终端后再操作。") }
        callback(sent == count)
      } }
    }
  }
  /// A whole line from the input row. The return key follows a moment later,
  /// so that a program does not take it for part of what was pasted.
  func line(_ text: String, enter: Bool, done: @escaping (Bool) -> Void) {
    guard !text.isEmpty else { return done(enter ? raw("\r") : true) }
    deliver(pasted(text)) { [weak self] went in
      guard went, let self else { return done(false) }
      let kept = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !kept.isEmpty {
        history = Array(([kept] + history.filter { $0 != kept }).prefix(30))
        Self.lines[sid] = history
      }
      guard enter else { return done(true) }
      let original = source
      Task {
        try? await Task.sleep(for: .milliseconds(50))
        done(original === self.source && self.raw("\r"))
      }
    }
  }

  // MARK: What is on it

  private func rows() -> [String] {
    guard let view else { return [] }
    var rows = String(decoding: view.getTerminal().getBufferAsData(), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    while rows.last?.isEmpty == true { rows.removeLast() }
    return rows
  }
  func text() -> TerminalText {
    let rows = rows(), full = rows.joined(separator: "\n")
    let screen = view?.getTerminal().rows ?? 24
    var seen = Set<String>()
    let links = full.matches(of: /https?:\/\/[^\s"'<>`\])]+/).map { String($0.0).replacing(/[.,;:!?)]+$/, with: "") }.filter { seen.insert($0).inserted }.suffix(20).reversed()
    return TerminalText(recent: rows.suffix(max(screen + 40, 80)).joined(separator: "\n"), full: full, links: Array(links))
  }
  func copyAll() {
    let full = rows().joined(separator: "\n")
    guard !full.isEmpty else { return }
    UIPasteboard.general.string = full
    say?("已复制终端内容")
  }
  func scrollToBottom() {
    guard let view else { return }
    view.setContentOffset(CGPoint(x: 0, y: max(0, view.contentSize.height - view.bounds.height)), animated: false)
  }

  /// Finds the lines that hold the text. `step` moves to the next (1) or the one before (-1); 0 starts from the newest.
  func search(_ text: String, step: Int = 0) {
    let word = text.trimmingCharacters(in: .whitespaces)
    guard !word.isEmpty, let view else { matches = []; found = nil; mark?.removeFromSuperview(); mark = nil; return }
    matches = rows().enumerated().filter { $0.element.localizedCaseInsensitiveContains(word) }.map(\.offset)
    guard !matches.isEmpty else { found = (0, 0); mark?.removeFromSuperview(); mark = nil; return }
    var at = (found?.at ?? 0) - 1
    // Like the terminal of the old app, the search runs from the latest line upward.
    at = step == 0 ? matches.count - 1 : (at - step + matches.count) % matches.count
    found = (at + 1, matches.count)
    let height = cellHeight
    let y = CGFloat(matches[at]) * height
    let strip = mark ?? UIView()
    strip.isUserInteractionEnabled = false
    strip.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.32)
    strip.frame = CGRect(x: 0, y: y, width: max(view.contentSize.width, view.bounds.width), height: height)
    if strip.superview == nil { view.addSubview(strip) }
    mark = strip
    let top = min(max(0, y - view.bounds.height / 2), max(0, view.contentSize.height - view.bounds.height))
    view.setContentOffset(CGPoint(x: 0, y: top), animated: false)
  }
  private var cellHeight: CGFloat {
    guard let view else { return 1 }
    return TerminalLook.cell(size: view.font.pointSize).height
  }

  // MARK: TerminalViewDelegate

  nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
    let bytes = Array(data)
    MainActor.assumeIsolated {
      guard !replaying, source === view else { return }
      // What the keyboard types takes Ctrl and Opt from the key bar; anything longer is pasted and goes as it is.
      // A live device report or focus change is not a keystroke.
      if feeding || bytes == [27, 91, 73] || bytes == [27, 91, 79] {
        self.source?.reply(Data(bytes)); return
      }
      if control || option, bytes.count <= 4, let text = String(bytes: bytes, encoding: .utf8) { key(text) } else { send(bytes) }
    }
  }
  // GeometryReader owns the requested grid. This callback also runs for remote resizes.
  nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
  nonisolated func clipboardCopy(source: TerminalView, content: Data) {
    MainActor.assumeIsolated {
      guard !replaying, source === view else { return }
      let text = String(decoding: content, as: UTF8.self)
      guard !text.isEmpty else { return }
      UIPasteboard.general.string = text
      say?("已复制终端内容")
    }
  }
  nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
    MainActor.assumeIsolated { if let url = ChatLink.url(link) { UIApplication.shared.open(url) } }
  }
  nonisolated func setTerminalTitle(source: TerminalView, title: String) {
    MainActor.assumeIsolated {
      guard source === view else { return }
      let text = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256))
      if self.title != text { self.title = text }
    }
  }
  nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
  nonisolated func scrolled(source: TerminalView, position: Double) {}
  nonisolated func bell(source: TerminalView) { MainActor.assumeIsolated { Haptics.light() } }
  nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
  nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// The terminal view in the page: the old terminal's colors, font, line height and cursor.
struct TerminalHost: UIViewRepresentable {
  var pane: Pane
  var size: Double
  var dark: Bool
  /// Whether a tap brings the keyboard to the terminal itself.
  var direct: Bool
  var resized: (Double) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(pane: pane, resized: resized) }
  func makeUIView(context: Context) -> TermView {
    let view = TermView(frame: .zero)
    view.inputAccessoryView = nil
    view.changeScrollback(3000)
    view.showsHorizontalScrollIndicator = false
    view.lineSpacing = TerminalLook.lineSpacing
    // Colors 16 to 255 stay the ones every terminal has, not ones derived from the theme.
    view.getTerminal().ansi256PaletteStrategy = .xterm
    let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinch))
    view.addGestureRecognizer(pinch)
    let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap))
    tap.cancelsTouchesInView = false
    tap.delegate = context.coordinator
    view.addGestureRecognizer(tap)
    context.coordinator.view = view
    pane.attach(view)
    apply(view, context.coordinator)
    view.getTerminal().setCursorStyle(.blinkBar)
    return view
  }
  static func dismantleUIView(_ view: TermView, coordinator: Coordinator) {
    // Pausing SwiftTerm's display link still retains its target.
    view.updateUiClosed()
    view.terminalDelegate = nil
    view.pane = nil
  }
  func updateUIView(_ view: TermView, context: Context) {
    context.coordinator.resized = resized
    context.coordinator.size = size
    apply(view, context.coordinator)
  }

  private func apply(_ view: TermView, _ coordinator: Coordinator) {
    view.takesKeyboard = direct
    view.caretViewTracksFocus = !direct
    if !direct, view.isFirstResponder { _ = view.resignFirstResponder() }
    if view.font.pointSize != size || coordinator.fonted == nil {
      let base = TerminalLook.font(size), bold = TerminalLook.bold(size)
      view.setFonts(normal: base, bold: bold, italic: TerminalLook.italic(base), boldItalic: TerminalLook.italic(bold))
      coordinator.fonted = size
    }
    guard coordinator.dark != dark else { return }
    coordinator.dark = dark
    pane.legible.dark = dark
    let look = TerminalLook.palette(dark: dark)
    view.installColors(look.ansi.map(TerminalLook.cell))
    view.nativeForegroundColor = TerminalLook.color(look.foreground)
    view.nativeBackgroundColor = TerminalLook.color(look.background)
    view.backgroundColor = TerminalLook.color(look.background)
    view.caretColor = TerminalLook.color(look.cursor)
    view.caretTextColor = TerminalLook.color(look.background)
    view.selectedTextBackgroundColor = TerminalLook.color(look.selection)
    view.indicatorStyle = dark ? .white : .black
    view.keyboardAppearance = dark ? .dark : .light
  }

  @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var pane: Pane
    var resized: (Double) -> Void
    var size = 12.0
    var fonted: Double?
    var dark: Bool?
    weak var view: TermView?
    private var start = 12.0
    private var pending: Double?
    init(pane: Pane, resized: @escaping (Double) -> Void) { self.pane = pane; self.resized = resized }

    /// The picture follows the fingers; the size changes once, when they let go, to the nearest step.
    @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
      guard let view else { return }
      switch gesture.state {
      case .began: start = size; pending = nil
      case .changed:
        let low = TerminalLook.steps[0] / start, high = TerminalLook.steps[TerminalLook.steps.count - 1] / start
        let scale = min(high, max(low, gesture.scale))
        view.transform = CGAffineTransform(scaleX: scale, y: scale)
        let next = TerminalLook.snap(start * gesture.scale)
        if next != (pending ?? start) { Haptics.select() }
        pending = next == start ? nil : next
      default:
        view.transform = .identity
        if let pending, pending != size { size = pending; resized(pending) }
        pending = nil
      }
    }
    @objc func tap(_ gesture: UITapGestureRecognizer) {
      guard gesture.state == .ended, let view else { return }
      let mouse = view.allowMouseReporting && view.getTerminal().mouseMode != .off
      pane.tapped?(mouse, view.bounds.height > 0 ? (gesture.location(in: view).y - view.bounds.minY) / view.bounds.height : 1)
    }
    nonisolated func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
  }
}
