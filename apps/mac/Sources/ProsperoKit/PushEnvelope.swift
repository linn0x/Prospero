import CryptoKit
import Foundation

/// The only visible fields on the delivery path are a random key selector,
/// routing metadata and a constant fallback. The action lives inside the box.
public struct PushNotice: Codable, Equatable, Sendable {
  public let sid: String
  public let stamp: Int64
  public let title, body: String
  public let requestId: String?

  public init(sid: String, stamp: Int64, title: String, body: String, requestId: String?) {
    self.sid = sid
    self.stamp = stamp
    self.title = String(title.prefix(96))
    self.body = String(body.prefix(320))
    self.requestId = requestId
  }

  public enum Failure: Error { case invalid, tooLarge }
  public static let category = "prospero.permission.v1"
  public static let allow = "prospero.once", deny = "prospero.reject"

  private static func context(_ id: String) throws -> Data {
    guard UUID(uuidString: id) != nil else { throw Failure.invalid }
    return Data("prospero.push.v1/\(id)".utf8)
  }

  public func payload(key: Data, keyId: String) throws -> Data {
    guard key.count == 32 else { throw Failure.invalid }
    let sealed = try AES.GCM.seal(JSONEncoder().encode(self), using: SymmetricKey(data: key),
                                  authenticating: Self.context(keyId))
    guard let combined = sealed.combined else { throw Failure.invalid }
    let aps: [String: Any] = ["alert": ["title": "Prospero", "body": "有新的会话动态"], "mutable-content": 1, "sound": "default"]
    let data = try JSONSerialization.data(withJSONObject: ["aps": aps, "kid": keyId, "box": combined.base64EncodedString()])
    guard data.count <= 4096 else { throw Failure.tooLarge }
    return data
  }

  public static func open(box: String, key: Data, keyId: String) throws -> Self {
    guard key.count == 32, box.utf8.count <= 4096, let bytes = Data(base64Encoded: box) else { throw Failure.invalid }
    let data = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: SymmetricKey(data: key),
                                authenticating: context(keyId))
    let notice = try JSONDecoder().decode(Self.self, from: data)
    guard notice.stamp > 0, !notice.sid.isEmpty, notice.requestId?.isEmpty != true else { throw Failure.invalid }
    return notice
  }

  public func actionable(now: Int64) -> Bool {
    requestId != nil && stamp > 0 && stamp <= now + 30_000 && stamp >= now - 600_000
  }
}
