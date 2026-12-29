import XCTest
@testable import ProsperoKit

final class WorkbenchTests: XCTestCase {
  func testVisits() {
    var visits = Visits()
    for id in ["a", "b", "b", "c"] { visits.visit(id) }
    XCTAssertEqual(visits.current, "c")
    XCTAssertNil(visits.peek(0, where: { _ in true }))
    let all: (String) -> Bool = { _ in true }
    XCTAssertEqual(visits.go(-1, where: { $0 != "b" }), "a", "a closed session is skipped")
    XCTAssertNil(visits.go(-1, where: all))
    XCTAssertEqual(visits.go(1, where: all), "b")
    visits.visit("b")
    XCTAssertEqual(visits.peek(1, where: all), "c", "arriving by Back does not drop what is ahead")
    visits.visit("d")
    XCTAssertNil(visits.peek(1, where: all), "a new visit does")
    for n in 0..<500 { visits.visit("n\(n)") }
    XCTAssertEqual(visits.peek(-1, where: all), "n498")
  }

  private func session(_ id: String, _ status: String, _ more: String = "") throws -> Session {
    try JSONDecoder().decode(Session.self, from: Data(#"{"id":"\#(id)","agent":"claude","kind":"pty","title":"t","workspace":"/w","lifecycle":"active","status":"\#(status)","createdAt":1,"updatedAt":1,"revision":1\#(more)}"#.utf8))
  }

  func testAttentionIsReportedOnce() throws {
    var tracker = AttentionTracker()
    XCTAssertTrue(tracker.update([try session("a", "waiting_input")]).began.isEmpty, "old news on launch")
    var change = tracker.update([try session("a", "waiting_input"), try session("b", "waiting_permission")])
    XCTAssertEqual(change.began.map(\.id), ["b"])
    change = tracker.update([try session("a", "running"), try session("b", "waiting_permission")])
    XCTAssertEqual(change.began.map(\.id), [])
    XCTAssertEqual(change.ended, ["a"])
    XCTAssertEqual(tracker.update([try session("a", "waiting_input")]).began.map(\.id), ["a"], "asking again is news")
  }

  func testFirstNotificationAfterAnEmptyInitialSync() throws {
    var tracker = AttentionTracker()
    XCTAssertTrue(tracker.update([Session]()).began.isEmpty)
    let finished = try session("first", "completed")
    XCTAssertEqual(tracker.update([finished]).began, [finished])
    XCTAssertTrue(tracker.update([finished]).began.isEmpty)
    XCTAssertEqual(tracker.update([finished], visible: ["first"]).ended, ["first"])
  }

  func testAttentionTracksReadAndVisibleTurns() throws {
    var tracker = AttentionTracker()
    let waiting = try session("a", "waiting_input", #","agentStateAt":4"#)
    var done = try session("a", "running", #","agentState":"finished","agentStateAt":5"#)
    XCTAssertTrue(tracker.update([waiting]).began.isEmpty)
    XCTAssertEqual(tracker.update([done], readAt: ["a": 4]).began, [done])
    XCTAssertEqual(tracker.update([done], readAt: ["a": 5]).ended, ["a"])
    XCTAssertTrue(tracker.update([done]).began.isEmpty, "mark unread is not another completion")
    done.agentStateAt = 6
    XCTAssertTrue(tracker.update([done], visible: ["a"]).began.isEmpty)
    XCTAssertTrue(tracker.update([done]).began.isEmpty, "leaving a visible session is not news")
    done.agentStateAt = 7
    XCTAssertEqual(tracker.update([done]).began, [done])
    done.title = "renamed"
    done.updatedAt = 8
    XCTAssertTrue(tracker.update([done]).began.isEmpty)
  }

  func testLegacyUnreadMigrationRunsOnlyOnce() throws {
    var values = Preferences.Values()
    values.unreadSessions = ["a"]
    let old = try session("a", "completed"), read = try session("b", "completed")
    values.importSessionReads([old, read, try session("c", "waiting_input")])
    XCTAssertEqual(values.sessionReadAt, ["b": read.attention().stamp])
    XCTAssertTrue(old.attention(readAt: values.sessionReadAt["a"]).unread)
    var saved = try JSONDecoder().decode(Preferences.Values.self, from: JSONEncoder().encode(values))
    saved.importSessionReads([old, try session("d", "completed")])
    XCTAssertEqual(saved.sessionReadAt, values.sessionReadAt)
  }

  func testLinking() throws {
    XCTAssertTrue(try session("a", "running").needsLink)
    func native(_ text: String) throws -> Bool { try session("a", "running", #","nativeSession":{"runtimeId":"r",\#(text)}"#).needsLink }
    XCTAssertTrue(try native(#""managed":false,"state":"unbound""#))
    XCTAssertFalse(try native(#""managed":true,"state":"running""#))
    XCTAssertFalse(try native(#""managed":false,"state":"running","nativeId":"n""#))
    var local = try session("pi", "running")
    var phone = try JSONDecoder().decode(WireSession.self, from: Data(#"{"id":"pi","agent":"pi","kind":"pty","title":"Pi","cwd":"/w","status":"done","archived":true,"createdAt":1}"#.utf8))
    for agent in ["pi", "claude", "codex", "agy", "grok", "trae", "opencode", "shell"] {
      phone.agent = AgentKind(rawValue: agent); local.agent = phone.agent
      XCTAssertEqual(local.needsLink, ["pi", "claude", "codex", "agy"].contains(agent))
      XCTAssertEqual(local.needsLink, phone.needsLink)
    }
    phone.agent = AgentKind(rawValue: "pi")
    phone.nativeSession = NativeSession(runtimeId: "r", nativeId: "n", managed: false, state: "archived")
    XCTAssertFalse(phone.needsLink)
    phone.nativeSession = nil; phone.kind = .structured
    XCTAssertFalse(phone.needsLink)
  }

  func testPathKeepsOrderWithoutRepeats() {
    XCTAssertEqual(DaemonProcess.join(["/app", "/a:/b", "", "/b:/usr/bin"]), "/app:/a:/b:/usr/bin")
  }

  /// Needs PROSPERO_RUST_BINARY, like the other tests on a real daemon.
  @MainActor func testStartsRestartsAndStopsADaemon() async throws {
    guard let path = ProcessInfo.processInfo.environment["PROSPERO_RUST_BINARY"] else { throw XCTSkip("no daemon binary") }
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("prospero-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let locate: @Sendable () -> DaemonEndpoint? = { DaemonEndpoint.read(home: home) }
    let first = DaemonProcess(folder: home.appendingPathComponent("daemon"), binary: URL(fileURLWithPath: path), locate: locate)
    await first.ensure()
    XCTAssertEqual(first.state, .idle)
    XCTAssertTrue(first.owned)
    let accounts = try await DaemonClient(XCTUnwrap(locate())).accounts()
    XCTAssertTrue(accounts.contains { $0.runs == "claude" })
    let before = locate()
    let second = DaemonProcess(folder: home.appendingPathComponent("daemon"), binary: URL(fileURLWithPath: path), locate: locate)
    await second.ensure()
    XCTAssertFalse(second.owned, "a running daemon is used, not doubled")
    second.stop()
    XCTAssertEqual(locate(), before, "and not ended by an app that did not start it")
    await first.restart()
    XCTAssertEqual(first.state, .idle)
    XCTAssertNotNil(locate())
    XCTAssertNotEqual(locate(), before)
    first.stop()
    for _ in 0..<50 where locate() != nil { try await Task.sleep(for: .milliseconds(100)) }
    XCTAssertNil(locate())
    let broken = DaemonProcess(folder: home.appendingPathComponent("other"), binary: URL(fileURLWithPath: "/usr/bin/false"), locate: { nil })
    await broken.ensure()
    guard case .failed = broken.state else { return XCTFail("a daemon that ends at once is a failure") }
  }
}
