import Foundation
import Network

/// Why another computer cannot be used.
public enum RemoteProblem: Error, Equatable, Sendable {
  case unreachable, closed, timeout
  /// The other side no longer accepts this pairing.
  case unpaired
  /// It proved to be another computer than the one that was paired.
  case untrusted
  case outdated
  case relay(String)
  case refused(String)
  case cancelled
  /// The connection ended before the answer, so a terminal may have been opened.
  case unknownOutcome
  /// Trying again cannot help.
  public var isFinal: Bool { [.unpaired, .untrusted, .outdated].contains(self) }
}

/// The connection to one other computer: found over its own network or a relay,
/// encrypted, and made again when it breaks. All work runs on its queue, so
/// terminal output never waits for the main thread.
public final class RemoteLink: @unchecked Sendable {
  public enum State: Equatable, Sendable {
    case idle, connecting, reconnecting(Int), failed(RemoteProblem)
    case online(relay: Bool)
    public var isOnline: Bool { if case .online = self { true } else { false } }
  }
  public struct Handlers: Sendable {
    /// Both run on the link's queue.
    public var state: @Sendable (State) -> Void
    public var sessions: @Sendable ([String: RemoteSession]) -> Void
    public init(state: @escaping @Sendable (State) -> Void, sessions: @escaping @Sendable ([String: RemoteSession]) -> Void) { self.state = state; self.sessions = sessions }
  }

  let queue = DispatchQueue(label: "ai.prospero.remote", qos: .userInteractive)
  private let host: RemoteHost
  private let handlers: Handlers
  var isOnline: Bool { state.isOnline }
  private var state = State.idle { didSet { if state != oldValue { handlers.state(state) } } }
  private var attempts: [Attempt] = []
  private var connection: NWConnection?
  private var channel: SecureChannel?
  private var capabilities: Set<String> = []
  private var sessions: [String: RemoteSession] = [:] { didSet { if sessions != oldValue { handlers.sessions(sessions) } } }
  /// Raised by every new connection and by disconnecting, to void what waits.
  private var generation = 0
  private var retry = 0
  private var heard = DispatchTime.now(), pinged: DispatchTime?
  private var waiting: [CheckedContinuation<Void, any Error>] = []
  private var terminals: [ObjectIdentifier: RemoteTerminal] = [:]
  private var creating: [String: CheckedContinuation<RemoteSession, any Error>] = [:]
  private var browsing: (place: RemotePlace, done: CheckedContinuation<RemoteFolder, any Error>)?
  private static let pauses = [0.25, 0.5, 1, 2, 5]

  public init(_ host: RemoteHost, handlers: Handlers) { self.host = host; self.handlers = handlers }

  // MARK: What the app asks for

