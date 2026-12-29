import Foundation
import Network
#if PROSPERO_RELAY_BENCH
import Security
#endif

/// The link owns this socket and all its callbacks on one serial queue.
/// One authenticated QUIC connection carries two ordered byte streams.
/// Commands and the handshake always go on stream 0. The daemon can send
/// bulk data independently on stream 1 after both ends enable its counters.
final class RelaySocket: @unchecked Sendable {
  private static let alpn = "prospero-relay-v1"
  private static let maxFrame = 16 << 20
  private let websocket: NWConnection?
  private let group: NWConnectionGroup?
  var isQUIC: Bool { group != nil }
  var stateUpdateHandler: (@Sendable (NWConnection.State) -> Void)?
  var viabilityUpdateHandler: (@Sendable (Bool) -> Void)?
  var betterPathUpdateHandler: (@Sendable (Bool) -> Void)?
  private var streams: [NWConnection] = []
  private var ready = Set<Int>()
  private var closed = false, bulk = false, ending = false
  private var writing = 0
  typealias Reader = @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void
  private var reader: Reader?
  private var buffered: [(lane: Int, data: Data, binary: Bool, end: Bool)] = []
  private var bodies = [Data(), Data()]

  init(_ socket: NWConnection) {
    websocket = socket
    group = nil
  }

  init?(quic url: URL) {
    guard let host = url.host(percentEncoded: false), !host.isEmpty,
      let number = UInt16(exactly: url.port ?? 443), number > 0, let port = NWEndpoint.Port(rawValue: number) else { return nil }
    let options = NWProtocolQUIC.Options(alpn: [Self.alpn])
    options.idleTimeout = 30_000
    options.initialMaxData = 2 << 20
    options.initialMaxStreamDataBidirectionalLocal = 1 << 20
    if url.scheme != "wss" {
      #if PROSPERO_RELAY_BENCH
      // Standalone loopback benchmark only. Pin its disposable leaf directly,
      // without installing any local root or changing system trust.
      guard url.scheme == "ws", host == "127.0.0.1",
        let path = ProcessInfo.processInfo.environment["PROSPERO_BENCH_QUIC_CERT"],
        let pin = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
      sec_protocol_options_set_verify_block(options.securityProtocolOptions, { @Sendable metadata, _, done in
        var leaf: Data?
        _ = sec_protocol_metadata_access_peer_certificate_chain(metadata) { certificate in
          if leaf == nil { leaf = SecCertificateCopyData(sec_certificate_copy_ref(certificate).takeRetainedValue()) as Data }
        }
        done(leaf == pin)
      }, .global())
      #else
      return nil
      #endif
    }
    let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
    group = NWConnectionGroup(with: NWMultiplexGroup(to: endpoint), using: NWParameters(quic: options))
    websocket = nil
  }

  func start(queue: DispatchQueue) {
    if let websocket {
      websocket.stateUpdateHandler = stateUpdateHandler
      websocket.viabilityUpdateHandler = viabilityUpdateHandler
      websocket.betterPathUpdateHandler = betterPathUpdateHandler
      return websocket.start(queue: queue)
    }
    // Register a stream handler to start the group. This protocol never
    // asks the relay to open a stream in the reverse direction.
    group?.newConnectionHandler = { $0.cancel() }
    group?.stateUpdateHandler = { [weak self] state in
      guard let self, !closed else { return }
      switch state {
      case .ready: openStreams(queue)
      case .waiting(let error): stateUpdateHandler?(.waiting(error))
      case .failed(let error): fail(error)
      case .cancelled: fail(.posix(.ECONNRESET))
      default: break
      }
    }
    group?.start(queue: queue)
  }

  private func openStreams(_ queue: DispatchQueue) {
    guard let group, streams.isEmpty else { return }
    let metadata = group.metadata(definition: NWProtocolQUIC.definition) as? NWProtocolQUIC.Metadata
    guard metadata?.negotiatedALPN == Self.alpn else { return fail() }
    for lane in 0..<2 {
      let options = NWProtocolQUIC.Options()
      options.direction = .bidirectional
      guard let stream = NWConnection(from: group, using: options) else { return fail() }
      streams.append(stream)
      if lane == 0 {
        stream.viabilityUpdateHandler = viabilityUpdateHandler
        stream.betterPathUpdateHandler = betterPathUpdateHandler
      }
      stream.stateUpdateHandler = { [weak self] state in
        guard let self, !closed else { return }
        switch state {
        case .ready where ready.insert(lane).inserted:
          // Lane labels are independent of QUIC stream IDs. Some OS versions
          // reserve the first ID for the group. Nothing is sent as early data.
          streams[lane].send(content: Data([UInt8(lane)]), completion: .contentProcessed { [weak self] error in
            if let error { self?.fail(error) }
          })
          if ready.count == 2 {
            readHeader(0)
            stateUpdateHandler?(.ready)
          }
        case .failed(let error): fail(error)
        case .cancelled: fail(.posix(.ECONNRESET))
        default: break
        }
      }
      stream.start(queue: queue)
    }
  }

