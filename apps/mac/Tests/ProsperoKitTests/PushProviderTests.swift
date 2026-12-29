#if os(macOS)
import CryptoKit
import XCTest
@testable import ProsperoKit

final class PushProviderTests: XCTestCase {
  func testBuildsSealedRequestsAndRefreshesAuthorizationOffline() async throws {
    XCTAssertNil(PushProvider(environment: [:]))
    XCTAssertNil(PushProvider(environment: ["PROSPERO_APNS_KEY_ID": "FAKEKEY001"]))
    let signing = P256.Signing.PrivateKey()
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".p8")
    XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data(signing.pemRepresentation.utf8), attributes: [.posixPermissions: 0o600]))
    defer { try? FileManager.default.removeItem(at: file) }
    let provider = try XCTUnwrap(PushProvider(environment: [
      "PROSPERO_APNS_KEY_FILE": file.path, "PROSPERO_APNS_TEAM_ID": "FAKETEAM01", "PROSPERO_APNS_KEY_ID": "FAKEKEY001"
    ]))
    var session = try JSONDecoder().decode(Session.self, from: Data(#"{"id":"private-sid","kind":"structured","agent":"claude","title":"private-title","workspace":"/w","lifecycle":"active","status":"waiting_permission","agentStateAt":1000000,"createdAt":1,"updatedAt":1,"revision":1}"#.utf8))
    let key = Data(repeating: 3, count: 32), id = UUID().uuidString
    let device = PushTargets.Device(token: String(repeating: "af", count: 32), key: key.base64EncodedString(), keyId: id, sandbox: true)
    let production = PushTargets.Device(token: String(repeating: "bc", count: 32), key: key.base64EncodedString(), keyId: id, sandbox: false)
    let invalid = PushTargets.Device(token: "not a device", key: device.key, keyId: id, sandbox: false)
    func requests(_ detail: String?, at: Double = 1000, stamp: Int64 = 1000000) async throws -> [URLRequest] {
      let targets = PushTargets(items: [device, invalid, production], requestId: "private-id", detail: detail, stamp: stamp)
      return try await provider.requests(for: session, title: session.title, body: "private-fallback", targets: targets, now: Date(timeIntervalSince1970: at))
    }
    func notice(_ request: URLRequest) throws -> PushNotice {
      let data = try XCTUnwrap(request.httpBody)
      XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-"))
      let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
      return try PushNotice.open(box: XCTUnwrap(json["box"] as? String), key: key, keyId: id)
    }
    let mismatch = try await requests("Read · private-document.md", stamp: 999999)
    XCTAssertTrue(mismatch.isEmpty)
    let batch = try await requests("Read · private-document.md")
    XCTAssertEqual(batch.map { $0.url?.host }, ["api.sandbox.push.apple.com", "api.push.apple.com"])
    let first = try XCTUnwrap(batch.first)
    XCTAssertEqual(first.httpMethod, "POST")
    XCTAssertEqual(first.value(forHTTPHeaderField: "apns-topic"), "com.linn0x.prospero.remote")
    XCTAssertEqual(first.value(forHTTPHeaderField: "apns-expiration"), "1300")
    XCTAssertEqual(first.value(forHTTPHeaderField: "apns-push-type"), "alert")
    XCTAssertEqual(try notice(first).requestId, "private-id")
    XCTAssertEqual(try notice(first).body, "private-fallback · Read · private-document.md")
    func authorization(_ request: URLRequest) throws -> String {
      try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
    }
    let jwt = try authorization(first)
    let parts = jwt.dropFirst("bearer ".count).split(separator: ".")
    XCTAssertEqual(parts.count, 3)
    let signature = try XCTUnwrap(parts.last).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    let bytes = try XCTUnwrap(Data(base64Encoded: signature + "=="))
    let signatureValue = try P256.Signing.ECDSASignature(rawRepresentation: bytes)
    XCTAssertTrue(signing.publicKey.isValidSignature(signatureValue, for: Data(parts.prefix(2).joined(separator: ".").utf8)))
    let cached = try await requests("Read · private-document.md", at: 3399)
    XCTAssertEqual(try authorization(XCTUnwrap(cached.first)), jwt)
    XCTAssertNil(try notice(XCTUnwrap(cached.first)).requestId, "expired")
    let refreshed = try await requests("Read · private-document.md", at: 3400)
    XCTAssertNotEqual(try authorization(XCTUnwrap(refreshed.first)), jwt)
    for detail in [nil, " ", "Tool", "Shell", "Tool · unknown", "Shell · " + String(repeating: "x", count: 320)] {
      let response = try await requests(detail)
      XCTAssertNil(try notice(XCTUnwrap(response.first)).requestId)
    }
    session.status = .waitingInput
    let question = try await requests("Read · private-document.md")
    XCTAssertNil(try notice(XCTUnwrap(question.first)).requestId)

    // Once the token expires, a key made readable by others must not be used.
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    do {
      _ = try await requests(nil, at: 6000)
      XCTFail("accepted a public provider key file")
    } catch {
      XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoPermission)
    }
  }
}
#endif
