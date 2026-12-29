import CryptoKit
import Foundation
import Observation
import Network
import Security

/// A computer this phone was paired with.
public struct PairedComputer: Codable, Identifiable, Equatable, Sendable {
  public var host: RemoteHost
  public var way = RemoteLink.Options.Way.auto
  public var pairedAt: Double
  public var id: String { host.id }
  func requiresReconnect(from old: Self) -> Bool {
    way != old.way || host.addrs != old.host.addrs || host.port != old.host.port || host.relay != old.host.relay
      || host.token != old.host.token || host.keys != old.host.keys || host.daemonKey != old.host.daemonKey
  }
  public init(host: RemoteHost, way: RemoteLink.Options.Way = .auto, pairedAt: Double = Date().timeIntervalSince1970) { self.host = host; self.way = way; self.pairedAt = pairedAt }
}

public enum PairingProblem: Error, Equatable, Sendable {
  /// A code without a relay would take the relay away from a computer that has no other way.
  case wouldLoseRelay
  case badAddress
}

/// The paired computers, kept where only this app can read them.
@MainActor @Observable public final class Computers {
  public private(set) var list: [PairedComputer] = []
  private let vault: any RemoteVault
  public private(set) var loadError: (any Error)?

  public init(vault: any RemoteVault) {
    self.vault = vault
    reload()
  }

  public func reload() {
    do {
      list = try vault.read().map { try JSONDecoder().decode([PairedComputer].self, from: $0) } ?? []
      loadError = nil
    } catch { loadError = error }
  }

  // A locked vault is not an empty one. Publish a change only after it is durable.
  private func save(_ next: [PairedComputer]) throws {
    if let loadError { throw loadError }
    try vault.write(JSONEncoder().encode(next))
    list = next
  }

  /// Pairing again with the same computer replaces what was known of it.
  @discardableResult public func pair(code: String, address: String? = nil) throws -> PairedComputer {
    var host = try RemoteHost(code: code)
    if let address, !address.trimmingCharacters(in: .whitespaces).isEmpty {
      guard let (name, port) = Self.address(address) else { throw PairingProblem.badAddress }
      host.addrs = [name]
      if let port { host.port = port }
    }
    return try add(host)
  }

  @discardableResult public func add(_ host: RemoteHost, way: RemoteLink.Options.Way? = nil) throws -> PairedComputer {
    var host = host, next = PairedComputer(host: host), updated = list
    if let index = list.firstIndex(where: { $0.id == host.id }) {
      let old = list[index]
      if !host.hasRelay, old.host.hasRelay, old.host.addrs.isEmpty { throw PairingProblem.wouldLoseRelay }
      host.keep(old.host)
      next = PairedComputer(host: host, way: way ?? (host.hasRelay ? old.way : .direct))
      if host.addrs.isEmpty, host.hasRelay, next.way == .direct { next.way = .auto }
      updated[index] = next
    } else {
      next.way = way ?? (host.hasRelay ? .auto : .direct)
      updated.append(next)
    }
    try save(updated)
    return next
  }

  public func remove(_ id: String) throws { try save(list.filter { $0.id != id }) }

  public func change(_ id: String, _ change: (inout PairedComputer) -> Void) throws {
    guard let index = list.firstIndex(where: { $0.id == id }) else { return }
    var updated = list
    change(&updated[index])
    try save(updated)
  }

