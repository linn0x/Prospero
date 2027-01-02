import Foundation
import Testing
@testable import ProsperoKit

/// Runs with PROSPERO_TEST_DAEMON set to a built prosperod-rs, on data of its own.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["PROSPERO_TEST_DAEMON"] != nil))
func anAnswerIsShownAsItArrives() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent("prospero-kit-\(UUID().uuidString)"), project = home.appendingPathComponent("project")
  try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
  let daemon = Process()
  daemon.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROSPERO_TEST_DAEMON"]!)
  daemon.arguments = ["serve", "--data-dir", home.appendingPathComponent("daemon").path]
  daemon.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/opt/homebrew/bin", "PROSPERO_CLAUDE_BIN": URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../perf/fake-claude.py").standardized.path]
  daemon.standardOutput = FileHandle.nullDevice; daemon.standardError = FileHandle.nullDevice
  try daemon.run()
  defer { daemon.terminate(); daemon.waitUntilExit(); try? FileManager.default.removeItem(at: home) }
  func until(_ what: String, seconds: Double = 30, _ test: () async -> Bool) async throws {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if await test() { return }; try await Task.sleep(for: .milliseconds(20)) }
    Issue.record("timed out: \(what)"); throw CancellationError()
  }
  try await until("the daemon") { if let end = DaemonEndpoint.read(home: home) { (try? await DaemonClient(end).health()) != nil } else { false } }
  let client = DaemonClient(try #require(DaemonEndpoint.read(home: home)))
  let session = try await client.create(NewAgentSession(agent: .claude, title: "live", workspace: project.path, approvalPolicy: "strict"))

  let store = TimelineStore(session.id) { DaemonEndpoint.read(home: home) }
  func answer() -> TimelineRecord? { store.records.last { if case .message(user: false, _, _) = $0.body { true } else { false } } }
  var shown = "", lengths = 0, stored: Set<Int64> = [], shrank: [String] = [], early: Set<String> = [], of = ""
  store.onChange = {
    guard let record = answer() else { return }
    if record.id != of { of = record.id; shown = ""; early = [] }
    let text = store.text(record)
    if !text.hasPrefix(shown) { shrank.append("\(shown.utf8.count) → \(text.utf8.count)") }
    if text.utf8.count != shown.utf8.count { lengths += 1 }
    if text != record.preview { early.insert(text) }
    stored.insert(record.revision)
    shown = text
  }
  store.start()
  defer { store.stop() }
  try await until("the conversation") { store.loaded }
  try await client.say(session.id, "stream")
  try await until("the end of the turn") { store.turns.last?.completed == true }

  // What was shown on the way only ever grew, and is what the store has in the end.
  let record = try #require(answer())
  var whole = "", part: Int? = 0
  while let index = part {
    let page = try await client.text(session.id, record.id, part: index, generation: nil)
    whole += page.text
    part = page.nextPart
  }
  #expect(whole.utf8.count > 10_000 && store.text(record) == whole)
  #expect(shrank.isEmpty, "the text got shorter: \(shrank.prefix(3))")
  // It came far more often than it was stored: the store is written about once a second.
  #expect(lengths > 3 * stored.count, "shown \(lengths) times, stored \(stored.count) times")

  // The store has a short text without the white space at its end. What comes
  // after such an end is shown at once all the same, with the space between.
  shrank = []
  try await client.say(session.id, "paragraphs")
  try await until("the end of the second turn") { store.turns.count == 2 && store.turns.last?.completed == true }
  #expect(store.text(try #require(answer())) == "One.\n\nTwo.\n\nThree.")
  #expect(shrank.isEmpty, "the text got shorter: \(shrank.prefix(3))")
  #expect(early.isSuperset(of: ["One.\n\nTwo.", "One.\n\nTwo.\n\nThree."]), "shown ahead of the store: \(early.sorted())")
}