  /// Waits until it is online or known not to be.
  public func connect() async throws {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
      queue.async {
        if self.state.isOnline { return done.resume() }
        self.waiting.append(done)
        if self.attempts.isEmpty { self.start() }
      }
    }
  }

  public func disconnect() {
    queue.async {
      self.generation += 1
      self.drop()
      self.finish(.cancelled)
      self.sessions = [:]
      self.state = .idle
    }
  }

  public func create(in cwd: String) async throws -> RemoteSession {
    try await connect()
    let request = UUID().uuidString.lowercased()
    return try await withCheckedThrowingContinuation { done in
      queue.async {
        guard self.state.isOnline else { return done.resume(throwing: RemoteProblem.closed) }
        self.creating[request] = done
        self.send(["type": "session.create", "requestId": request, "agent": "shell", "kind": "pty", "cwd": cwd, "cols": 120, "rows": 36])
        self.queue.asyncAfter(deadline: .now() + 15) { self.creating.removeValue(forKey: request)?.resume(throwing: RemoteProblem.unknownOutcome) }
      }
    }
  }

  public func folder(_ place: RemotePlace) async throws -> RemoteFolder {
    try await connect()
    return try await withCheckedThrowingContinuation { done in
      queue.async {
        guard self.state.isOnline else { return done.resume(throwing: RemoteProblem.closed) }
        // The answer names only the place, so there can be one question at a time.
        self.browsing?.done.resume(throwing: RemoteProblem.cancelled)
        self.browsing = (place, done)
        var request = ["type": "workspace.list", "path": place.path]
        if self.hasDrives { request["root"] = place.root }
        self.send(request)
        let asked = self.generation
        self.queue.asyncAfter(deadline: .now() + 10) {
          guard let browsing = self.browsing, browsing.place == place, self.generation == asked else { return }
          self.browsing = nil
          browsing.done.resume(throwing: RemoteProblem.timeout)
        }
      }
    }
  }

  public func end(_ session: String) {
    queue.async {
      guard self.state.isOnline else { return }
      self.send(["type": "session.kill", "sid": session])
    }
  }

  private var hasDrives: Bool { capabilities.contains("workspace.roots-mkdir.v1") }

  // MARK: Connecting

  /// One way to reach the computer, until one of them has won.
  private final class Attempt: @unchecked Sendable {
    let connection: NWConnection
    let relay: RemoteHost.Relay?
    var greeting = SecureChannel.Greeting()
    var open: Bool
    var channel: SecureChannel?
    init(_ connection: NWConnection, relay: RemoteHost.Relay?) { self.connection = connection; self.relay = relay; open = relay == nil }
  }

  private func start() {
    generation += 1
    let current = generation
    if case .reconnecting = state {} else { state = .connecting }
    attempts = host.routes.map { Attempt(Self.socket($0), relay: nil) }
    if let relay = host.relay, let address = RemoteHost.relayAddress(relay.url) { attempts.append(Attempt(Self.socket(address), relay: relay)) }
    if attempts.isEmpty { return lost(.unreachable) }
    for attempt in attempts {
      // The direct way is better when both work.
      let delay = attempt.relay != nil && attempts.count > 1 ? 0.75 : 0
      queue.asyncAfter(deadline: .now() + delay) { [weak self] in if let self, generation == current { begin(attempt) } }
    }
    queue.asyncAfter(deadline: .now() + 6.75) { [weak self] in
      guard let self, generation == current else { return }
      for attempt in attempts { failed(attempt, .timeout) }
    }
  }

  private static func socket(_ url: URL) -> NWConnection {
    let socket = NWProtocolWebSocket.Options(), tcp = NWProtocolTCP.Options()
    socket.autoReplyPing = true
    socket.maximumMessageSize = 24 << 20
    tcp.noDelay = true
    let secure = url.scheme == "wss", parameters = NWParameters(tls: secure ? NWProtocolTLS.Options() : nil, tcp: tcp)
    // A proxy cannot reach the local network.
    parameters.preferNoProxies = !secure
    parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
    return NWConnection(to: .url(url), using: parameters)
  }

  private func begin(_ attempt: Attempt) {
    guard attempts.contains(where: { $0 === attempt }) else { return }
    attempt.connection.stateUpdateHandler = { [weak self, weak attempt] state in
      guard let self, let attempt else { return }
      switch state {
      case .ready:
        guard attempts.contains(where: { $0 === attempt }) else { return }
        if let relay = attempt.relay {
          transmit(Self.json(["type": "client.open", "v": 1, "routeId": relay.routeId, "deviceId": relay.deviceId, "token": relay.token]), on: attempt.connection)
        } else { transmit(attempt.greeting.frame, on: attempt.connection) }
        receive(attempt)
      case .failed: failed(attempt, .unreachable); broken(attempt.connection)
      // Waiting for a route or for permission may still end well; a refusal does not.
      case .waiting(.posix(.ECONNREFUSED)): failed(attempt, .unreachable)
      default: break
      }
    }
    attempt.connection.start(queue: queue)
  }

  private func failed(_ attempt: Attempt, _ problem: RemoteProblem) {
    guard let index = attempts.firstIndex(where: { $0 === attempt }) else { return }
    attempts.remove(at: index)
    attempt.connection.cancel()
    if problem.isFinal || attempts.isEmpty { lost(problem) }
  }

  private func receive(_ attempt: Attempt) {
    attempt.connection.receiveMessage { [weak self] data, context, _, error in
      guard let self, attempts.contains(where: { $0 === attempt }) else { return }
      if let problem = Self.ending(context) { return failed(attempt, problem) }
      guard error == nil, let data, !data.isEmpty else { return failed(attempt, .closed) }
      do { if try welcome(attempt, data) { return receive() } } catch let error as RemoteProblem { return failed(attempt, error) } catch SecureChannel.Failure.untrusted { return failed(attempt, .untrusted) }
      catch SecureChannel.Failure.version { return failed(attempt, .outdated) } catch { return failed(attempt, .closed) }
      receive(attempt)
    }
  }

  /// True once this attempt has become the connection.
  private func welcome(_ attempt: Attempt, _ data: Data) throws -> Bool {
    if !attempt.open {
      let answer = try JSONDecoder().decode(Message.self, from: data)
      switch answer.type {
      case "client.status": break
      case "stream.ready": attempt.open = true; transmit(attempt.greeting.frame, on: attempt.connection)
      default: throw RemoteProblem.relay(answer.code ?? answer.type)
      }
      return false
    }
    guard attempt.channel != nil else {
      var channel = try attempt.greeting.finish(data, daemon: host.daemonKey)
      transmit(channel.seal(Self.json(["type": "hello", "token": host.token, "clientPubKey": host.keys.publicKey.base64EncodedString(),
        "clientInfo": ["platform": "desktop", "appVersion": Self.version]])), on: attempt.connection)
      attempt.channel = channel
      return false
    }
    let message = try JSONDecoder().decode(Message.self, from: attempt.channel!.open(data))
    guard message.type == "hello.ok" else { throw message.code == "auth_failed" ? RemoteProblem.unpaired : .closed }
    guard (message.host?.negotiatedProtocolVersion ?? message.host?.protocolVersion ?? 0) >= 16 else { throw RemoteProblem.outdated }
    connection = attempt.connection
    channel = attempt.channel
    for other in attempts where other !== attempt { other.connection.cancel() }
    attempts = []
    capabilities = Set(message.host?.capabilities ?? [])
    retry = 0
    heard = .now(); pinged = nil
    sessions = Dictionary((message.sessions?.items ?? []).filter(\.isOpen).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    state = .online(relay: attempt.relay != nil)
    let ready = waiting
    waiting = []
    ready.forEach { $0.resume() }
    terminals.values.forEach { $0.attach() }
    beat(generation)
    return true
  }
  private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

  /// Codes the daemon closes with when a pairing is not accepted.
  private static func ending(_ context: NWConnection.ContentContext?) -> RemoteProblem? {
    guard let socket = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata, socket.opcode == .close else { return nil }
    if case .privateCode(let code) = socket.closeCode, [4001, 4004].contains(code) { return .unpaired }
    if case .applicationCode(let code) = socket.closeCode, [4001, 4004].contains(code) { return .unpaired }
    return .closed
  }

  // MARK: Online

  private func receive() {
    guard let connection else { return }
    connection.receiveMessage { [weak self, weak connection] data, context, _, error in
      guard let self, let connection, self.connection === connection else { return }
      if let problem = Self.ending(context) { return lost(problem) }
      guard error == nil, let data, !data.isEmpty, let text = try? channel?.open(data) else { return lost(.closed) }
      heard = .now()
      if let message = try? JSONDecoder().decode(Message.self, from: text) { handle(message) }
      if self.connection === connection { receive() }
    }
  }

  private func handle(_ message: Message) {
    switch message.type {
    case "connection.pong": pinged = nil
    case "term.snapshot", "term.output":
      guard let sid = message.sid, let seq = message.seq else { return }
      for terminal in terminals.values where terminal.session == sid { terminal.show(message) }
      send(["type": "term.ack", "sid": sid, "seq": seq])
    case "session.state": if let session = message.session { note(session) }
    case "session.create.result":
      if message.ok == true, let session = message.session { note(session) }
      guard let request = message.requestId, let done = creating.removeValue(forKey: request) else { return }
      if message.ok == true, let session = message.session { done.resume(returning: session) } else { done.resume(throwing: RemoteProblem.refused(message.error ?? "")) }
    case "workspace.listing":
      guard let browsing, message.path == browsing.place.path, message.root ?? "home" == browsing.place.root else { return }
      self.browsing = nil
      if let error = message.error { return browsing.done.resume(throwing: RemoteProblem.refused(error)) }
      let folders = (message.entries?.items ?? []).filter { $0.kind == "dir" }.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
      browsing.done.resume(returning: RemoteFolder(place: browsing.place, cwd: message.cwd ?? "", folders: folders, hasDrives: hasDrives))
    case "error":
      if message.code == "auth_failed" { return lost(.unpaired) }
      // Requests are answered in order, and this names none of them.
      if message.code == "session_not_found" { terminals.values.filter { !$0.shown }.min { $0.asked < $1.asked }?.gone() }
      else if let browsing { self.browsing = nil; browsing.done.resume(throwing: RemoteProblem.refused(message.message ?? "")) }
      else if creating.count == 1, let (request, done) = creating.first { creating[request] = nil; done.resume(throwing: RemoteProblem.refused(message.message ?? "")) }
      else if message.code == "shell_not_allowed" { terminals.values.forEach { $0.refused(message.message ?? "") } }
    default: break
    }
  }

  private func note(_ session: RemoteSession) {
    guard session.kind == .pty else { return }
    if session.isOpen { sessions[session.id] = session } else {
      sessions[session.id] = nil
      for terminal in terminals.values where terminal.session == session.id { terminal.gone() }
    }
  }

  private func beat(_ current: Int) {
    queue.asyncAfter(deadline: .now() + 5) { [weak self] in
      guard let self, generation == current, state.isOnline else { return }
      if let pinged, pinged + 15 < .now() { return lost(.timeout) }
      if pinged == nil, heard + 10 < .now() { pinged = .now(); send(["type": "connection.ping", "id": UUID().uuidString]) }
      beat(current)
    }
  }

  private func broken(_ connection: NWConnection) { if self.connection === connection { lost(.closed) } }

  private func drop() {
    attempts.forEach { $0.connection.cancel() }
    attempts = []
    connection?.cancel()
    connection = nil
    channel = nil
    capabilities = []
  }

  /// Ends everything that waited for the connection.
  private func finish(_ problem: RemoteProblem) {
    let ready = waiting, made = creating.values, asked = browsing
    waiting = []; creating = [:]; browsing = nil
    ready.forEach { $0.resume(throwing: problem) }
    made.forEach { $0.resume(throwing: RemoteProblem.unknownOutcome) }
    asked?.done.resume(throwing: problem)
  }

  private func lost(_ problem: RemoteProblem) {
    // Only what has been online, or has a terminal on screen, is tried again.
    let again = !problem.isFinal && (state.isOnline || retry > 0 || !terminals.isEmpty)
    drop()
    finish(problem)
    generation += 1
    terminals.values.forEach { if again { $0.disconnected() } else { $0.refused("") } }
    guard again else { retry = 0; state = .failed(problem); return }
    let pause = Self.pauses[min(retry, Self.pauses.count - 1)], current = generation
    retry += 1
    state = .reconnecting(retry)
    queue.asyncAfter(deadline: .now() + pause) { [weak self] in if let self, generation == current, attempts.isEmpty { start() } }
  }

  // MARK: Terminals

  func add(_ terminal: RemoteTerminal) {
    terminals[ObjectIdentifier(terminal)] = terminal
    if state.isOnline { terminal.attach() } else if attempts.isEmpty, retry == 0 { start() }
  }
  func remove(_ terminal: RemoteTerminal) {
    guard terminals.removeValue(forKey: ObjectIdentifier(terminal)) != nil, state.isOnline, !terminals.values.contains(where: { $0.session == terminal.session }) else { return }
    send(["type": "session.detach", "sid": terminal.session])
  }

  // MARK: Messages

  func send(_ message: [String: Any]) {
    guard let connection, channel != nil else { return }
    transmit(channel!.seal(Self.json(message)), on: connection)
  }
  private static func json(_ message: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: message)) ?? Data() }
  private func transmit(_ frame: Data, on connection: NWConnection) {
    let context = NWConnection.ContentContext(identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
    connection.send(content: frame, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
  }

  /// Any message of the other side. A field that is not what is expected here
  /// belongs to a message that is not used.
  struct Message: Decodable {
    struct Host: Decodable { var capabilities: [String]?; var protocolVersion, negotiatedProtocolVersion: Int? }
    struct Entry: Decodable { var name, kind: String }
    struct Event: Decodable { struct Size: Decodable { var cols, rows: UInt16 }; var type: String; var dataB64: String?; var size: Size? }
    enum Key: String, CodingKey { case type, sid, code, message, error, requestId, path, root, cwd, ansi, dataB64, seq, cols, rows, ok, host, session, sessions, entries, events }
    var type: String
    var sid, code, message, error, requestId, path, root, cwd, ansi, dataB64: String?
    var seq: Int64?
    var cols, rows: UInt16?
    var ok: Bool?
    var host: Host?
    var session: RemoteSession?
    var sessions: Readable<RemoteSession>?
    var entries: Readable<Entry>?
    var events: [Event]?

    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: Key.self)
      func read<Value: Decodable>(_ key: Key) -> Value? { try? fields.decodeIfPresent(Value.self, forKey: key) }
      type = try fields.decode(String.self, forKey: .type)
      sid = read(.sid); code = read(.code); message = read(.message); error = read(.error); requestId = read(.requestId)
      path = read(.path); root = read(.root); cwd = read(.cwd); ansi = read(.ansi); dataB64 = read(.dataB64)
      seq = read(.seq); cols = read(.cols); rows = read(.rows); ok = read(.ok); host = read(.host)
      session = read(.session); sessions = read(.sessions); entries = read(.entries); events = read(.events)
    }
  }
}

