import CryptoKit
import Foundation
import Security

/// Another computer that runs Prospero and was paired with this one. Whoever
/// has the token and keys can use that computer.
public struct RemoteHost: Codable, Equatable, Identifiable, Sendable {
  public struct Relay: Codable, Equatable, Sendable {
    public var url, routeId, deviceId, token: String
    public init(url: String, routeId: String, deviceId: String, token: String) { self.url = url; self.routeId = routeId; self.deviceId = deviceId; self.token = token }
  }
  public var id, name: String
  public var addrs: [String]
  public var port: UInt16
  public var relay: Relay?
  public var lastConnectedAt: Double?
  /// The address that worked last; it is tried first.
  public var lastGoodAddr: String?
  var token: String
  var daemonKey: Data
  /// How that computer recognises this one.
  var keys: NaClBox.Keys

  public enum BadCode: Error { case notACode, damaged, newer }

  /// From the text behind a pairing QR code.
  public init(code: String) throws {
    struct Code: Decodable {
      struct Relay: Decodable { var v: Int; var url, routeId, deviceId, token: String }
      var v: Int; var name: String; var addrs: [String]; var port: UInt16; var token: String; var pubKey: Data; var relay: Relay?
    }
    let text = code.trimmingCharacters(in: .whitespacesAndNewlines), prefix = "prospero://pair?d="
    guard text.hasPrefix(prefix), text.utf8.count <= 65536 else { throw BadCode.notACode }
    var base = text.dropFirst(prefix.count).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    base += String(repeating: "=", count: (4 - base.count % 4) % 4)
    guard let data = Data(base64Encoded: base), let found = try? JSONDecoder().decode(Code.self, from: data) else { throw BadCode.damaged }
    guard [5, 7].contains(found.v) else { throw BadCode.newer }
    guard found.pubKey.count == 32, found.token.count >= 16, !found.name.isEmpty, found.addrs.count <= 64, found.addrs.allSatisfy({ !$0.isEmpty }),
      found.port > 0, !found.addrs.isEmpty || found.relay != nil else { throw BadCode.damaged }
    if let relay = found.relay, relay.v != 1 || Self.relayAddress(relay.url) == nil { throw BadCode.damaged }
    id = Self.id(of: found.pubKey)
    name = found.name; addrs = found.addrs; port = found.port; token = found.token; daemonKey = found.pubKey
    relay = found.relay.map { Relay(url: $0.url, routeId: $0.routeId, deviceId: $0.deviceId, token: $0.token) }
    keys = NaClBox.keys()
  }

  /// A pairing made elsewhere, such as by the app this one replaces.
  public init(name: String, addrs: [String], port: UInt16, token: String, daemonKey: Data, publicKey: Data, secretKey: Data, relay: Relay?) {
    id = Self.id(of: daemonKey)
    self.name = name; self.addrs = addrs; self.port = port; self.token = token; self.daemonKey = daemonKey; self.relay = relay
    keys = NaClBox.Keys(publicKey: publicKey, secretKey: secretKey)
  }
  public var hasRelay: Bool { relay != nil }

  /// Pairing again keeps what the other computer knows this one by.
  public mutating func keep(_ old: RemoteHost) { keys = old.keys; lastConnectedAt = old.lastConnectedAt }

  static func id(of key: Data) -> String { String(key.base64EncodedString().prefix(16).filter { $0.isASCII && ($0.isLetter || $0.isNumber) }) }

  /// Only encrypted relays; plain ones are for tests on this computer.
  public static func relayAddress(_ text: String) -> URL? {
    guard var parts = URLComponents(string: text), text.count <= 2048, let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
      parts.scheme == "wss" || parts.scheme == "ws" && ["127.0.0.1", "localhost"].contains(host) else { return nil }
    var path = parts.path
    while path.hasSuffix("/") { path.removeLast() }
    parts.path = path.hasSuffix("/v1/client") ? path : path.hasSuffix("/v1") ? path + "/client" : "/v1/client"
    return parts.url
  }

