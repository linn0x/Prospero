import Foundation
import Network

public struct DaemonEndpoint: Codable, Equatable, Sendable {
  public var baseUrl: String
  public var token: String
  public var pid: Int32?
  public init(baseUrl: String, token: String, pid: Int32? = nil) { self.baseUrl = baseUrl; self.token = token; self.pid = pid }
}

public struct TerminalStatus: Equatable, Sendable {
  public enum Phase: Equatable, Sendable { case connecting, live, reconnecting(String), exited(Int?), failed(String) }
  public var phase: Phase = .connecting
  /// On the Mac the phone controls the grid. On the phone this viewer owns it.
  public var phoneSizing = false
  /// This phone and host support explicitly fitting the terminal to the phone.
  public var canSizePhone = false
  /// Another client owns the keyboard.
  public var observing = false
  /// Nobody does, so it can be had for the asking.
  public var unclaimed = false
  /// The other client keeps it.
  public var refused = false
  /// The oldest output is gone; what is on screen starts later.
  public var truncated = false
  public init() {}
  public var acceptsInput: Bool { phase == .live && !observing }
}

/// Where a terminal view gets its output and sends its input.
public protocol TerminalSource: AnyObject, Sendable {
  func open()
  /// `done` runs on the main thread once no handler can run again.
  func close(done: @escaping @MainActor @Sendable () -> Void)
  func input(_ bytes: Data)
  func resize(_ size: TerminalSize)
  func takeControl()
  /// Only if no other client has it.
  func requestControl()
  func release()
  /// Reads the whole screen again.
  func reconnect()
}
/// A terminal of another computer has one viewer.
extension TerminalSource {
  public func requestControl() {}
  public func release() {}
  public func reconnect() {}
}

/// One attachment to a session's terminal. Network, parsing and acknowledgement
/// all run on `queue`, so output never waits for the main thread.
public final class TerminalStream: TerminalSource, @unchecked Sendable {
  public struct Handlers: Sendable {
    /// Draw bytes. Runs on the stream's queue; the pointer is valid during the call.
    public var feed: @Sendable (UnsafeBufferPointer<UInt8>) -> Void
    /// The session's real grid. Runs on the stream's queue, before the bytes drawn for it.
    public var grid: @Sendable (TerminalSize) -> Void
    public var status: @Sendable (TerminalStatus) -> Void
    /// Asynchronous renderers discard pending frames when a snapshot replaces
    /// them, and return flow-control credit only once a whole page is applied.
    public var replay: (@Sendable (UnsafeBufferPointer<UInt8>) -> Void)?
    public var replace: (@Sendable () -> Void)?
    public var afterDraw: (@Sendable (@escaping @Sendable () -> Void) -> Void)?
    public init(
      feed: @escaping @Sendable (UnsafeBufferPointer<UInt8>) -> Void,
      grid: @escaping @Sendable (TerminalSize) -> Void,
      status: @escaping @Sendable (TerminalStatus) -> Void
    ) { self.feed = feed; self.grid = grid; self.status = status }
  }

  private let queue = DispatchQueue(label: "ai.prospero.terminal", qos: .userInteractive)
  private let session: String
  private let endpoint: @Sendable () -> DaemonEndpoint?
  private let handlers: Handlers
  private var connection: NWConnection?
  private var filter = TerminalQueryFilter()
  private var status = TerminalStatus()
  private var closed = false
  private var retry = 0
  private var clientID: String?
  private var epoch: String?
  private var cursor: UInt64?
  private var ready = false
  private var wantControl = true
  private var operation: UInt64 = 0
  /// The daemon does one input or resize at a time and refuses the next until
  /// it has answered. What is typed meanwhile waits here.
  private var resizeOperation: UInt64?, asking: UInt64?
  private var sentInput: (operation: UInt64, bytes: Data)?
  private var waitingInput = Data()
  private var desired: TerminalSize?
  private var granted: TerminalSize?
  private var snapshotGrid: TerminalSize?
  private var reported: TerminalSize?
  private var unacknowledged = 0
  private var checking = false

