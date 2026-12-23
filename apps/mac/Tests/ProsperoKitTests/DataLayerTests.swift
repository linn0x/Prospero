import XCTest
@testable import ProsperoKit

final class DataLayerTests: XCTestCase {
  func testEventStreamKeepsFramesApartAndIgnoresComments() throws {
    var parser = EventStreamParser()
    var frames: [EventStreamParser.Frame] = []
    for byte in ": ping\n\nevent: change\r\ndata: {\"a\":\r\ndata: 1}\r\n\r\nevent: resync\ndata:x\n\ndata: y\n\n".utf8 {
      if let frame = try parser.push(byte) { frames.append(frame) }
    }
    XCTAssertEqual(frames.map(\.event), ["change", "resync", "message"])
    XCTAssertEqual(frames.map { String(decoding: $0.data, as: UTF8.self) }, ["{\"a\":\n1}", "x", "y"])
  }

  func testUnknownAgentAndStatusStillDecode() throws {
    let json = #"{"nativeSession":{"runtimeId":"r","nativeId":null,"managed":false,"state":"archiving","error":null},"id":"a","agent":"future","kind":"pty","title":"T","workspace":"/w","lifecycle":"archived","status":"napping","createdAt":1,"updatedAt":2,"revision":3}"#
    let session = try JSONDecoder().decode(Session.self, from: Data(json.utf8))
    XCTAssertEqual(session.agent.rawValue, "future")
    XCTAssertEqual(session.status.rawValue, "napping")
    XCTAssertFalse(session.isArchived)
  }

  func testQueryValuesAreFullyEscaped() throws {
    let client = DaemonClient(.init(baseUrl: "http://127.0.0.1:1", token: "t"))
    let url = try client.request("GET", "/v1/x", ["text": "a+b & 中=1", "cursor": nil]).url
    XCTAssertEqual(url?.query(percentEncoded: true), "text=a%2Bb%20%26%20%E4%B8%AD%3D1")
  }

  func testConnectionFileMustBePrivate() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let file = home.appendingPathComponent("daemon/connection.json")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    func write(_ url: String, mode: Int) throws {
      let token = String(repeating: "a", count: 64)
      try Data(#"{"apiVersion":1,"pid":\#(getpid()),"baseUrl":"\#(url)","token":"\#(token)"}"#.utf8).write(to: file)
      try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }
    try write("http://127.0.0.1:9", mode: 0o600)
    XCTAssertNotNil(DaemonEndpoint.read(home: home))
    try write("http://127.0.0.1:9", mode: 0o644)
    XCTAssertNil(DaemonEndpoint.read(home: home))
    try write("http://example.com", mode: 0o600)
    XCTAssertNil(DaemonEndpoint.read(home: home))
  }

  func testPaneTree() {
    // a | (b over c)
    let tree = PaneTree.leaf("a").inserting("b", beside: "a", at: .right).inserting("c", beside: "b", at: .down)
    XCTAssertEqual(tree.sessions, ["a", "b", "c"])
    XCTAssertEqual(tree.inserting("a", beside: "c", at: .left), tree)
    XCTAssertEqual(tree.neighbour(of: "c", .left), "a")
    XCTAssertEqual(tree.neighbour(of: "c", .up), "b")
    XCTAssertEqual(tree.neighbour(of: "a", .right), "b")
    XCTAssertNil(tree.neighbour(of: "a", .left))
    XCTAssertEqual(tree.settingRatio(0.75, at: [true]).neighbour(of: "a", .right), "b")
    XCTAssertEqual(tree.settingRatio(0.2, at: [true]).neighbour(of: "a", .right), "c")
    XCTAssertEqual(tree.removing("a")?.sessions, ["b", "c"])
    XCTAssertNil(PaneTree.leaf("a").removing("a"))
    XCTAssertEqual(tree.settingRatio(9, at: []).frames()[0].frame.width, 0.9, accuracy: 1e-9)
    XCTAssertEqual(try JSONDecoder().decode(PaneTree.self, from: JSONEncoder().encode(tree)), tree)
  }
}

