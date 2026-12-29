import XCTest
@testable import ProsperoKit

final class SessionAttentionTests: XCTestCase {
  func testMacAndPhoneRankTheSameTurn() throws {
    for (phase, receipt, visible, rank, unread) in [
      ("waiting", 1, false, 0, true), ("waiting", 3, false, 0, false),
      ("finished", 1, false, 1, true), ("working", 1, false, 2, false),
      ("finished", 3, false, 3, false), ("finished", 1, true, 3, false)
    ] {
      let json = #"{"id":"a","agent":"claude","kind":"pty","title":"t","workspace":"/w","cwd":"/w","lifecycle":"active","status":"running","agentState":"\#(phase)","agentStateAt":3,"createdAt":1,"updatedAt":90,"revision":7}"#
      let mac = try JSONDecoder().decode(Session.self, from: Data(json.utf8))
      let ios = try JSONDecoder().decode(WireSession.self, from: Data(json.utf8))
      let a = mac.attention(readAt: Int64(receipt), visible: visible)
      XCTAssertEqual(a, ios.attention(readAt: Int64(receipt), visible: visible))
      XCTAssertEqual(a.rank, rank)
      XCTAssertEqual(a.unread, unread)
      XCTAssertEqual(a.notify, unread)
    }
  }

  func testLegacyPendingArchiveAndPassiveShell() {
    func decide(_ status: SessionStatus, _ archived: Bool = false, pending: Int = 0) -> SessionAttention {
      .decide(status: status, kind: .pty, archived: archived, pending: pending, phase: nil, at: nil,
              busySince: nil, fallback: 42)
    }
    XCTAssertEqual(decide(.running).rank, 3)
    XCTAssertEqual(decide(.idle).rank, 3)
    XCTAssertTrue(decide(.running, pending: 2).waiting)
    XCTAssertEqual(decide(.waitingPermission), decide(.waitingApproval))
    XCTAssertFalse(decide(.waitingInput, true, pending: 1).notify)
    XCTAssertEqual(decide(.failed, true).rank, 3)
  }
}
