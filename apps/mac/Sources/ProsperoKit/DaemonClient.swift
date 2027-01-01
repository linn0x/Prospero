import Foundation

public struct DaemonError: Error, Equatable, LocalizedError, Sendable {
  public var status: Int
  public var code, message: String
  public var retryable: Bool
  public var errorDescription: String? { message }
  public init(status: Int, code: String, message: String, retryable: Bool) {
    self.status = status; self.code = code; self.message = message; self.retryable = retryable
  }
}

extension DaemonEndpoint {
  private struct File: Decodable { var apiVersion: Int; var pid: Int32; var baseUrl, token: String }

  /// Reads the running daemon's address. Refuses a file that another user could
  /// have written or replaced, since it holds the token.
  public static func read(home: URL) -> DaemonEndpoint? {
    let path = home.appendingPathComponent("daemon/connection.json").path
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
      info.st_uid == getuid(), info.st_nlink == 1, info.st_size <= 4096,
      let data = try? handle.readToEnd(), let file = try? JSONDecoder().decode(File.self, from: data),
      file.apiVersion == 1, file.pid > 0, kill(file.pid, 0) == 0,
      let url = URL(string: file.baseUrl), url.scheme == "http", url.host == "127.0.0.1" || url.host == "localhost",
      file.token.count == 64, file.token.allSatisfy(\.isHexDigit)
    else { return nil }
    return DaemonEndpoint(baseUrl: file.baseUrl, token: file.token, pid: file.pid)
  }
}

public struct DaemonClient: Sendable {
  public let endpoint: DaemonEndpoint

