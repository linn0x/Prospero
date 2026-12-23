import Foundation
import Network

/// The local HTTP server through which `prospero browser` and the browser MCP
/// server reach this app. Its address and token are in a private file in the
/// daemon's folder; the daemon's `browser_bridge.rs` is the other side.
public final class BrowserBridge: Sendable {
  public struct Reply: Sendable {
    public var status: Int, body: Data
    public init(status: Int, body: Data) { self.status = status; self.body = body }
    static func error(_ status: Int, _ text: String) -> Reply {
      Reply(status: status, body: (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": text])) ?? Data())
    }
  }
  /// Gets the method, path and body. It is cancelled when the client goes away.
  public typealias Handler = @Sendable (String, String, Data) async -> Reply

  static let bodyLimit = 256 * 1024, headLimit = 16 * 1024
  private let listener: NWListener
  private let queue = DispatchQueue(label: "prospero.browser-bridge")
  private let token: String
  private let file: URL
  private let handler: Handler

  public init(folder: URL, handler: @escaping Handler) throws {
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw BrowserError("No random token") }
    token = bytes.map { String(format: "%02x", $0) }.joined()
    file = folder.appendingPathComponent("browser-bridge.json")
    self.handler = handler
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    listener = try NWListener(using: parameters)
  }

  public func start() {
    listener.stateUpdateHandler = { [weak self] in if case .ready = $0 { self?.announce() } }
    listener.newConnectionHandler = { [weak self] connection in
      guard let self else { return connection.cancel() }
      connection.start(queue: self.queue)
      self.receive(connection, Data())
    }
    listener.start(queue: queue)
  }

  public func stop() {
    listener.cancel()
    if owner() == getpid() { try? FileManager.default.removeItem(at: file) }
  }

  private func owner() -> pid_t? {
    (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.flatMap { $0["pid"] as? Int }.map(pid_t.init)
  }

  private func announce() {
    guard let port = listener.port?.rawValue else { return }
    // Another running app on this data keeps its browser.
    if let owner = owner(), owner != getpid(), kill(owner, 0) == 0 || errno == EPERM { return }
    let object: [String: Any] = ["version": 1, "baseUrl": "http://127.0.0.1:\(port)", "token": token, "pid": Int(getpid())]
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .withoutEscapingSlashes]) else { return }
    let folder = file.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let next = folder.appendingPathComponent(".browser-bridge.json.\(getpid())")
    guard FileManager.default.createFile(atPath: next.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
    if rename(next.path, file.path) != 0 { try? FileManager.default.removeItem(at: next) }
  }

  private func receive(_ connection: NWConnection, _ buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
      guard let self, let data, error == nil else { return connection.cancel() }
      let all = buffer + data
      switch self.parse(all) {
      case .more: if done { connection.cancel() } else { self.receive(connection, all) }
      case .reply(let reply): self.send(reply, connection)
      case .request(let method, let path, let body):
        let work = Task { [handler] in
          let reply = await handler(method, path, body)
          if !Task.isCancelled { self.send(reply, connection) }
        }
        // Nothing more is expected, so this only ends when the client leaves.
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in work.cancel(); connection.cancel() }
      }
    }
  }

  enum Parsed { case more, reply(Reply), request(String, String, Data) }

  func parse(_ data: Data) -> Parsed {
    guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
      return data.count > Self.headLimit ? .reply(.error(431, "Request headers too large")) : .more
    }
    let lines = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
    let first = lines[0].split(separator: " ")
    guard first.count == 3 else { return .reply(.error(400, "Bad request")) }
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    guard Self.same(headers["authorization"] ?? "", "Bearer " + token) else { return .reply(.error(401, "Unauthorized")) }
    guard headers["transfer-encoding"] == nil else { return .reply(.error(411, "Content-Length required")) }
    let length = Int(headers["content-length"] ?? "0") ?? -1
    guard length >= 0 else { return .reply(.error(400, "Bad request")) }
    guard length <= Self.bodyLimit else { return .reply(.error(413, "Request body too large")) }
    let body = data[end.upperBound...]
    if body.count < length { return .more }
    return .request(String(first[0]), String(first[1].prefix { $0 != "?" }), Data(body.prefix(length)))
  }

  /// Takes the same time wherever the texts differ.
  private static func same(_ a: String, _ b: String) -> Bool {
    let a = Array(a.utf8), b = Array(b.utf8)
    return a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
  }

  private func send(_ reply: Reply, _ connection: NWConnection) {
    let head = "HTTP/1.1 \(reply.status) \(reply.status == 200 ? "OK" : "Error")\r\ncontent-type: application/json; charset=utf-8\r\ncache-control: no-store\r\ncontent-length: \(reply.body.count)\r\nconnection: close\r\n\r\n"
    connection.send(content: Data(head.utf8) + reply.body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
  }
}