  public init(session: String, endpoint: @escaping @Sendable () -> DaemonEndpoint?, handlers: Handlers) {
    self.session = session
    self.endpoint = endpoint
    self.handlers = handlers
  }

  public func open() { queue.async { self.connect() } }

  public func close(done: @escaping @MainActor @Sendable () -> Void) {
    queue.async {
      self.closed = true
      self.connection?.cancel()
      self.connection = nil
      DispatchQueue.main.async(execute: done)
    }
  }

  public func input(_ bytes: Data) {
    queue.async {
      guard self.ready, self.status.acceptsInput else { return }
      self.waitingInput.append(bytes)
      self.flush()
    }
  }

  public func resize(_ size: TerminalSize) {
    guard size.isAcceptable else { return }
    queue.async {
      self.desired = size
      self.flush()
    }
  }

  public func takeControl() {
    queue.async {
      self.wantControl = true
      if self.ready { self.request(.acquire, Data(#"{"takeover":true}"#.utf8)) }
    }
  }

  public func requestControl() {
    queue.async {
      self.wantControl = true
      guard self.ready else { return }
      self.request(.acquire, Data(#"{"takeover":false}"#.utf8))
      self.asking = self.operation
    }
  }
  public func release() {
    queue.async {
      // Nor does it come back by itself after the next connection.
      self.wantControl = false
      if self.ready { self.request(.release, Data()) }
    }
  }
  public func reconnect() {
    queue.async {
      switch self.status.phase { case .exited: return; case .failed: self.publish { $0.phase = .connecting }; default: break }
      self.retry = 0
      self.restart()
    }
  }

  // MARK: Connection

  private func connect() {
    guard !closed else { return }
    guard let endpoint = endpoint(),
      let url = URL(string: endpoint.baseUrl.replacingOccurrences(of: "http", with: "ws", options: .anchored)
        + "/v1/terminals/\(session)/stream")
    else { return reconnect("Daemon is not running") }
    connection?.cancel()
    ready = false
    clientID = nil
    resizeOperation = nil
    // Whether the last input arrived is unknown; it is never sent twice.
    sentInput = nil
    waitingInput = Data()
    granted = nil
    snapshotGrid = nil
    reported = nil
    unacknowledged = 0

    let socket = NWProtocolWebSocket.Options()
    socket.autoReplyPing = true
    socket.maximumMessageSize = TerminalFrame.maxPayload + TerminalFrame.headerBytes
    socket.setAdditionalHeaders([("Authorization", "Bearer \(endpoint.token)")])
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    let parameters = NWParameters(tls: nil, tcp: tcp)
    parameters.preferNoProxies = true
    parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)

    let connection = NWConnection(to: .url(url), using: parameters)
    self.connection = connection
    connection.stateUpdateHandler = { [weak self, weak connection] state in
      guard let self, let connection, self.connection === connection else { return }
      switch state {
      case .ready: self.attach()
      case .failed(let error), .waiting(let error): self.reconnect(error.localizedDescription)
      default: break
      }
    }
    connection.start(queue: queue)
    receive(connection)
  }

  private func reconnect(_ reason: String) {
    connection?.cancel()
    connection = nil
    ready = false
    if closed { return }
    if case .exited = status.phase { return }
    if case .failed = status.phase { return }
    publish { $0.phase = .reconnecting(reason) }
    checkEnded()
    let delay = min(5, 0.1 * pow(2, Double(retry)))
    retry += 1
    queue.asyncAfter(deadline: .now() + delay) { [weak self] in
      guard let self, self.connection == nil else { return }
      if case .exited = self.status.phase { return }
      self.connect()
    }
  }

  /// The daemon closes the stream of an archived or ended terminal without a
  /// word. Its last screen can still be read, and then there is nothing to wait for.
  private func checkEnded() {
    guard !checking, let endpoint = endpoint() else { return }
    checking = true
    let client = DaemonClient(endpoint), path = "/v1/terminals/\(session)"
    Task { [weak self] in
      struct Screen: Decodable { struct Size: Decodable { var cols, rows: UInt16 }; var seq: UInt64; var size: Size; var dataB64: String }
      struct Page: Decodable { var exited: Bool; var exitCode: Int? }
      let screen: Screen? = try? await client.get(path + "/snapshot")
      let page: Page? = try? await client.get(path + "/output", ["afterSeq": String(screen?.seq ?? 0)])
      self?.queue.async { [weak self] in
        guard let self else { return }
        self.checking = false
        guard page?.exited == true, !self.ready, !self.closed else { return }
        if case .exited = self.status.phase { return }
        self.connection?.cancel()
        self.connection = nil
        if let screen, let data = Data(base64Encoded: screen.dataB64), self.cursor != screen.seq {
          self.handlers.grid(TerminalSize(cols: screen.size.cols, rows: screen.size.rows))
          self.filter.snapshot(data, emit: self.handlers.feed)
        }
        self.publish { $0.phase = .exited(page?.exitCode) }
      }
    }
  }

  private func attach() {
    // A host that cannot checkpoint the current terminal mode can resume
    // at our cursor, but only for the same process.
    var body: [String: Any] = ["wantControl": wantControl]
    if let cursor, let epoch {
      body["afterSeq"] = cursor
      body["epoch"] = epoch
    } else {
      cursor = nil
      filter.reset()
    }
    send(TerminalFrame(.attach, 0, (try? JSONSerialization.data(withJSONObject: body)) ?? Data()))
  }

  private func receive(_ connection: NWConnection) {
    connection.receiveMessage { [weak self, weak connection] data, _, _, error in
      guard let self, let connection, self.connection === connection else { return }
      if let error { return self.reconnect(error.localizedDescription) }
      guard let data, !data.isEmpty else { return self.reconnect("Terminal stream closed") }
      do { try self.handle(TerminalFrame(server: data)) } catch { return self.reconnect("Malformed terminal stream") }
      if self.connection === connection { self.receive(connection) }
    }
  }

  // MARK: Frames

  private struct Control: Decodable {
    var epoch, clientId, controllerId, code, message: String?
    var cols, rows: UInt16?
    var readOnly, exited, recoverable, ok, phoneSizing: Bool?
    var exitCode: Int?
  }

  private func handle(_ frame: TerminalFrame) throws {
    switch frame.kind {
    case .hello:
      let hello = try control(frame)
      if let epoch, epoch != hello.epoch { return restart() }
      epoch = hello.epoch
      clientID = hello.clientId
      if let cols = hello.cols, let rows = hello.rows {
        let size = TerminalSize(cols: cols, rows: rows)
        // A resume without a checkpoint keeps the old renderer. In that
        // case Hello may describe the process's original grid.
        if cursor == nil { granted = size; handlers.grid(size) }
        else { snapshotGrid = size }
      }
      updateControl(hello)
    case .snapshot:
      if let size = snapshotGrid { granted = size; handlers.grid(size); snapshotGrid = nil }
      filter.snapshot(frame.payload, emit: handlers.feed)
      commit(frame)
    case .output:
      guard (cursor ?? 0) < UInt64.max, frame.sequence == (cursor ?? 0) + 1 else { return restart() }
      if cursor == nil {
        // Older hosts may send a retained tail without a snapshot.
        filter.snapshot(frame.payload, emit: handlers.feed)
      } else {
        filter.push(frame.payload, replay: !ready, emit: handlers.feed)
      }
      commit(frame)
    case .resize:
      guard (cursor ?? 0) < UInt64.max, frame.sequence == (cursor ?? 0) + 1 else { return restart() }
      if cursor == nil { filter.snapshot(Data(), emit: handlers.feed) }
      if let size = TerminalSize(frame.payload) {
        granted = size
        handlers.grid(size)
      }
      commit(frame)
    case .ready:
      snapshotGrid = nil
      guard frame.sequence == (cursor ?? 0) else { return restart() }
      ready = true
      retry = 0
      if cursor == nil { cursor = frame.sequence }
      publish { $0.phase = .live }
      flush()
    case .state:
      let state = try control(frame)
      updateControl(state)
      flush()
    case .exit:
      let code = try control(frame).exitCode
      acknowledge()
      ready = false
      publish { $0.phase = .exited(code) }
    case .error:
      let failure = try control(frame)
      switch failure.code {
      case "history_gap", "history_truncated":
        publish { $0.truncated = true }
        restart()
      case "epoch_mismatch": restart()
      default:
        if failure.recoverable == true { return }
        publish { $0.phase = .failed(failure.message ?? "Terminal stream error") }
        connection?.cancel()
        connection = nil
      }
    case .result:
      if frame.sequence == asking {
        asking = nil
        if try control(frame).ok != true { publish { $0.refused = true } }
      }
      if frame.sequence == resizeOperation {
        resizeOperation = nil
        if try control(frame).ok != true { granted = nil; reported = nil }
        flush(resizing: granted != nil)
      } else if let sent = sentInput, frame.sequence == sent.operation {
        sentInput = nil
        let answer = try control(frame)
        if answer.ok != true, answer.code == "busy" {
          waitingInput = sent.bytes + waitingInput
          queue.asyncAfter(deadline: .now() + 0.005) { [weak self] in self?.flush() }
        } else { flush() }
      }
    default: throw TerminalFrame.Invalid(reason: "direction")
    }
  }

  private func updateControl(_ state: Control) {
    publish {
      $0.observing = state.controllerId != self.clientID || state.readOnly == true
      $0.phoneSizing = state.phoneSizing == true
      $0.unclaimed = state.controllerId == nil
      $0.refused = false
    }
  }

  private func control(_ frame: TerminalFrame) throws -> Control {
    try JSONDecoder().decode(Control.self, from: frame.payload)
  }

  /// The missing output cannot be recovered. Attach again from a full snapshot.
  private func restart() {
    cursor = nil
    epoch = nil
    connection?.cancel()
    connection = nil
    connect()
  }

  /// The daemon allows 256 KiB in flight. Acknowledge often enough that it
  /// never stalls, without answering every small frame during a burst.
  private func commit(_ frame: TerminalFrame) {
    cursor = frame.sequence
    let first = unacknowledged == 0
    unacknowledged += max(1, frame.payload.count)
    if unacknowledged >= 48 * 1024 { acknowledge() }
    else if first { queue.async { [weak self] in self?.acknowledge() } }
  }

  private func acknowledge() {
    guard unacknowledged > 0, let cursor else { return }
    unacknowledged = 0
    send(TerminalFrame(.applied, cursor))
  }

  /// A drag settles on its last size; keys typed in the meantime go together.
  private func flush(resizing: Bool = true) {
    guard ready, status.acceptsInput, resizeOperation == nil, sentInput == nil else { return }
    // While the phone sets the grid the daemon saves the Mac preference
    // for later. Each phone resize must not put a request ahead of input.
    if resizing, let desired, desired != (status.phoneSizing ? reported : granted) {
      reported = desired
      granted = desired
      operation += 1
      resizeOperation = operation
      return send(.resizeRequest(operation, desired))
    }
    if waitingInput.isEmpty { return }
    let next = Data(waitingInput.prefix(TerminalFrame.maxInput))
    waitingInput = waitingInput.dropFirst(next.count)
    operation += 1
    sentInput = (operation, next)
    send(TerminalFrame(.input, operation, next))
  }

  private func request(_ kind: TerminalFrame.Kind, _ payload: Data) {
    operation += 1
    send(TerminalFrame(kind, operation, payload))
  }

  private func send(_ frame: TerminalFrame) {
    guard let connection else { return }
    let context = NWConnection.ContentContext(
      identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
    connection.send(content: frame.encoded(), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
  }

  private func publish(_ change: (inout TerminalStatus) -> Void) {
    let old = status
    change(&status)
    if status != old { handlers.status(status) }
  }
}
