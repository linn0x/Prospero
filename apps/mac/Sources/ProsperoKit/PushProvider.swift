#if os(macOS)
import CryptoKit
import Foundation

/// Only available over the authenticated connection to the local daemon.
public struct PushTargets: Decodable, Sendable {
  public struct Device: Decodable, Sendable {
    let token, key, keyId: String
    let sandbox: Bool
  }
  let items: [Device]
  let requestId, detail: String?
  public let stamp: Int64
  public var count: Int { items.count }
}

private func validPushID(_ id: String) -> Bool {
  (1...128).contains(id.utf8.count) && id.utf8.allSatisfy {
    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
  }
}

extension DaemonClient {
  public func pushTargets(for session: String) async throws -> PushTargets {
    guard let url = URL(string: endpoint.baseUrl), url.scheme == "http",
      url.host == "127.0.0.1" || url.host == "localhost",
      validPushID(session)
    else { throw URLError(.badURL) }
    return try await get("/v1/push/targets/\(session)", timeout: 4)
  }
}

/// One opt-in provider per Mac. The private signing key is read only when
/// needed and is never sent to the daemon or saved in preferences.
public actor PushProvider {
  private let path, keyID, team: String
  private var cached: (issued: Int64, value: String)?

  public init?(environment: [String: String]) {
    func valid(_ id: String) -> Bool {
      id.utf8.count == 10 && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) }
    }
    guard let file = environment["PROSPERO_APNS_KEY_FILE"], file.hasPrefix("/"), !file.utf8.contains(0),
      let kid = environment["PROSPERO_APNS_KEY_ID"], valid(kid),
      let issuer = environment["PROSPERO_APNS_TEAM_ID"], valid(issuer) else { return nil }
    path = file
    keyID = kid
    team = issuer
  }

  /// APNs expects an ES256 JWT with a raw P-256 signature, issued in seconds.
  private func authorization(_ now: Int64) throws -> String {
    if let cached, cached.issued <= now, now - cached.issued < 40 * 60 { return cached.value }
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else { throw CocoaError(.fileReadNoPermission) }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size <= 8192,
      let data = try file.read(upToCount: 8192), let pem = String(data: data, encoding: .utf8)
    else { throw CocoaError(.fileReadNoPermission) }
    let key = try P256.Signing.PrivateKey(pemRepresentation: pem)
    func encode(_ data: Data) -> String {
      data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    let header = encode(Data(#"{"alg":"ES256","kid":"\#(keyID)"}"#.utf8))
    let claims = encode(Data(#"{"iss":"\#(team)","iat":\#(now)}"#.utf8))
    let input = header + "." + claims
    let signature = try key.signature(for: Data(input.utf8))
    let value = "bearer " + input + "." + encode(signature.rawRepresentation)
    cached = (now, value)
    return value
  }

  public func requests(for session: Session, title: String, body: String, targets: PushTargets,
                       now: Date = Date()) throws -> [URLRequest] {
    let state = session.attention()
    guard state.notify, state.stamp == targets.stamp, state.stamp > 0, !targets.items.isEmpty else { return [] }
    let seconds = Int64(now.timeIntervalSince1970)
    var notice = PushNotice(sid: session.id, stamp: state.stamp, title: title, body: body, requestId: nil)
    // Never offer a decision for an unknown or truncated action. Other kinds
    // of waiting, including questions, only open the session.
    if state.waiting, session.kind == .structured, session.status == .waitingPermission || session.status == .waitingApproval,
       let id = targets.requestId, validPushID(id),
       let detail = targets.detail?.trimmingCharacters(in: .whitespacesAndNewlines),
       detail.count <= 320,
       ["Shell · ", "Read · ", "Edit · ", "Write · "].contains(where: { detail.hasPrefix($0) && detail.count > $0.count }) {
      let reason = body + " · " + detail
      let approval = PushNotice(sid: session.id, stamp: state.stamp, title: title, body: reason, requestId: id)
      if approval.body == reason, approval.actionable(now: seconds * 1000) { notice = approval }
    }
    var requests: [URLRequest] = []
    for device in targets.items {
      let token = device.token
      guard (64...400).contains(token.utf8.count), token.utf8.count.isMultiple(of: 2),
        token.allSatisfy({ $0.isASCII && $0.isHexDigit }), device.key.utf8.count == 44,
        device.keyId != "00000000-0000-0000-0000-000000000000", let key = Data(base64Encoded: device.key),
        let payload = try? notice.payload(key: key, keyId: device.keyId) else { continue }
      let host = device.sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com"
      guard let url = URL(string: "https://\(host)/3/device/\(token)") else { continue }
      var request = URLRequest(url: url, timeoutInterval: 10)
      request.httpMethod = "POST"
      request.httpBody = payload
      request.setValue(try authorization(seconds), forHTTPHeaderField: "Authorization")
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue("com.linn0x.prospero.remote", forHTTPHeaderField: "apns-topic")
      request.setValue("alert", forHTTPHeaderField: "apns-push-type")
      request.setValue("10", forHTTPHeaderField: "apns-priority")
      request.setValue(String(seconds + 300), forHTTPHeaderField: "apns-expiration")
      requests.append(request)
    }
    return requests
  }
}
#endif