/// A terminal on another computer, for a view on this one.
public final class RemoteTerminal: TerminalSource, @unchecked Sendable {
  let session: String
  private let link: RemoteLink
  private let handlers: TerminalStream.Handlers
  private var filter = TerminalQueryFilter()
  private var status = TerminalStatus()
  private var cursor: Int64?
  private var size: TerminalSize?, granted: TerminalSize?
  private var over = false, closed = false
  /// Something of it has arrived over this connection.
  private(set) var shown = false
  private(set) var asked = DispatchTime.now()

  public init(session: String, link: RemoteLink, handlers: TerminalStream.Handlers) { self.session = session; self.link = link; self.handlers = handlers }

  public func open() { link.queue.async { if !self.closed { self.link.add(self) } } }
  public func close(done: @escaping @MainActor @Sendable () -> Void) {
    link.queue.async {
      self.closed = true
      self.link.remove(self)
      DispatchQueue.main.async(execute: done)
    }
  }
  public func input(_ bytes: Data) {
    link.queue.async {
      guard self.status.acceptsInput else { return }
      var rest = bytes[...]
      while !rest.isEmpty {
        self.link.send(["type": "term.input", "sid": self.session, "dataB64": rest.prefix(128 << 10).base64EncodedString()])
        rest = rest.dropFirst(128 << 10)
      }
    }
  }
  public func resize(_ size: TerminalSize) {
    guard size.isAcceptable else { return }
    link.queue.async { self.size = size; self.fit() }
  }
  public func takeControl() {}