  /// "192.168.1.5", "192.168.1.5:4343", "[fd00::1]:4343" or a name.
  public nonisolated static func address(_ text: String) -> (String, UInt16?)? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.count <= 255, !text.contains(where: { $0.isWhitespace || "/?#@".contains($0) }) else { return nil }
    if text.hasPrefix("["), let end = text.firstIndex(of: "]") {
      let name = String(text[text.index(after: text.startIndex)..<end]), rest = text[text.index(after: end)...]
      guard IPv6Address(name) != nil else { return nil }
      if rest.isEmpty { return (name, nil) }
      guard rest.hasPrefix(":"), let port = UInt16(rest.dropFirst()), port > 0 else { return nil }
      return (name, port)
    }
    guard !text.contains("["), !text.contains("]") else { return nil }
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    if parts.count == 2 {
      guard let port = UInt16(parts[1]), port > 0, !parts[0].isEmpty else { return nil }
      return (String(parts[0]), port)
    }
    if parts.count > 2, IPv6Address(text) == nil { return nil }
    return (text, nil)
  }

  // MARK: What the app before this one kept

  /// The pairings of the React Native app: the list in its AsyncStorage folder
  /// and the secrets in the Keychain, as expo-secure-store named them.
  public struct Legacy: Sendable {
    private struct Saved: Decodable {
      struct Relay: Decodable { var url, routeId, deviceId: String; var token: String? }
      var id, name: String
      var addrs: [String]
      var port: UInt16
      var daemonPub: String
      var pairedAt: Double?
      var connectionMode, lastGoodAddr, token, relayToken: String?
      var relay: Relay?
    }
    private struct Keys: Decodable { var publicKey, secretKey: String }
    public nonisolated static let service = "com.linn0x.prospero.remote.credentials"

    /// `folder` is RCTAsyncLocalStorage_V1; `secret` reads one value of the Keychain.
    public nonisolated static func read(folder: URL, secret: (String) -> String?) -> [PairedComputer] {
      func stored(_ key: String) -> Data? {
        guard let manifest = try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as? [String: Any], let value = manifest[key] else { return nil }
        if let text = value as? String { return Data(text.utf8) }
        // A long value has a file of its own, named by the MD5 of its key.
        let name = Insecure.MD5.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return try? Data(contentsOf: folder.appendingPathComponent(name))
      }
      guard let data = stored("prospero.hosts.v1"), let hosts = try? JSONDecoder().decode(Readable<Saved>.self, from: data).items, !hosts.isEmpty else { return [] }
      let text = secret("prospero.deviceKeys.v2").map { Data($0.utf8) } ?? stored("prospero.deviceKeys.v1")
      guard let text, let keys = try? JSONDecoder().decode(Keys.self, from: text), let open = Data(base64Encoded: keys.publicKey), let closed = Data(base64Encoded: keys.secretKey),
        open.count == 32, closed.count == 32 else { return [] }
      return hosts.compactMap { saved in
        guard let token = secret("prospero.hostToken.v1." + saved.id) ?? saved.token, let daemon = Data(base64Encoded: saved.daemonPub), daemon.count == 32 else { return nil }
        var relay: RemoteHost.Relay?
        if let route = saved.relay, let ticket = secret("prospero.relayToken.v1." + saved.id) ?? saved.relayToken ?? route.token {
          relay = .init(url: route.url, routeId: route.routeId, deviceId: route.deviceId, token: ticket)
        }
        guard !saved.addrs.isEmpty || relay != nil else { return nil }
        var host = RemoteHost(name: saved.name, addrs: saved.addrs, port: saved.port, token: token, daemonKey: daemon, publicKey: open, secretKey: closed, relay: relay)
        host.lastGoodAddr = saved.lastGoodAddr
        let way = saved.connectionMode.flatMap(RemoteLink.Options.Way.init) ?? (relay == nil ? .direct : .auto)
        return PairedComputer(host: host, way: relay == nil ? .direct : way, pairedAt: (saved.pairedAt ?? 0) / 1000)
      }
    }

    /// One value expo-secure-store wrote.
    public nonisolated static func keychain(_ key: String) -> String? {
      for name in [service + ":no-auth", service] {
        var found: CFTypeRef?
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: name, kSecAttrAccount: Data(key.utf8), kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        if SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data { return String(data: data, encoding: .utf8) }
      }
      return nil
    }
  }

  /// Takes over what the old app kept, once. Returns how many computers came.
  @discardableResult public func adopt(_ found: [PairedComputer]) throws -> Int {
    var updated = list
    for computer in found where !updated.contains(where: { $0.id == computer.id }) { updated.append(computer) }
    let count = updated.count - list.count
    if count > 0 { try save(updated) }
    return count
  }
}
