import Foundation
import Testing
@testable import ProsperoKit

private func event(_ json: String) throws -> ChatEvent { try JSONDecoder().decode(ChatEvent.self, from: Data(json.utf8)) }

@Test func conversationFromEvents() throws {
  var log = ChatLog()
  for line in [
    #"{"kind":"user.message","msgId":"u1","text":"fix it"}"#,
    #"{"kind":"reasoning.delta","msgId":"m1","delta":"hm"}"#,
    #"{"kind":"text.delta","msgId":"m1","textId":"t","delta":"Loo"}"#,
    #"{"kind":"text.delta","msgId":"m1","textId":"t","delta":"king"}"#,
    #"{"kind":"tool.start","msgId":"m1","callId":"c1","tool":"Edit","summary":"a.txt","diff":{"path":"a.txt","patch":"@@","additions":2,"deletions":1}}"#,
    #"{"kind":"tool.end","callId":"c1","state":"success","summary":"ok","hasMore":true}"#,
    #"{"kind":"permission.request","reqId":"p1","action":"Bash","resources":["rm"],"summary":"rm x"}"#,
    #"{"kind":"future.thing","x":1}"#,
  ] { log.apply(try event(line)) }
  #expect(log.items.count == 4 && log.waiting.count == 1)
  guard case .assistant(let reply) = log.items[1].body, case .tool(let tool) = log.items[2].body else { Issue.record("shape"); return }
  #expect(reply.text == "Looking" && reply.reasoning == "hm" && !reply.done && tool.state == "success" && tool.hasMore && tool.diff?.additions == 2)
  log.apply(try event(#"{"kind":"permission.resolved","reqId":"p1","reply":"once"}"#))
  log.apply(try event(#"{"kind":"text.delta","msgId":"m1","textId":"t","delta":"Done.","replace":true}"#))
  log.apply(try event(#"{"kind":"turn.end","msgId":"m1","finish":"end_turn","costUsd":0.5,"inputTokens":3,"outputTokens":9}"#))
  log.apply(try event(#"{"kind":"turn.end","msgId":"m1"}"#))
  #expect(log.waiting.isEmpty && log.items.count == 6)
  guard case .assistant(let ended) = log.items[1].body, case .changes(_, let files) = log.items[4].body else { Issue.record("end"); return }
  #expect(ended.text == "Done." && ended.done && ended.outputTokens == 9 && files.map(\.path) == ["a.txt"])
  log.output("c1", "everything", truncated: true)
  if case .tool(let full) = log.items[2].body { #expect(full.fullOutput == "everything" && full.outputTruncated) }

  // Three finished steps in a row fold; by turn everything but the answer does.
  var busy = ChatLog()
  busy.apply(try event(#"{"kind":"user.message","msgId":"u","text":"go"}"#))
  for index in 1...3 {
    busy.apply(try event(#"{"kind":"tool.start","msgId":"m","callId":"c\#(index)","tool":"Bash","summary":"ls"}"#))
    busy.apply(try event(#"{"kind":"tool.end","callId":"c\#(index)","state":"success","summary":"ok"}"#))
  }
  busy.apply(try event(#"{"kind":"text.delta","msgId":"m","textId":"t","delta":"All done","phase":"final_answer"}"#))
  busy.apply(try event(#"{"kind":"turn.end","msgId":"m","turnId":"t1","finish":"completed"}"#))
  let plain = busy.rows(byTurn: false), turns = busy.rows(byTurn: true)
  #expect(plain.count == 3 && turns.count == 3)
  if case .group(_, let items, let done, _) = plain[1] { #expect(items.count == 3 && done) } else { Issue.record("no group") }
  #expect(turns[1].isTurn && !plain[1].isTurn)
  if case .group(_, let items, let done, let finish) = turns[1] { #expect(items.count == 3 && done && finish == "completed") } else { Issue.record("no turn") }
  // A subagent's work is its own conversation.
  busy.apply(try event(#"{"kind":"text.delta","msgId":"s","textId":"t","delta":"sub","agentId":"a1"}"#))
  #expect(busy.rows(agent: "a1", byTurn: false).count == 1 && busy.rows(byTurn: false).count == 3)
  #expect(ChatLog.withoutMemory("\n<prospero_memory_context>secret</prospero_memory_context>\nhello") == "hello")
}

@Test func filesAnAnswerNames() {
  let root = "/Users/me/app"
  let text = """
    改好了，见 [登录](src/login.ts#L12) 和 `README`、`/Users/me/app/docs/a b.md`、[说明](</Users/me/app/docs/a b.md>)。
    运行 `npm test`，类型 `Vec<String>`，网址 [站点](https://example.com/a.html)，外面的 `/etc/hosts` 和 `../up.txt` 不算。
    ```sh
    cat `skipped.txt`
    ```
    还有 `scripts/build`、`src/login.ts:3:4` 和 ![图](out/plot.png)。
    """
  #expect(ResultFiles.named(in: text, root: root) == ["src/login.ts", "README", "docs/a b.md", "scripts/build", "out/plot.png"])
  #expect(ResultFiles.path("C:\\work\\App\\a.txt", root: "c:\\work\\app") == "a.txt" && ResultFiles.path("build", root: root) == nil)
}

@Test func addressesTypedByHand() {
  #expect(Computers.address("192.168.1.5")! == ("192.168.1.5", nil))
  #expect(Computers.address(" studio.local:4343 ")! == ("studio.local", 4343))
  #expect(Computers.address("[fd00::1]:9")! == ("fd00::1", 9) && Computers.address("[fd00::1]")! == ("fd00::1", nil))
  #expect(Computers.address("a:b") == nil && Computers.address("a:0") == nil && Computers.address("") == nil && Computers.address("http://a/b") == nil)
}

@MainActor @Test func pairingsOfTheOldApp() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent("prospero-legacy-\(UUID().uuidString.prefix(8))")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let daemon = Data(repeating: 7, count: 32).base64EncodedString(), keys = #"{"publicKey":"\#(Data(repeating: 1, count: 32).base64EncodedString())","secretKey":"\#(Data(repeating: 2, count: 32).base64EncodedString())"}"#
  let hosts = #"[{"id":"BwcHBwcHBwcHBwcH","name":"Studio","addrs":["10.0.0.2"],"port":4343,"daemonPub":"\#(daemon)","pairedAt":1700000000000,"connectionMode":"relay","lastGoodAddr":"10.0.0.2","relay":{"url":"wss://r.example","routeId":"r","deviceId":"d"}},{"id":"gone","name":"No token","addrs":["10.0.0.3"],"port":1,"daemonPub":"\#(daemon)"},{"broken":true}]"#
  try JSONSerialization.data(withJSONObject: ["prospero.hosts.v1": hosts, "other": NSNull()]).write(to: folder.appendingPathComponent("manifest.json"))
  let secrets = ["prospero.deviceKeys.v2": keys, "prospero.hostToken.v1.BwcHBwcHBwcHBwcH": "0123456789abcdef", "prospero.relayToken.v1.BwcHBwcHBwcHBwcH": "ticket"]
  let found = Computers.Legacy.read(folder: folder) { secrets[$0] }
  #expect(found.count == 1 && found[0].host.name == "Studio" && found[0].way == .relay && found[0].host.relay?.token == "ticket" && found[0].host.token == "0123456789abcdef")
  #expect(found[0].host.keys.secretKey == Data(repeating: 2, count: 32) && found[0].host.routes.first?.absoluteString == "ws://10.0.0.2:4343/ws" && found[0].pairedAt == 1_700_000_000)
  #expect(Computers.Legacy.read(folder: folder) { _ in nil }.isEmpty)
  // A long value has a file of its own.
  try JSONSerialization.data(withJSONObject: ["prospero.hosts.v1": NSNull()]).write(to: folder.appendingPathComponent("manifest.json"))
  try Data(hosts.utf8).write(to: folder.appendingPathComponent("f1c0a1b6d79e96d1e45cd1e2ee7a5f6c"))
  let computers = Computers(vault: FileVault(folder.appendingPathComponent("vault")))
  #expect(try computers.adopt(found) == 1)
  #expect(try computers.adopt(found) == 0)
  #expect(Computers(vault: FileVault(folder.appendingPathComponent("vault"))).list == computers.list)
  // A code without a relay must not replace a computer that is reached only through one.
  var relayOnly = found[0].host
  relayOnly.addrs = []
  try computers.add(relayOnly)
  var direct = relayOnly
  direct.relay = nil; direct.addrs = ["10.0.0.9"]
  #expect(throws: PairingProblem.wouldLoseRelay) { try computers.add(direct) }
}

// MARK: Against a real daemon

private let binary = ProcessInfo.processInfo.environment["PROSPERO_TEST_DAEMON"]
private func until(_ what: String, seconds: Double = 15, seen: @MainActor () -> String = { "" }, _ test: @MainActor () async -> Bool) async throws {
  let end = Date().addingTimeInterval(seconds)
  while Date() < end { if await test() { return }; try await Task.sleep(for: .milliseconds(30)) }
  struct TimedOut: Error { var what, seen: String }
  throw await TimedOut(what: what, seen: seen())
}

@MainActor @Test(.enabled(if: binary != nil)) func phoneAgainstADaemon() async throws {
  let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("prospero-phone-\(UUID().uuidString.prefix(8))")
  let data = folder.appendingPathComponent("daemon"), home = folder.appendingPathComponent("home"), work = home.appendingPathComponent("work")
  for path in ["home/work/src", "daemon"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(path), withIntermediateDirectories: true) }
  try Data("hello\n".utf8).write(to: work.appendingPathComponent("note.txt"))
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: data.path)
  let port = UInt16.random(in: 20000..<40000)
  try Data(#"{"port":\#(port),"bind":"127.0.0.1"}"#.utf8).write(to: data.appendingPathComponent("config.json"))
  let fake = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("perf/fake-claude.py").path
  let process = Process()
  process.executableURL = URL(fileURLWithPath: binary!)
  process.arguments = ["serve", "--data-dir", data.path, "--remote-ws"]
  process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": "/bin/sh", "PROSPERO_RUST_HOME": folder.path, "TMPDIR": NSTemporaryDirectory(), "PROSPERO_CLAUDE_BIN": fake]
  process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
  try process.run()
  defer { if process.isRunning { process.terminate(); process.waitUntilExit() }; try? FileManager.default.removeItem(at: folder) }
  func endpoint() -> DaemonEndpoint? { (try? Data(contentsOf: data.appendingPathComponent("connection.json"))).flatMap { try? JSONDecoder().decode(DaemonEndpoint.self, from: $0) } }
  try await until("the daemon") { if let endpoint = endpoint() { (try? await DaemonClient(endpoint).health()) != nil } else { false } }

  let computers = Computers(vault: FileVault(folder.appendingPathComponent("vault")))
  let paired = try computers.pair(code: await DaemonClient(endpoint()!).pair(name: "phone", shell: true, orchestration: true), address: "127.0.0.1")
  let computer = Computer(paired)
  computer.connect()
  try await until("online") { computer.isOnline }
  #expect(computer.info?.protocolVersion ?? 0 >= 16 && computer.has("bots.v1") && computer.sessions.isEmpty)

  // A conversation with the agent.
  var new = Computer.NewSession(agent: "claude", cwd: work.path)
  new.approvalPolicy = "strict"
  let session = try await computer.create(new)
  #expect(session.kind == .structured && computer.sessions[session.id] != nil)
  let feed = computer.open(session.id)
  computer.send(session.id, "guide")
  // It shows at once as on its way, and once only when the computer sends it back.
  #expect(feed.sending.map(\.text) == ["guide"] && feed.log.items.isEmpty)
  try await until("the answer", seen: { "\(feed.log.items.map(\.id))" }) { feed.log.items.contains { if case .turnEnd = $0.body { true } else { false } } }
  #expect(feed.sending.isEmpty && feed.log.items.count { if case .user(let text, _) = $0.body { text == "guide" } else { false } } == 1)
  #expect(feed.log.items.contains { if case .assistant(let reply) = $0.body { reply.done && reply.text.contains("登录跳转已修复") } else { false } })

  computer.send(session.id, "approve")
  try await until("the request", seen: { "\(feed.log.items.map(\.id)) \(computer.sessions[session.id]?.status.rawValue ?? "")" }) { !feed.log.waiting.isEmpty && computer.sessions[session.id]?.needsApproval == true }
  guard case .permission(let request) = feed.log.waiting[0].body else { Issue.record("no request"); return }
  computer.answer(session.id, permission: request.reqId, "once")
  try await until("the approval") { feed.log.waiting.isEmpty && computer.sessions[session.id]?.isBusy == false }

  // Leaving and coming back reads only what is new; a second look is the same conversation.
  let count = feed.log.items.count
  computer.close(feed)
  let again = computer.open(session.id)
  #expect(again === feed && again.log.items.count == count)
  computer.send(session.id, "turns")
  try await until("more") { again.log.items.count > count + 1 && computer.sessions[session.id]?.isBusy == false }

  // Models and what it costs.
  let models = try await computer.models(session.id)
  #expect(!models.models.isEmpty)
  _ = try await computer.usage()
  #expect(try await computer.account("agent.accounts.list").accounts.contains { "\($0.agent)".contains("claude") })
  #expect(try await computer.bot("list").ok)
  _ = try await computer.sources(.list)

  // Files and Git of the session's folder.
  let files = try await computer.files(session.id, "")
  #expect(files.map(\.name) == ["src", "note.txt"] && files[0].isFolder)
  // A path that is being typed: the folder it names is listed.
  #expect(try await computer.complete(session.id, file: "") == ["src/", "note.txt"])
  #expect(try await computer.complete(session.id, file: "OT") == ["note.txt"])
  #expect(try await computer.complete(session.id, file: "src/") == [])
  #expect(try await computer.complete(session.id, file: "", limit: 1) == ["src/"])
  #expect(String(decoding: try await computer.read(session.id, "note.txt").data, as: UTF8.self) == "hello\n")
  try await computer.write(session.id, "note.txt", Data("changed\n".utf8))
  try await computer.makeFolder(session.id, "src/deep")
  try await computer.rename(session.id, "note.txt", to: "src/deep/n.txt")
  let big = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0) })
  try await computer.upload(session.id, "big.bin", big)
  #expect(try await computer.download(session.id, "big.bin") == big)
  try await computer.remove(session.id, "big.bin")
  #expect(try String(contentsOf: work.appendingPathComponent("src/deep/n.txt"), encoding: .utf8) == "changed\n")
  #expect(try await computer.complete(session.id, file: "src/de") == ["src/deep/"])
  #expect(try await computer.complete(session.id, file: "src/deep/") == ["src/deep/n.txt"])
  await #expect(throws: (any Error).self) { try await computer.read(session.id, "missing.txt") }
  #expect(try await computer.git(session.id).branch == nil)
  let git = Process()
  git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
  git.arguments = ["-C", work.path, "-c", "init.defaultBranch=main", "init", "-q"]
  git.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
  try git.run(); git.waitUntilExit()
  for line in ["[user]", "  name = Test", "  email = test@example.com"] { try? (((try? String(contentsOf: work.appendingPathComponent(".git/config"), encoding: .utf8)) ?? "") + line + "\n").write(to: work.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8) }
  var state = try await computer.git(session.id)
  #expect(state.branch == "main" && state.files.contains { $0.path.hasPrefix("src/") && $0.untracked })
  try await computer.stage(session.id, state.files.map(\.path), undo: false)
  state = try await computer.git(session.id)
  #expect(!state.files.isEmpty && state.files.allSatisfy(\.isStaged))
  #expect(try await computer.diff(session.id, state.files[0].path, staged: true).contains("+changed"))
  try await computer.commit(session.id, "first")
  #expect(try await computer.git(session.id).files.isEmpty)

  // Folders to start in, and a terminal.
  try await computer.makeFolder("made", in: RemotePlace(path: "work"))
  #expect(try await computer.folder(RemotePlace(path: "work")).folders.contains("made"))
  var shell = Computer.NewSession(agent: "shell", cwd: work.path)
  shell.kind = .pty
  let terminal = try await computer.create(shell)
  #expect(terminal.kind == .pty)

  // A message sent while offline waits, is shown as waiting, and goes once. Only the last fifty things are kept.
  func said(_ text: String) -> Int { again.log.items.count { if case .user(text, _) = $0.body { true } else { false } } }
  func ended() -> Int { again.log.items.count { if case .turnEnd = $0.body { true } else { false } } }
  let (told, turns) = (said("turns"), ended())
  computer.disconnect()
  try await until("offline") { !computer.isOnline }
  computer.send(session.id, "lost")
  #expect(again.sending.map(\.text) == ["lost"] && computer.queued == 1)
  for _ in 0..<60 { computer.setPolicy(session.id, "strict") }
  // What fell out of the queue is not sent, and says so until it is dismissed.
  #expect(computer.queued == 50 && again.sending.map(\.text) == ["lost"] && again.sending[0].failure != nil)
  computer.send(session.id, "turns")
  #expect(again.sending.map(\.text) == ["lost", "turns"] && again.sending[1].failure == nil && computer.queued == 50)
  computer.connect()
  try await until("sent after coming back", seen: { "\(again.sending) \(computer.queued)" }) { computer.isOnline && computer.queued == 0 && again.sending.map(\.text) == ["lost"] && ended() == turns + 1 }
  #expect(said("turns") == told + 1 && said("lost") == 0)
  again.dismissFailure(again.sending[0].id)
  #expect(again.sending.isEmpty)
  try await until("idle") { computer.sessions[session.id]?.isBusy == false }

  // Archived, it leaves the list of what is open and can be read again.
  try await computer.archive(session.id)
  try await until("archived") { computer.sessions[session.id]?.isArchived == true }
  #expect(try await computer.history().sessions.contains { $0.id == session.id })
  computer.end(terminal.id)
  try await until("ended") { computer.sessions[terminal.id]?.isOver == true || computer.sessions[terminal.id]?.isArchived == true }

  // What is sent while offline goes once the connection is back.
  computer.disconnect()
  try await until("offline") { !computer.isOnline }
  computer.setPolicy(session.id, "standard")
  #expect(computer.queued == 1)
  computer.connect()
  try await until("back") { computer.isOnline && computer.queued == 0 }
}

@Test func speechInTwoLanguages() {
  func token(_ text: String, _ start: Double, _ confidence: Double, _ duration: Double = 0.3) -> Speech.Token { Speech.Token(text: text, start: start, duration: duration, confidence: confidence) }
  // Chinese hears the Chinese well and the English badly; English the other way round.
  let chinese = [token("帮我", 0, 0.95), token("跑", 0.3, 0.93), token("优尼特", 0.6, 0.35), token("泰斯特", 0.9, 0.3), token("然后", 1.3, 0.96), token("提交", 1.6, 0.94)]
  let english = [token("bomb", 0, 0.2), token("wall", 0.3, 0.2), token("unit", 0.6, 0.9), token("test", 0.9, 0.92), token("run", 1.3, 0.3), token("teacher", 1.6, 0.25)]
  #expect(Speech.merge(chinese: chinese, english: english) == "帮我跑 unit test 然后提交")
  #expect(Speech.merge(chinese: [], english: [token("fix", 0, 0.9), token("the", 0.3, 0.9), token("type script", 0.6, 0.9), token("errors", 0.9, 0.9), token(".", 1.2, 0.9)]) == "fix the TypeScript errors.")
  #expect(Speech.merge(chinese: [token("你好", 0, 0.9), token("，", 0.3, 0.9), token("世界", 0.4, 0.9)], english: []) == "你好，世界")
  #expect(Speech.merge(chinese: [], english: []) == "")
  #expect(Speech.append("继续", to: "") == "继续")
  #expect(Speech.append("run it", to: "then") == "then run it")
  #expect(Speech.append("。好", to: "行") == "行。好")
  #expect(Speech.append("  ", to: "行") == "行")
}

@MainActor @Test func vaultFailuresKeepTheLastKnownPairing() throws {
  struct ReadOnly: RemoteVault {
    let data: Data
    func read() -> Data? { data }
    func write(_ data: Data) throws { throw CocoaError(.fileWriteNoPermission) }
  }
  let bytes = Data(repeating: 5, count: 32)
  let host = RemoteHost(name: "Studio", addrs: ["studio.local"], port: 4343, token: "fixture", daemonKey: bytes, publicKey: bytes, secretKey: bytes, relay: nil)
  let saved = PairedComputer(host: host)
  let computers = Computers(vault: ReadOnly(data: try JSONEncoder().encode([saved])))
  var next = saved
  next.host.lastGoodAddr = "studio.local"
  #expect(!next.requiresReconnect(from: saved))
  next.host.token = "replacement"
  #expect(next.requiresReconnect(from: saved))
  #expect(throws: CocoaError.self) { try computers.add(next.host) }
  #expect(throws: CocoaError.self) { try computers.change(saved.id) { $0.host.port = 8080 } }
  #expect(throws: CocoaError.self) { try computers.remove(saved.id) }
  #expect(computers.list == [saved])
  let damaged = Computers(vault: ReadOnly(data: Data("bad".utf8)))
  #expect(damaged.loadError != nil)
  #expect(throws: DecodingError.self) { try damaged.adopt([saved]) }
  #expect(damaged.list.isEmpty)
  for wrong in ["[]", "[bad]:2", "[::1", "a:b:c", "a\tb", "host?port=3", "user@host"] {
    #expect(Computers.address(wrong) == nil)
  }
}

@Test func conversationReplayKeepsAgentAndTurnBoundaries() throws {
  var log = ChatLog()
  let delta = try event(#"{"kind":"text.delta","msgId":"one","delta":"a"}"#)
  let other = try event(#"{"kind":"text.delta","msgId":"one","agentId":"sub","delta":"b"}"#)
  let end = try event(#"{"kind":"turn.end","msgId":"one","turnId":"first"}"#)
  log.reset([delta, other, delta, end, end], seq: 5)
  #expect(log.items.map(\.id) == ["a:one", "a:sub:one", "end:first"])
  guard case .assistant(let reply) = log.items[0].body else { Issue.record("missing reply"); return }
  #expect(reply.text == "aa" && reply.done)
  log.reset([other, delta, end], seq: 3)
  #expect(log.items.map(\.id) == ["a:sub:one", "a:one", "end:first"])
  #expect(log.seq == 3)
}

@Test func replayKeepsClosedRequestsClosed() throws {
  var log = ChatLog()
  let records = try [
    #"{"kind":"reasoning.delta","msgId":"a","delta":"part"}"#,
    #"{"kind":"reasoning.delta","msgId":"a","delta":"whole","replace":true}"#,
    #"{"kind":"tool.start","callId":"c","tool":"Read","summary":"read"}"#,
    #"{"kind":"tool.end","callId":"c","state":"success","summary":"ok"}"#,
    #"{"kind":"tool.start","callId":"c","tool":"Read","summary":"read"}"#,
    #"{"kind":"permission.resolved","reqId":"p","action":"Edit","summary":"change","reply":"reject"}"#,
    #"{"kind":"permission.request","reqId":"p","agentId":"child","tool":"Write","resolved":true}"#,
    #"{"kind":"question.resolved","reqId":"q","questions":[{"id":"1","header":"","question":"Continue?","options":[],"multiSelect":false,"allowOther":true}],"cancelled":false}"#,
    #"{"kind":"question.request","reqId":"s","questions":[{"id":"1","header":"","question":"Code?","options":[],"multiSelect":false,"allowOther":true,"secret":true}]}"#,
    #"{"kind":"question.resolved","reqId":"s","answers":[{"questionId":"1","values":["hidden"]}]}"#,
  ].map(event)
  log.reset(records, seq: 10)
  #expect(log.waiting.isEmpty && log.items.count == 6)
  guard case .assistant(let text) = log.items[0].body, case .tool(let tool) = log.items[1].body,
    case .permission(let rejected) = log.items[2].body, case .permission(let legacy) = log.items[3].body,
    case .question(let answered) = log.items[4].body, case .question(let secret) = log.items[5].body
  else { Issue.record("Unexpected replay"); return }
  #expect(text.reasoning == "whole" && tool.state == "success" && tool.result == "ok")
  #expect(rejected.resolved == "reject" && legacy.resolved == "resolved" && legacy.action == "Write")
  #expect(answered.outcomeKnown && !answered.cancelled && secret.answers == [])
  log.reset([], seq: 0)
  log.apply(records[0])
  #expect(log.items.count == 1)
}

@Test func nativeWordBindingsAndApprovalOutcomes() throws {
  #expect(TerminalKey.bound("\u{1b}[D", control: false, option: true, application: false, kitty: 0) == "\u{1b}b")
  #expect(TerminalKey.bound("\u{1b}[C", control: false, option: true, application: true, kitty: 0) == "\u{1b}f")
  let record = try JSONDecoder().decode(TimelineRecord.self, from: Data(#"{"id":"1","turnId":"t","position":1,"revision":2,"preview":"","bytes":0,"generation":1,"body":{"kind":"permission_request","requestId":"p","tool":"Edit","resolved":true,"allowed":false}}"#.utf8))
  #expect(record.allowed == false && record.cancelled == nil)
}

@MainActor @Test func aRefusedMessageDoesNotCancelAnotherOperation() throws {
  let body = #"{"type":"error","requestType":"chat.send","requestId":"b","sid":"s","message":"busy"}"#
  let error = try JSONDecoder().decode(RemoteLink.Message.self, from: Data(body.utf8))
  var files = RemoteLink.Answer(["fs.listing"], sid: "s")
  files.requestType = "fs.list"
  #expect(!files.matchesFailure(error))
  #expect(!RemoteLink.Answer(["session.history.result"], requestId: "a").matchesFailure(error))
  var send = RemoteLink.Answer([], requestId: "b")
  send.requestType = "chat.send"
  #expect(send.matchesFailure(error))
  let feed = ChatFeed(sid: "s")
  for id in ["a", "b", "c"] { feed.sent("same", pictures: 0, id: id) }
  feed.failed("b", reason: "busy")
  feed.arrived("same")
  feed.arrived("same")
  #expect(feed.sending.count == 1 && feed.sending.first?.failure == "busy")
  feed.dismissFailure("b")
  #expect(feed.sending.isEmpty)
}
