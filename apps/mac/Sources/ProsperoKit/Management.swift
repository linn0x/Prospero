import Foundation

/// A phone or computer that may use this Mac's daemon.
public struct Device: Decodable, Identifiable, Hashable, Sendable {
  public var id, name: String
  public var allowShell, allowOrchestration, bound, relayReady: Bool
  public var lastSeenAt: Int64?
}

public struct Relay: Decodable, Equatable, Sendable {
  public struct Runtime: Decodable, Equatable, Sendable {
    public var enabled: Bool
    public var state: String
    public var url, lastError: String?
  }
  public var configuredUrl, effectiveUrl: String?
  public var rePairRequired: Bool
  public var runtime: Runtime

  /// An address the relay accepts: wss, and nothing secret in it. Empty means the default one.
  public static func accepts(_ address: String) -> Bool {
    let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return true }
    guard text.count <= 2000, let url = URLComponents(string: text), url.scheme?.lowercased() == "wss", url.host?.isEmpty == false else { return false }
    return url.user == nil && url.password == nil && url.query == nil && url.fragment == nil
  }
}

public struct Skill: Decodable, Hashable, Sendable {
  public var name, description, path, scope: String
  public func matches(_ query: String) -> Bool {
    query.isEmpty || [name, description, path, scope].contains { $0.localizedCaseInsensitiveContains(query) }
  }
}

public enum Pairing {
  /// The daemon refuses anything else.
  public static func accepts(name: String) -> Bool {
    let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return !text.isEmpty && text.count <= 80 && !text.unicodeScalars.contains { $0.properties.generalCategory == .control }
  }
}

extension DaemonClient {
  public func devices() async throws -> [Device] {
    struct List: Decodable { var items: [Device] }
    let list: List = try await get("/v1/devices")
    return list.items
  }
  public func revoke(device id: String) async throws { _ = try await send("DELETE", "/v1/devices/\(id)") }
  /// The answer holds the new device's password; it is shown once and never kept.
  public func pair(name: String, shell: Bool, orchestration: Bool) async throws -> String {
    struct Body: Encodable { var name: String; var allowShell, allowOrchestration: Bool }
    struct Created: Decodable { var uri: String }
    let created: Created = try await post("/v1/pairings", Body(name: name.trimmingCharacters(in: .whitespacesAndNewlines), allowShell: shell, allowOrchestration: shell && orchestration), timeout: 15)
    return created.uri
  }

  public func relay() async throws -> Relay { try await get("/v1/relay") }
  public func setRelay(enabled: Bool? = nil, url: String? = nil, rotateKey: Bool = false) async throws -> Relay {
    struct Body: Encodable { var enabled: Bool?; var url: String?; var rotateKey: Bool }
    return try await post("/v1/relay", Body(enabled: enabled, url: url, rotateKey: rotateKey), method: "PATCH", timeout: 15)
  }

  public func skills(in folder: String) async throws -> [Skill] {
    struct List: Decodable { var items: [Skill] }
    let list: List = try await get("/v1/skills", ["cwd": folder], timeout: 30)
    return list.items
  }
}

/// What a program printed, made safe to show and copy.
public enum LogText {
  private static let secrets: [(NSRegularExpression, String)] = [
    (#"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]{8,}"#, "$1•••"),
    (#"prospero://pair\?d=[A-Za-z0-9_=-]+"#, "prospero://pair?d=•••"),
    (#"\b(?:sk|pk|rk|ghp|gho|xox[abp])[-_][A-Za-z0-9_-]{12,}"#, "•••"),
    (#"(?i)("?(?:token|secret|password|api[-_]?key|authorization)"?\s*[:=]\s*"?)[^\s",}]{6,}"#, "$1•••"),
    (#"\b[0-9a-fA-F]{64}\b"#, "•••"),
    ("\u{1B}\\[[0-9;?]*[ -/]*[@-~]", ""),
  ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

  public static func clean(_ text: String, lines: Int = 500) -> String {
    var last = text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines + 1).joined(separator: "\n")
    for (pattern, plain) in secrets { last = pattern.stringByReplacingMatches(in: last, range: NSRange(last.startIndex..., in: last), withTemplate: plain) }
    return String(last.suffix(500_000)).trimmingCharacters(in: .newlines)
  }
}