  /// Loopback only: never through a system proxy, a cache or a redirect.
  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.connectionProxyDictionary = [:]
    configuration.urlCache = nil
    configuration.httpShouldSetCookies = false
    configuration.httpMaximumConnectionsPerHost = 16
    return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
  }()

  private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
  }

  public init(_ endpoint: DaemonEndpoint) { self.endpoint = endpoint }

  func request(_ method: String, _ path: String, _ query: [String: String?] = [:], body: (any Encodable)? = nil, timeout: TimeInterval = 7) throws -> URLRequest {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
    let items = query.compactMap { key, value in value.map { "\(encode(key))=\(encode($0))" } }.sorted()
    guard let url = URL(string: endpoint.baseUrl + path + (items.isEmpty ? "" : "?" + items.joined(separator: "&")))
    else { throw URLError(.badURL) }
    var request = URLRequest(url: url, timeoutInterval: timeout)
    request.httpMethod = method
    request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
    if let body {
      request.httpBody = try JSONEncoder().encode(body)
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    return request
  }

  static func failure(_ status: Int, _ data: Data) -> DaemonError {
    struct Body: Decodable { var code, message: String; var retryable: Bool? }
    let body = try? JSONDecoder().decode(Body.self, from: data)
    return DaemonError(status: status, code: body?.code ?? "http_\(status)",
      message: body?.message ?? "The daemon answered with status \(status).", retryable: body?.retryable ?? false)
  }

  public func send(_ method: String, _ path: String, _ query: [String: String?] = [:], body: (any Encodable)? = nil, timeout: TimeInterval = 7) async throws -> Data {
    let (data, response) = try await Self.session.data(for: request(method, path, query, body: body, timeout: timeout))
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw Self.failure(status, data) }
    return data
  }

  public func get<Value: Decodable>(_ path: String, _ query: [String: String?] = [:], timeout: TimeInterval = 7) async throws -> Value {
    try JSONDecoder().decode(Value.self, from: await send("GET", path, query, timeout: timeout))
  }

  public func post<Value: Decodable>(_ path: String, _ body: any Encodable, method: String = "POST", timeout: TimeInterval = 7) async throws -> Value {
    try JSONDecoder().decode(Value.self, from: await send(method, path, body: body, timeout: timeout))
  }

  // MARK: Sessions

  public func health() async throws -> DaemonHealth { try await get("/v1/health") }
  public func counts() async throws -> SessionCounts { try await get("/v1/sessions/summary") }
  public func workspaceTabs() async throws -> WorkspaceTabsList { try await get("/v1/workspaces/tabs") }
  public func session(_ id: String) async throws -> Session { try await get("/v1/sessions/\(id)") }

  public func sessions(archived: Bool, workspace: String? = nil, text: String? = nil, cursor: String? = nil, limit: Int = 100) async throws -> SessionPage {
    try await get("/v1/sessions/sidebar", ["limit": String(limit), "cursor": cursor, "workspace": workspace, "text": text,
      "lifecycle": archived ? "archived" : "active"])
  }

  /// Every active session up to `limit`. The cursor is the oldest of all pages,
  /// so no change made while paging is missed.
  public func activeSessions(limit: Int = 500) async throws -> SessionPage {
    var result = try await sessions(archived: false)
    var seen = Set(result.items.map(\.id)), cursors = Set<String>()
    while let cursor = result.nextCursor, result.items.count < limit, cursors.insert(cursor).inserted {
      let page = try await sessions(archived: false, cursor: cursor, limit: min(100, limit - result.items.count))
      if page.items.isEmpty { break }
      result.items += page.items.filter { seen.insert($0.id).inserted }
      result.latestSeq = min(result.latestSeq, page.latestSeq)
      result.nextCursor = page.nextCursor
    }
    return result
  }

  public func workspaces() async throws -> WorkspacePage {
    var result: WorkspacePage = try await get("/v1/workspaces", ["limit": "100"])
    var cursors = Set<String>()
    while let cursor = result.nextCursor, cursors.insert(cursor).inserted {
      let page: WorkspacePage = try await get("/v1/workspaces", ["limit": "100", "cursor": cursor])
      result.items += page.items
      result.latestSeq = min(result.latestSeq, page.latestSeq)
      result.nextCursor = page.nextCursor
    }
    return result
  }

  public func lookup(_ ids: [String]) async throws -> SessionLookup {
    try await post("/v1/sessions/sidebar/lookup", ["ids": ids])
  }

  public func setTabs(workspace: String, open: [String], active: String?, split: String? = nil) async throws -> WorkspaceTabs {
    struct Body: Encodable { var workspace: String; var openSessionIds: [String]; var activeSessionId, splitSessionId: String? }
    return try await post("/v1/workspaces/tabs",
      Body(workspace: workspace, openSessionIds: Array(open.prefix(64)), activeSessionId: active, splitSessionId: split))
  }

  public func create(_ terminal: NewTerminal) async throws -> Session { try await post("/v1/terminals", terminal, timeout: 180) }
  public func create(_ agent: NewAgentSession) async throws -> Session { try await post("/v1/agent-sessions", agent, timeout: 180) }

  /// A new chat that starts with everything said so far.
  public func fork(_ id: String) async throws -> Session { try await post("/v1/agent-sessions/\(id)/fork", [String: String](), timeout: 180) }

  public func input(_ id: String, _ bytes: Data) async throws {
    struct Done: Decodable {}
    let _: Done = try await post("/v1/terminals/\(id)/input", ["dataB64": bytes.base64EncodedString()])
  }
  public func interrupt(_ id: String) async throws {
    struct Done: Decodable {}
    let _: Done = try await post("/v1/agent-sessions/\(id)/interrupt", [String: String]())
  }

  public func rename(_ id: String, to title: String) async throws -> Session {
    struct Body: Encodable { var title: String; var revision: Int64 }
    return try await post("/v1/sessions/\(id)", Body(title: title, revision: session(id).revision), method: "PATCH")
  }

  public func archive(_ id: String, nativeId: String? = nil) async throws -> Session {
    try await post("/v1/sessions/\(id)/archive", nativeId.map { ["nativeId": $0] } ?? [:], timeout: 180)
  }

  public func resume(_ id: String, nativeId: String? = nil) async throws -> Session {
    try await post("/v1/sessions/\(id)/resume", nativeId.map { ["nativeId": $0] } ?? [:], timeout: 180)
  }

  // MARK: Events

  public enum Event: Equatable, Sendable { case change(ChangeEvent), resync, live(LiveText) }
  /// More text of an entry, ahead of the store: what follows its first `offset` bytes.
  public struct LiveText: Decodable, Equatable, Sendable {
    public var id: String
    public var offset: Int
    public var text: String
    public init(id: String, offset: Int, text: String) { self.id = id; self.offset = offset; self.text = text }
  }

  /// Changes after `sequence`, until the daemon closes the stream. With `live`,
  /// the text of a session's entries also comes as it arrives, before it is
  /// stored; the daemon then stores it less often.
  public func events(scope: String, after sequence: Int64, live: Bool = false) -> AsyncThrowingStream<Event, Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          var request = try request("GET", "/v1/events/stream", ["scope": scope, "afterSeq": String(sequence)], timeout: 86_400 * 365)
          request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
          // A header, not a query item: a daemon that does not know it ignores it.
          if live { request.setValue("1", forHTTPHeaderField: "prospero-live") }
          let (bytes, response) = try await Self.session.bytes(for: request)
          let status = (response as? HTTPURLResponse)?.statusCode ?? 0
          guard status == 200 else { throw Self.failure(status, Data()) }
          var parser = EventStreamParser()
          for try await byte in bytes {
            guard let frame = try parser.push(byte) else { continue }
            switch frame.event {
            case "change": continuation.yield(.change(try JSONDecoder().decode(ChangeEvent.self, from: frame.data)))
            case "live": continuation.yield(.live(try JSONDecoder().decode(LiveText.self, from: frame.data)))
            case "resync": continuation.yield(.resync)
            case "failure": throw URLError(.badServerResponse)
            default: break
            }
          }
          continuation.finish()
        } catch { continuation.finish(throwing: error) }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}

/// Server-sent events. `URLSession.AsyncBytes.lines` drops blank lines, which
/// are what ends an event, so the bytes are split here.
struct EventStreamParser {
  struct Frame: Equatable { var event: String; var data: Data }
  private var line = Data()
  private var event = "message"
  private var data = Data()
  private var hasData = false

  mutating func push(_ byte: UInt8) throws -> Frame? {
    guard byte == UInt8(ascii: "\n") else {
      line.append(byte)
      if line.count > 2 << 20 { throw URLError(.dataLengthExceedsMaximum) }
      return nil
    }
    defer { line.removeAll(keepingCapacity: true) }
    if line.last == UInt8(ascii: "\r") { line.removeLast() }
    if line.isEmpty {
      defer { event = "message"; data = Data(); hasData = false }
      return hasData ? Frame(event: event, data: data) : nil
    }
    if let value = field("event:") { event = String(decoding: value, as: UTF8.self) }
    if let value = field("data:") {
      if hasData { data.append(UInt8(ascii: "\n")) }
      data.append(value)
      hasData = true
      if data.count > 2 << 20 { throw URLError(.dataLengthExceedsMaximum) }
    }
    return nil
  }

  private func field(_ name: String) -> Data? {
    guard line.starts(with: Data(name.utf8)) else { return nil }
    let value = line.dropFirst(name.utf8.count)
    return Data(value.first == UInt8(ascii: " ") ? value.dropFirst() : value)
  }
}
