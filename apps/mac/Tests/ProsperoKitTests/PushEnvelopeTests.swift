import XCTest
@testable import ProsperoKit

final class PushEnvelopeTests: XCTestCase {
  func testOnlyGenericAlertLeavesMacAndAuthenticationPrecedesActions() throws {
    let key = Data(repeating: 42, count: 32), id = UUID().uuidString
    let notice = PushNotice(sid: "private-session", stamp: 1234567, title: "private-project", body: "private-action", requestId: "private-request")
    let bytes = try notice.payload(key: key, keyId: id)
    XCTAssertLessThanOrEqual(bytes.count, 4096)
    XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("private-"))
    let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    XCTAssertEqual(Set(json.keys), ["kid", "box", "aps"])
    let aps = try XCTUnwrap(json["aps"] as? [String: Any])
    XCTAssertNil(aps["category"])
    XCTAssertEqual(aps["mutable-content"] as? Int, 1)
    let box = try XCTUnwrap(json["box"] as? String)
    XCTAssertEqual(try PushNotice.open(box: box, key: key, keyId: id), notice)
    XCTAssertTrue(notice.actionable(now: notice.stamp + 1000))
    XCTAssertFalse(notice.actionable(now: notice.stamp + 600001))
    XCTAssertThrowsError(try PushNotice.open(box: box, key: key, keyId: UUID().uuidString))
    XCTAssertThrowsError(try PushNotice.open(box: box, key: Data(repeating: 1, count: 32), keyId: id))
    var changed = try XCTUnwrap(Data(base64Encoded: box))
    changed[changed.count - 1] ^= 1
    XCTAssertThrowsError(try PushNotice.open(box: changed.base64EncodedString(), key: key, keyId: id))
    XCTAssertThrowsError(try notice.payload(key: Data(), keyId: id))
    let large = PushNotice(sid: String(repeating: "x", count: 4096), stamp: 123, title: "", body: "", requestId: nil)
    XCTAssertThrowsError(try large.payload(key: key, keyId: id))
    XCTAssertFalse(large.actionable(now: 123))
  }
}