  func cancel() {
    closed = true
    reader = nil
    websocket?.cancel()
    streams.forEach { $0.cancel() }
    group?.cancel()
  }

  private func fail(_ error: NWError = .posix(.EPROTO)) {
    guard !closed else { return }
    cancel()
    stateUpdateHandler?(.failed(error))
  }

  func send(content: Data, contentContext: NWConnection.ContentContext, isComplete: Bool, completion: NWConnection.SendCompletion) {
    if let websocket { return websocket.send(content: content, contentContext: contentContext, isComplete: isComplete, completion: completion) }
    guard case .contentProcessed(let done) = completion else { return fail() }
    let meta = contentContext.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
    let binary = meta?.opcode == .binary
    guard !closed, ready.count == 2, isComplete, !content.isEmpty, content.count <= Self.maxFrame,
      writing + content.count <= 32 << 20, binary ? content.first == 0 : meta?.opcode == .text else {
      return done(.posix(.EINVAL))
    }
    var bytes = Data([binary ? 1 : 0])
    withUnsafeBytes(of: UInt32(content.count).bigEndian) { bytes.append(contentsOf: $0) }
    bytes.append(content)
    let size = content.count
    writing += size
    streams[0].send(content: bytes, completion: .contentProcessed { [weak self] error in
      self?.writing -= size
      done(error)
    })
  }

  /// Don't let a fast bulk stream overtake the encrypted hello on the first.
  func enableBulk() {
    guard isQUIC, !bulk, !closed, ready.count == 2 else { return }
    bulk = true
    readHeader(1)
  }

  func receiveMessage(completion: @escaping Reader) {
    if let websocket { return websocket.receiveMessage(completion: completion) }
    guard !closed else { return completion(nil, nil, true, .posix(.ECONNRESET)) }
    reader = completion
    deliver()
  }

  // One read in flight or one completed frame per lane. Stopping reads while
  // the link drains a handoff leaves backpressure to QUIC's stream windows.
  private func deliver() {
    guard let reader, !buffered.isEmpty else { return }
    self.reader = nil
    let (lane, data, binary, end) = buffered.removeFirst()
    let context = NWConnection.ContentContext(identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: binary ? .binary : .text)])
    if !end { readHeader(lane) }
    reader(data, context, true, nil)
    if end { finishLane() }
  }

  // A FIN can accompany the last byte of a valid frame or precede the
  // other lane's final reply. Allow that reply to drain, but never wait
  // for this grace period after an actual connection failure.
  private func finishLane() {
    guard bulk, !ending else { return fail(.posix(.ECONNRESET)) }
    ending = true
    group?.queue?.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in
      self?.fail(.posix(.ECONNRESET))
    }
  }

  private func readHeader(_ lane: Int) {
    streams[lane].receive(minimumIncompleteLength: 5, maximumLength: 5) { [weak self] bytes, _, end, error in
      guard let self, !closed else { return }
      if error == nil, end, bytes?.isEmpty != false { return finishLane() }
      guard error == nil, !end, let bytes, bytes.count == 5, let kind = bytes.first,
        kind == 1 || kind == 0 && lane == 0 else { return fail(error ?? .posix(.EPROTO)) }
      let size = bytes.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
      guard (1...Self.maxFrame).contains(size) else { return fail() }
      readBody(lane, kind == 1, size)
    }
  }

  private func readBody(_ lane: Int, _ binary: Bool, _ remaining: Int) {
    // Never ask Network.framework to wait for a whole multi-MiB frame before
    // consuming bytes and returning stream credit.
    let chunk = min(remaining, 64 << 10)
    streams[lane].receive(minimumIncompleteLength: chunk, maximumLength: chunk) { [weak self] bytes, _, end, error in
      guard let self, !closed else { return }
      guard error == nil, let bytes, !bytes.isEmpty, !end || bytes.count == remaining else { return fail(error ?? .posix(.ECONNRESET)) }
      if bodies[lane].isEmpty { bodies[lane] = bytes } else { bodies[lane].append(bytes) }
      if bytes.count < remaining { return readBody(lane, binary, remaining - bytes.count) }
      guard !binary || bodies[lane].first == UInt8(lane) else { return fail() }
      buffered.append((lane, bodies[lane], binary, end))
      bodies[lane] = Data()
      deliver()
    }
  }
}