  /// Every address of its own network, and its relay.
  var routes: [URL] {
    var seen = Set<String>()
    return ((lastGoodAddr.map { [$0] } ?? []) + addrs).filter { seen.insert($0).inserted }.compactMap { URL(string: "ws://\($0.contains(":") && !$0.hasPrefix("[") ? "[\($0)]" : $0):\(port)/ws") }
  }
}

/// Keeps the paired computers.
public protocol RemoteVault: Sendable {
  func read() throws -> Data?
  func write(_ data: Data) throws
}

public struct KeychainVault: RemoteVault {
  public struct Failure: LocalizedError { var status: OSStatus; public var errorDescription: String? { SecCopyErrorMessageString(status, nil) as String? } }
  private let service: String
  public init(service: String) { self.service = service }
  private var query: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "remote-computers"] }

  public func read() throws -> Data? {
    var found: CFTypeRef?
    let status = SecItemCopyMatching(query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &found)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw Failure(status: status) }
    return found as? Data
  }
  public func write(_ data: Data) throws {
    var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
    if status == errSecItemNotFound {
      var item = query.merging([kSecValueData: data, kSecAttrLabel: "Prospero remote computers"]) { $1 }
      // A phone's pairings stay on that phone and can be read while it is locked.
      #if os(iOS)
      item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      #endif
      status = SecItemAdd(item as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Failure(status: status) }
  }
}

/// For tests, which must not touch the user's keychain.
public struct FileVault: RemoteVault {
  private let file: URL
  public init(_ file: URL) { self.file = file }
  public func read() throws -> Data? { FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil }
  public func write(_ data: Data) throws { try data.write(to: file, options: .atomic); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
}

/// A place to look for folders: the home folder, or on Windows a drive.
public struct RemotePlace: Codable, Hashable, Sendable {
  /// "home", "computer" for the list of drives, or a drive such as "C:".
  public var root = "home"
  /// Below the root, with "/" between folders.
  public var path = ""
  public init(root: String = "home", path: String = "") { self.root = root; self.path = path }

  public var parent: RemotePlace? {
    if !path.isEmpty { return RemotePlace(root: root, path: path.split(separator: "/").dropLast().joined(separator: "/")) }
    return root.hasSuffix(":") ? RemotePlace(root: "computer") : nil
  }
  public func entering(_ name: String) -> RemotePlace {
    root == "computer" ? RemotePlace(root: String(name.prefix(2)).uppercased()) : RemotePlace(root: root, path: path.isEmpty ? name : path + "/" + name)
  }
}

public struct RemoteFolder: Equatable, Sendable {
  public var place: RemotePlace
  public var cwd: String
  public var folders: [String]
  /// It has drives to choose from.
  public var hasDrives: Bool
}

/// A folder of another computer, shown among the workspaces.
public struct RemoteWorkspace: Codable, Equatable, Identifiable, Sendable {
  public var id, host, name, cwd: String
  public init(host: String, cwd: String) {
    let cwd = Self.normal(cwd), unix = cwd.hasPrefix("/")
    self.host = host
    self.cwd = cwd
    id = Self.prefix + SHA256.hash(data: Data((host + "\0" + cwd).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    name = String((cwd.split { $0 == "/" || !unix && $0 == "\\" }.last.map(String.init) ?? cwd).prefix(80))
  }
  /// Its id stands in for a path wherever this Mac's workspaces have one.
  static let prefix = "remote:"
  public static func isRemote(_ workspace: String) -> Bool { workspace.hasPrefix(prefix) }

  /// The same folder is always written the same way.
  public static func normal(_ cwd: String) -> String {
    let windows = !cwd.hasPrefix("/")
    var text = windows ? cwd.replacingOccurrences(of: "/", with: "\\") : cwd
    if windows, let first = text.first, text.dropFirst().first == ":" { text = first.uppercased() + text.dropFirst() }
    while text.count > (windows ? 3 : 1), text.hasSuffix(windows ? "\\" : "/") { text.removeLast() }
    return text
  }
}

/// A terminal on another computer.
public struct RemoteSession: Decodable, Equatable, Sendable {
  public var id: String
  public var agent: AgentKind
  public var kind: Session.Kind
  public var title, cwd: String
  public var status: SessionStatus
  public var createdAt: Int64
  public var archived: Bool?
  public var isOpen: Bool { kind == .pty && archived != true && !["completed", "done", "died", "failed", "killed", "cancelled", "error"].contains(status.rawValue) }

  /// Its id in this Mac's tabs.
  public static func id(_ session: String, on host: String) -> String { prefix + host + "/" + session }
  public static func parse(_ id: String) -> (host: String, session: String)? {
    guard id.hasPrefix(prefix), let slash = id.firstIndex(of: "/") else { return nil }
    return (String(id[id.index(id.startIndex, offsetBy: prefix.count)..<slash]), String(id[id.index(after: slash)...]))
  }
  private static let prefix = "remote-session:"
}
