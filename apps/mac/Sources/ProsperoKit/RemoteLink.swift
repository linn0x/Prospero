import Foundation
import Network
import os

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

/// Why each computer was last not reached, for the words shown while it is
/// tried again. It is kept beside the cases of `RemoteProblem`, which are
/// listed in full elsewhere, and is gone once the computer is online.
public enum RemoteTrouble {
  public struct Note: Equatable, Sendable {
    public var problem: RemoteProblem
    /// This device was removed on that computer; its token is not merely wrong.
    public var revoked = false
  }
  private static let notes = OSAllocatedUnfairLock(initialState: [String: Note]())
  public static func last(_ host: String) -> Note? { notes.withLock { $0[host] } }
  static func note(_ host: String, _ note: Note?) { notes.withLock { $0[host] = note } }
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
    /// Every message that is not terminal output, by its type and as it arrived.
    public var message: (@Sendable (String, Data) -> Void)?
    /// An operation without its own reply, such as sending a message, failed.
    public var failure: (@Sendable (_ sid: String?, _ request: String?, _ reason: String) -> Void)?
    /// Milliseconds a question took to come back.
    public var latency: (@Sendable (Int) -> Void)?
    /// The address that worked, nil for the relay.
    public var route: (@Sendable (String?) -> Void)?
    public init(state: @escaping @Sendable (State) -> Void, sessions: @escaping @Sendable ([String: RemoteSession]) -> Void) { self.state = state; self.sessions = sessions }
  }
  /// How a phone uses the connection differs from how a computer does.
  public struct Options: Sendable {
    public enum Way: String, Codable, Sendable, CaseIterable { case auto, direct, relay }
    public var platform = "desktop"
    public var way = Way.auto
    /// Keeps trying after a failure even with nothing on screen.
    public var persistent = false
    /// Asks every 15 seconds, to know how slow the connection is.
    public var measured = false
    public init() {}
  }
  /// Which message answers a question.
  public struct Answer: Sendable {
    public var types: Set<String>
    public var requestId, sid, path: String?
    var requestType: String?
    func matchesFailure(_ error: Message) -> Bool {
      if let kind = error.requestType, kind != requestType { return false }
      if let id = error.requestId { return id == requestId }
      if let session = error.sid, session != sid { return false }
      if let file = error.path, file != path { return false }
      return true
    }
    /// The answer says nothing of the question; the next of its type is it.
    public var byTypeAlone = false
    public init(_ types: Set<String>, requestId: String? = nil, sid: String? = nil, path: String? = nil, byTypeAlone: Bool = false) {
      self.types = types; self.requestId = requestId; self.sid = sid; self.path = path; self.byTypeAlone = byTypeAlone
    }
  }

  let queue = DispatchQueue(label: "ai.prospero.remote", qos: .userInteractive)
  private var host: RemoteHost
  private let handlers: Handlers
  var isOnline: Bool { state.isOnline }
  private var state = State.idle { didSet { if state != oldValue { handlers.state(state) } } }
  private var attempts: [Attempt] = []
  private var connection: NWConnection?
  private var channel: SecureChannel?
  private var capabilities: Set<String> = []
  fileprivate var canSizePhone: Bool { options.platform == "ios" && capabilities.contains("term.phone-size.v1") }
  private var sessions: [String: RemoteSession] = [:] { didSet { if sessions != oldValue { handlers.sessions(sessions) } } }
  /// Raised by every new connection and by disconnecting, to void what waits.
  private var generation = 0
  private var retry = 0
  /// What the relay said in this round of attempts; it tells more than an address that is silent.
  private var told: RemoteProblem?
  private var revoked = false
  private var heard = DispatchTime.now(), pinged: DispatchTime?
  private var waiting: [CheckedContinuation<Void, any Error>] = []
  private var terminals: [ObjectIdentifier: RemoteTerminal] = [:]
  private var creating: [String: CheckedContinuation<RemoteSession, any Error>] = [:]
  private var browsing: (place: RemotePlace, done: CheckedContinuation<RemoteFolder, any Error>)?
  private var pending: [(id: Int, answer: Answer, done: CheckedContinuation<Data, any Error>)] = []
  private var questions = 0
  private var options: Options
  private static let pauses = [0.25, 0.5, 1, 2, 5]

  public init(_ host: RemoteHost, options: Options = Options(), handlers: Handlers) { self.host = host; self.options = options; self.handlers = handlers }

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

  /// Keep the link object that open terminal panes hold. Its next hello
  /// reattaches them at their own cursors, just as after a network break.
  func update(_ host: RemoteHost, way: Options.Way) {
    queue.async {
      guard host.id == self.host.id else { return }
      self.drop()
      self.finish(.cancelled)
      self.host = host
      self.options.way = way
      self.retry = 0
      self.terminals.values.forEach { $0.disconnected() }
      self.start()
    }
  }

  public func disconnect() {
    queue.async {
      self.generation += 1
      self.drop()
      self.finish(.cancelled)
      self.sessions = [:]
      self.state = .idle
      RemoteTrouble.note(self.host.id, nil)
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

  /// Sends a message that has no answer of its own, after those posted before
  /// it. `undelivered` runs on the link's queue when it could not go.
  public func post(_ message: [String: JSON], undelivered: @escaping @Sendable () -> Void = {}) {
    queue.async {
      guard self.state.isOnline else { return undelivered() }
      self.send(json: message)
    }
  }

  /// Sends a question and waits for the message that answers it. Without an
  /// answer of its own it gets a requestId and waits for the same one.
  public func ask(_ message: [String: JSON], answer: Answer, seconds: Double = 15) async throws -> Data {
    try await connect()
    return try await withCheckedThrowingContinuation { done in
      queue.async {
        guard self.state.isOnline else { return done.resume(throwing: RemoteProblem.closed) }
        var message = message, answer = answer
        answer.requestType = message["type"]?.string
        if answer.requestId == nil, answer.sid == nil, answer.path == nil, !answer.byTypeAlone {
          let request = UUID().uuidString.lowercased()
          message["requestId"] = .string(request)
          answer.requestId = request
        }
        // The answer to the same question asked again is for the later one.
        if answer.requestId == nil, let old = self.pending.firstIndex(where: { $0.answer.types == answer.types && $0.answer.sid == answer.sid && $0.answer.path == answer.path }) {
          self.pending.remove(at: old).done.resume(throwing: RemoteProblem.cancelled)
        }
        self.questions += 1
        let id = self.questions
        self.pending.append((id, answer, done))
        self.send(json: message)
        self.queue.asyncAfter(deadline: .now() + seconds) {
          if let index = self.pending.firstIndex(where: { $0.id == id }) { self.pending.remove(at: index).done.resume(throwing: RemoteProblem.timeout) }
        }
      }
    }
  }

  /// The app is in front again: what was given up is tried now, and a
  /// connection that died unnoticed is found out.
  public func wake() {
    queue.async {
      if self.state.isOnline {
        if self.pinged == nil { self.ping() }
        let current = self.generation
        self.queue.asyncAfter(deadline: .now() + 4) { if self.generation == current, self.pinged != nil { self.lost(.timeout) } }
      } else if self.attempts.isEmpty { self.retry = 0; self.generation += 1; self.start() }
    }
  }

  // MARK: Connecting

  /// One way to reach the computer, until one of them has won.
  private final class Attempt: @unchecked Sendable {
    let connection: NWConnection
    let relay: RemoteHost.Relay?
    var address: String?
    var greeting = SecureChannel.Greeting()
    var open: Bool
    var channel: SecureChannel?
    init(_ connection: NWConnection, relay: RemoteHost.Relay?) { self.connection = connection; self.relay = relay; open = relay == nil }
  }

  private func start() {
    generation += 1
    let current = generation
    if case .reconnecting = state {} else { state = .connecting }
    told = nil
    attempts = options.way == .relay ? [] : host.routes.map { let attempt = Attempt(Self.socket($0), relay: nil); attempt.address = $0.host; return attempt }
    if options.way != .direct, let relay = host.relay, let address = RemoteHost.relayAddress(relay.url) { attempts.append(Attempt(Self.socket(address), relay: relay)) }
    // "credentials_missing" and "tls" are this side's own words beside the relay's codes.
    if attempts.isEmpty { return lost(options.way != .relay ? .unreachable : .relay(host.relay == nil ? "credentials_missing" : "tls")) }
    for attempt in attempts {
      // The direct way is better when both work.
      let delay = attempt.relay != nil && attempts.count > 1 ? 0.75 : 0
      queue.asyncAfter(deadline: .now() + delay) { [weak self] in if let self, generation == current { begin(attempt) } }
    }
    // A relay far away takes longer than a computer in the same room.
    let patient = options.persistent && attempts.contains { $0.relay != nil }
    queue.asyncAfter(deadline: .now() + 6.75) { [weak self] in
      guard let self, generation == current else { return }
      for attempt in attempts where !patient || attempt.relay == nil && attempts.count > 1 { failed(attempt, .timeout) }
    }
    if patient {
      queue.asyncAfter(deadline: .now() + 15) { [weak self] in
        guard let self, generation == current else { return }
        for attempt in attempts { failed(attempt, .timeout) }
      }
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
      case .waiting(.tls) where attempt.relay != nil: failed(attempt, .relay("tls"))
      default: break
      }
    }
    attempt.connection.start(queue: queue)
  }

  private func failed(_ attempt: Attempt, _ problem: RemoteProblem) {
    guard let index = attempts.firstIndex(where: { $0 === attempt }) else { return }
    attempts.remove(at: index)
    attempt.connection.cancel()
    if case .relay = problem { told = problem }
    if problem.isFinal { lost(problem) } else if attempts.isEmpty { lost(told ?? problem) }
  }

  private func receive(_ attempt: Attempt) {
    attempt.connection.receiveMessage { [weak self] data, context, _, error in
      guard let self, attempts.contains(where: { $0 === attempt }) else { return }
      if let problem = Self.ending(context) { revoked = Self.removed(context); return failed(attempt, problem) }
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
        "clientInfo": ["platform": options.platform, "appVersion": Self.version]])), on: attempt.connection)
      attempt.channel = channel
      return false
    }
    let text = try attempt.channel!.open(data)
    let message = try JSONDecoder().decode(Message.self, from: text)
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
    RemoteTrouble.note(host.id, nil)
    handlers.route?(attempt.address)
    handlers.message?("hello.ok", text)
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

  /// The daemon closes with 4004 when this device was removed there.
  private static func removed(_ context: NWConnection.ContentContext?) -> Bool {
    guard let socket = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata else { return false }
    if case .privateCode(4004) = socket.closeCode { return true }
    if case .applicationCode(4004) = socket.closeCode { return true }
    return false
  }

  // MARK: Online

  private func receive() {
    guard let connection else { return }
    connection.receiveMessage { [weak self, weak connection] data, context, _, error in
      guard let self, let connection, self.connection === connection else { return }
      if let problem = Self.ending(context) { revoked = Self.removed(context); return lost(problem) }
      guard error == nil, let data, !data.isEmpty, let text = try? channel?.open(data) else { return lost(.closed) }
      heard = .now()
      if let message = try? JSONDecoder().decode(Message.self, from: text) {
        handle(message)
        if self.connection === connection, !message.type.hasPrefix("term.") {
          if message.type != "error" { settle(message, text) }
          handlers.message?(message.type, text)
        }
      }
      if self.connection === connection { receive() }
    }
  }

  private func handle(_ message: Message) {
    switch message.type {
    case "connection.pong":
      if let pinged { handlers.latency?(Int((DispatchTime.now().uptimeNanoseconds - pinged.uptimeNanoseconds) / 1_000_000)) }
      pinged = nil
    case "term.size.state":
      guard let sid = message.sid, let owned = message.owned else { return }
      for terminal in terminals.values where terminal.session == sid { terminal.sizing(owned) }
      if let error = message.error, message.action != "renew" { handlers.failure?(sid, nil, error) }
    case "term.snapshot", "term.output":
      guard let sid = message.sid else { return }
      for terminal in terminals.values where terminal.session == sid { terminal.show(message) }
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
      let kind = message.requestType, reason = message.message ?? message.code ?? "请求失败"
      if kind == "session.create", let id = message.requestId, let done = creating.removeValue(forKey: id) {
        return done.resume(throwing: RemoteProblem.refused(reason))
      }
      if kind == "workspace.list", let browsing, message.path == nil || message.path == browsing.place.path {
        self.browsing = nil
        return browsing.done.resume(throwing: RemoteProblem.refused(reason))
      }
      if kind == "term.size" {
        for terminal in terminals.values where terminal.session == message.sid { terminal.sizing(false) }
        handlers.failure?(message.sid, nil, reason)
        return
      }
      if kind == "session.attach" || kind?.hasPrefix("term.") == true || kind == nil && message.code == "shell_not_allowed" {
        let panes = terminals.values.filter { message.sid == nil || $0.session == message.sid }
        if !panes.isEmpty {
          for pane in panes {
            if message.code == "session_not_found" { pane.gone() } else { pane.refused(reason) }
          }
          return
        }
      }
      // An old daemon may omit all identifiers. Never fail several unrelated
      // requests for a single error, or attribute it to a different session.
      if let index = pending.firstIndex(where: { $0.answer.matchesFailure(message) }) {
        return pending.remove(at: index).done.resume(throwing: RemoteProblem.refused(reason))
      }
      if kind == nil, message.requestId == nil {
        if message.code == "session_not_found", let pane = terminals.values.filter({ !$0.shown && (message.sid == nil || $0.session == message.sid) }).min(by: { $0.asked < $1.asked }) {
          return pane.gone()
        }
        if message.sid == nil, let browsing {
          self.browsing = nil
          return browsing.done.resume(throwing: RemoteProblem.refused(reason))
        }
        if message.sid == nil, creating.count == 1, let (request, done) = creating.first {
          creating[request] = nil
          return done.resume(throwing: RemoteProblem.refused(reason))
        }
      }
      handlers.failure?(message.sid, message.requestId, reason)
    default: break
    }
  }

  /// Gives the answer to whoever asked.
  private func settle(_ message: Message, _ text: Data) {
    guard let index = pending.firstIndex(where: {
      $0.answer.types.contains(message.type) && ($0.answer.requestId == nil || $0.answer.requestId == message.requestId)
        && ($0.answer.sid == nil || $0.answer.sid == message.sid) && ($0.answer.path == nil || $0.answer.path == message.path)
    }) else { return }
    pending.remove(at: index).done.resume(returning: text)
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
      if pinged == nil, heard + 10 < .now() || options.measured && pingedAt + 15 < .now() { ping() }
      beat(current)
    }
  }

  private var pingedAt = DispatchTime.now()
  private func ping() { pinged = .now(); pingedAt = .now(); send(["type": "connection.ping", "id": UUID().uuidString]) }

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
    let ready = waiting, made = creating.values, folder = browsing, open = pending
    waiting = []; creating = [:]; browsing = nil; pending = []
    ready.forEach { $0.resume(throwing: problem) }
    made.forEach { $0.resume(throwing: RemoteProblem.unknownOutcome) }
    folder?.done.resume(throwing: problem)
    open.forEach { $0.done.resume(throwing: problem) }
  }

  private func lost(_ problem: RemoteProblem) {
    // Only what has been online, or has a terminal on screen, is tried again.
    let again = !problem.isFinal && (state.isOnline || retry > 0 || !terminals.isEmpty || options.persistent)
    RemoteTrouble.note(host.id, .init(problem: problem, revoked: revoked && problem == .unpaired))
    revoked = false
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
  func send(json message: [String: JSON]) {
    guard let connection, channel != nil, let data = try? JSONEncoder().encode(message) else { return }
    transmit(channel!.seal(data), on: connection)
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
    enum Key: String, CodingKey { case type, sid, code, message, error, requestId, requestType, path, root, cwd, ansi, dataB64, seq, baseSeq, replay, owned, action, cols, rows, ok, host, session, sessions, entries, events }
    var type: String
    var sid, code, message, error, requestId, requestType, path, root, cwd, ansi, dataB64: String?
    var seq, baseSeq: Int64?
    var replay, owned: Bool?
    var action: String?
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
      requestType = read(.requestType)
      path = read(.path); root = read(.root); cwd = read(.cwd); ansi = read(.ansi); dataB64 = read(.dataB64)
      baseSeq = read(.baseSeq); replay = read(.replay); owned = read(.owned); action = read(.action)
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
  private var awaitingSnapshot = false
  private var size: TerminalSize?, requested: TerminalSize?
  private var takeOnInput = true, wantsSize = false
  private var renewal = 0
  private var over = false, closed = false
  /// Something of it has arrived over this connection.
  private(set) var shown = false
  private(set) var asked = DispatchTime.now()

  public init(session: String, link: RemoteLink, handlers: TerminalStream.Handlers) { self.session = session; self.link = link; self.handlers = handlers }

  public func open() { link.queue.async { if !self.closed { self.link.add(self) } } }
  public func close(done: @escaping @MainActor @Sendable () -> Void) {
    link.queue.async {
      self.stopSizing()
      self.closed = true
      self.link.remove(self)
      DispatchQueue.main.async(execute: done)
    }
  }
  public func input(_ bytes: Data) { input(bytes) { _ in } }
  /// Reports generated by the emulator are not typing.
  public func reply(_ bytes: Data) { send(bytes, typing: false) { _ in } }
  /// The other computer takes at most 8192 bytes in one message. `sent` runs on
  /// the link's queue with how many bytes went; fewer than all when the
  /// connection or the terminal ended on the way.
  public func input(_ bytes: Data, sent: @escaping @Sendable (Int) -> Void) {
    send(bytes, typing: true, sent: sent)
  }
  private func send(_ bytes: Data, typing: Bool, sent: @escaping @Sendable (Int) -> Void) {
    link.queue.async {
      if typing, !bytes.isEmpty, self.takeOnInput { self.takeSize() }
      var rest = bytes[...]
      while !rest.isEmpty, !self.closed, !self.over, self.status.acceptsInput, self.link.isOnline {
        self.link.send(["type": "term.input", "sid": self.session, "dataB64": rest.prefix(Self.piece).base64EncodedString()])
        rest = rest.dropFirst(Self.piece)
      }
      sent(bytes.count - rest.count)
    }
  }
  public static let piece = 8192
  public func resize(_ size: TerminalSize) {
    guard size.isAcceptable else { return }
    link.queue.async { self.size = size; self.fit() }
  }
  public func takeControl() { link.queue.async { self.takeSize() } }
  public func release() { link.queue.async { self.stopSizing() } }

  // On the link's queue from here.

  func attach(resync: Bool = false) {
    guard !over else { return }
    shown = false
    if !resync {
      sizing(false)
      takeOnInput = true
    }
    asked = .now()
    var request: [String: Any] = ["type": "session.attach", "sid": session, "compact": true, "preferSnapshot": true]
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
    guard let seq = message.seq, seq >= 0, !closed else { return }
    let replay = message.replay == true
    let feed = replay ? handlers.replay ?? handlers.feed : handlers.feed
    if message.type == "term.snapshot" {
      guard let data = Self.payload(message) else { return resync() }
      awaitingSnapshot = false
      handlers.replace?()
      grid(message.cols, message.rows)
      filter.snapshot(data, emit: handlers.replay ?? handlers.feed)
    } else {
      guard !awaitingSnapshot else { return }
      if let cursor, seq <= cursor { return }
      // A compact page may cover several output events. Older hosts omit
      // baseSeq, so only compare when the page declares its starting point.
      if let base = message.baseSeq, base != cursor { return resync() }
      if let events = message.events, !events.isEmpty {
        for event in events {
          if event.type == "resize", let size = event.size {
            grid(size.cols, size.rows)
          } else if let text = event.dataB64, let data = Data(base64Encoded: text) {
            filter.push(data, replay: replay, emit: feed)
          } else { return resync() }
        }
      } else if let data = Self.payload(message) {
        filter.push(data, replay: replay, emit: feed)
      } else { return resync() }
    }
    cursor = seq
    live()
    if let afterDraw = handlers.afterDraw {
      let asked = asked
      afterDraw { [weak self] in
        self?.link.queue.async { [weak self] in
          guard let self, self.asked == asked, !closed, link.isOnline else { return }
          acknowledge(seq)
        }
      }
    } else { acknowledge(seq) }
  }
  private static func payload(_ message: RemoteLink.Message) -> Data? {
    if let text = message.dataB64, !text.isEmpty { return Data(base64Encoded: text) }
    if let ansi = message.ansi { return Data(ansi.utf8) }
    return message.dataB64 == "" ? Data() : nil
  }
  private func resync() {
    guard !awaitingSnapshot else { return }
    awaitingSnapshot = true
    cursor = nil
    attach(resync: true)
  }
  private func acknowledge(_ seq: Int64) {
    link.send(["type": "term.ack", "sid": session, "seq": seq])
  }
  /// The other computer is connected but did not answer.
  public static let silent = "no answer"
  func gone() { over = true; sizing(false); publish { $0.phase = .exited(nil) } }
  func refused(_ reason: String) { publish { $0.phase = .failed(reason) } }
  func disconnected() { if !over { sizing(false); publish { $0.phase = .reconnecting("") } } }

  private func live() {
    shown = true
    publish { $0.phase = .live; $0.canSizePhone = link.canSizePhone }
  }
  private func grid(_ cols: UInt16?, _ rows: UInt16?) {
    guard let cols, let rows else { return }
    handlers.grid(TerminalSize(cols: cols, rows: rows))
  }
  /// Layout only records a preference until the user types or asks to fit.
  /// Once the Mac takes the size back, only an explicit action can reclaim it.
  private func takeSize() {
    guard !closed, !over, status.acceptsInput, link.isOnline, link.canSizePhone else { return }
    takeOnInput = false
    wantsSize = true
    fit()
  }
  private func fit() {
    guard wantsSize, let size, size != requested else { return }
    // While the first request is in flight, keep the newest preference.
    guard status.phoneSizing || requested == nil else { return }
    requested = size
    sendSize(status.phoneSizing ? "fit" : "take", size)
  }
  private func sendSize(_ action: String, _ size: TerminalSize) {
    link.send(["type": "term.size", "sid": session, "action": action, "cols": Int(size.cols), "rows": Int(size.rows)])
  }
  private func stopSizing() {
    if wantsSize, let requested, link.isOnline { sendSize("release", requested) }
    sizing(false)
  }
  func sizing(_ owned: Bool) {
    guard owned else {
      renewal += 1
      wantsSize = false
      requested = nil
      publish { $0.phoneSizing = false }
      return
    }
    guard wantsSize, !status.phoneSizing else { return }
    publish { $0.phoneSizing = true }
    fit()
    renew(renewal)
  }
  private func renew(_ generation: Int) {
    link.queue.asyncAfter(deadline: .now() + 8) { [weak self] in
      guard let self, renewal == generation, status.phoneSizing, let requested, link.isOnline, !closed, !over else { return }
      sendSize("renew", requested)
      renew(generation)
    }
  }

  private func publish(_ change: (inout TerminalStatus) -> Void) {
    let old = status
    change(&status)
    if status != old { handlers.status(status) }
  }
}
