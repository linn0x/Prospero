import CryptoKit
import Foundation
#if !NOTIFICATION_SERVICE
import ProsperoKit
#endif

/// Shared with the service extension. Pairing tokens and login keys never
/// enter the app group. The filename is a random selector, never a host name.
struct PushKeys: Codable, Sendable {
  let id, host: String
  let key: Data
  private static let group = "group.com.linn0x.prospero.remote"

  private static func location(_ id: String) throws -> URL {
    guard UUID(uuidString: id) != nil, let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
      throw PushNotice.Failure.invalid
    }
    return base.appendingPathComponent("notice-\(id).json")
  }

  static func make(host: String) throws -> Self {
    let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    let keys = Self(id: UUID().uuidString, host: host, key: secret)
    var url = try location(keys.id)
    try JSONEncoder().encode(keys).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    var flags = URLResourceValues()
    flags.isExcludedFromBackup = true
    do { try url.setResourceValues(flags) }
    catch { try? FileManager.default.removeItem(at: url); throw error }
    return keys
  }

  static func remove(_ id: String) throws {
    let url = try location(id)
    if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
  }

  static func load(_ id: String) throws -> Self {
    let keys = try JSONDecoder().decode(Self.self, from: Data(contentsOf: location(id)))
    guard keys.id == id, keys.key.count == 32 else { throw PushNotice.Failure.invalid }
    return keys
  }

  static func open(_ info: [AnyHashable: Any]) -> (keys: Self, notice: PushNotice)? {
    guard let id = info["kid"] as? String, let box = info["box"] as? String, let keys = try? load(id),
          let notice = try? PushNotice.open(box: box, key: keys.key, keyId: id) else { return nil }
    return (keys, notice)
  }
}