  // On the link's queue from here.

  func attach() {
    guard !over else { return }
    shown = false
    granted = nil
    asked = .now()
    var request: [String: Any] = ["type": "session.attach", "sid": session, "compact": true]
    if let cursor { request["lastSeq"] = cursor }
    link.send(request)
    let asked = asked
    link.queue.asyncAfter(deadline: .now() + 20) { [weak self] in
      guard let self, !shown, !over, !closed, self.asked == asked, link.isOnline else { return }
      refused(Self.silent)
    }
    // After a break with nothing missed there is nothing to send, only the state.
    if cursor != nil { live() }
  }

  func show(_ message: RemoteLink.Message) {
    guard let seq = message.seq, !closed else { return }
    if message.type == "term.snapshot" {
      filter.reset()
      grid(message.cols, message.rows)
      draw(Data([27, UInt8(ascii: "c")]))
    } else if let cursor, seq <= cursor { return }
    if let events = message.events, !events.isEmpty {
      for event in events {
        if event.type == "resize" { grid(event.size?.cols, event.size?.rows) } else if let text = event.dataB64, let data = Data(base64Encoded: text) { draw(data) }
      }
    } else if let text = message.dataB64, !text.isEmpty { if let data = Data(base64Encoded: text) { draw(data) } }
    else if let text = message.ansi, !text.isEmpty { draw(Data(text.utf8)) }
    cursor = seq
    live()
  }
  /// The other computer is connected but did not answer.
  public static let silent = "no answer"
  func gone() { over = true; publish { $0.phase = .exited(nil) } }
  func refused(_ reason: String) { publish { $0.phase = .failed(reason) } }
  func disconnected() { if !over { publish { $0.phase = .reconnecting("") } } }

  private func live() {
    shown = true
    publish { $0.phase = .live }
    fit()
  }
  private func grid(_ cols: UInt16?, _ rows: UInt16?) {
    guard let cols, let rows else { return }
    granted = TerminalSize(cols: cols, rows: rows)
    handlers.grid(TerminalSize(cols: cols, rows: rows))
  }
  /// The other computer keeps its own size while someone there uses the terminal.
  private func fit() {
    guard status.phase == .live, let size, size != granted else { return }
    granted = size
    link.send(["type": "term.resize", "sid": session, "cols": Int(size.cols), "rows": Int(size.rows)])
  }
  private func draw(_ data: Data) { filter.push(data, emit: handlers.feed) }
  private func publish(_ change: (inout TerminalStatus) -> Void) {
    let old = status
    change(&status)
    if status != old { handlers.status(status) }
  }
}