/// Runs against a real daemon in a temporary folder. Set PROSPERO_TEST_DAEMON to its binary.
final class LiveStoreTests: XCTestCase {
  @MainActor func testStoreFollowsARealDaemon() async throws {
    guard let binary = ProcessInfo.processInfo.environment["PROSPERO_TEST_DAEMON"] else { throw XCTSkip("PROSPERO_TEST_DAEMON is not set") }
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("prospero-kit-\(UUID().uuidString)")
    let project = home.appendingPathComponent("project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    func launch() throws -> Process {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: binary)
      process.arguments = ["serve", "--data-dir", home.appendingPathComponent("daemon").path]
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      return process
    }
    var daemon = try launch()
    defer {
      daemon.terminate(); daemon.waitUntilExit()
      // The terminal host outlives the daemon; this folder is ours alone.
      let cleanup = Process()
      cleanup.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
      cleanup.arguments = ["-f", home.lastPathComponent]
      try? cleanup.run(); cleanup.waitUntilExit()
      try? FileManager.default.removeItem(at: home)
    }
    let store = SessionStore { DaemonEndpoint.read(home: home) }
    store.start()
    defer { store.stop() }
    func wait(_ what: String, _ seconds: Double = 15, _ condition: () -> Bool) async throws {
      let end = Date().addingTimeInterval(seconds)
      while !condition() {
        if Date() > end { XCTFail("timed out: \(what), link \(store.link)"); throw CancellationError() }
        try await Task.sleep(for: .milliseconds(10))
      }
    }
    try await wait("first load") { store.loaded && store.link == .online }
    XCTAssertTrue(store.sessions.isEmpty)
    let client = try XCTUnwrap(store.client)

    let a = try await client.create(NewTerminal(title: "A", workspace: project.path, agent: .custom, command: "cat"))
    let b = try await client.create(NewTerminal(title: "B", workspace: project.path, agent: .custom, command: "cat"))
    try await wait("both sessions") { store.sessions.count == 2 && store.workspaces.count == 1 }
    try await wait("tabs") { store.tabs[a.workspace]?.openSessionIds == [a.id, b.id] }

    // Every key arrives, however fast they follow each other.
    let typed = project.appendingPathComponent("typed")
    let c = try await client.create(NewTerminal(title: "C", workspace: project.path, agent: .custom, command: "stty raw -echo; exec cat > typed"))
    final class Box: @unchecked Sendable { var live = false }
    let box = Box()
    let stream = TerminalStream(session: c.id, endpoint: { DaemonEndpoint.read(home: home) }, handlers: .init(feed: { _ in }, grid: { _ in }, status: { status in DispatchQueue.main.async { box.live = status.acceptsInput } }))
    stream.resize(TerminalSize(cols: 90, rows: 30))
    stream.open()
    try await wait("live") { box.live }
    try await wait("cat") { FileManager.default.fileExists(atPath: typed.path) }
    var sent = ""
    for n in 0..<600 {
      let key = String(UnicodeScalar(UInt8(97 + n % 26)))
      sent += key
      stream.input(Data(key.utf8))
      if n % 3 == 0 { try await Task.sleep(for: .microseconds(n % 7 * 700)) }
      if n % 100 == 50 { stream.resize(TerminalSize(cols: UInt16(80 + n % 9), rows: 30)) }
    }
    let paste = String(repeating: "0123456789", count: 10_000)
    stream.input(Data(paste.utf8))
    try await wait("all keys") { (try? Data(contentsOf: typed).count) ?? 0 >= sent.count + paste.count }
    XCTAssertEqual(try String(contentsOf: typed, encoding: .utf8), sent + paste)
    stream.close {}
    _ = try await client.archive(c.id)
    try await wait("closed") { store.sessions[c.id]?.isArchived == true && store.tabs[a.workspace]?.openSessionIds == [a.id, b.id] }

    try await Task.sleep(for: .milliseconds(400))
    let full = store.reads.full
    _ = try await client.rename(a.id, to: "Renamed +1")
    try await wait("rename") { store.sessions[a.id]?.title == "Renamed +1" }
    XCTAssertEqual(store.reads.full, full, "a rename must not read every list again")

    _ = try await client.setTabs(workspace: a.workspace, open: [b.id, a.id], active: a.id)
    try await wait("tab order") { store.tabs[a.workspace]?.openSessionIds == [b.id, a.id] }
    let page = try await client.sessions(archived: false, text: "Renamed +1")
    XCTAssertEqual(page.items.map(\.id), [a.id])

    _ = try await client.archive(b.id)
    try await wait("archive") { store.sessions[b.id]?.isArchived == true && store.workspaces.first?.summary.active == 1 }

    kill(daemon.processIdentifier, SIGKILL); daemon.waitUntilExit()
    try await wait("offline") { if case .offline = store.link { true } else { false } }
    XCTAssertEqual(store.sessions.count, 3, "known sessions stay visible while the daemon is away")
    daemon = try launch()
    try await wait("back online", 30) { store.link == .online }
    let after = try XCTUnwrap(store.client)
    _ = try await after.rename(a.id, to: "After restart")
    try await wait("event after restart") { store.sessions[a.id]?.title == "After restart" }
  }
}
