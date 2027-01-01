import Foundation
import Testing
@testable import ProsperoKit

private func text(_ value: String) -> Data { Data(value.utf8) }

@Test func remoteCryptoMatchesThePhone() throws {
  // Made with packages/protocol's crypto.ts.
  let answer = #"{"seph":"MDWnrXnY3DDHUGrIWVVg8HwF2/QdlO42YBJJk+e7hWI=","p":"gjqpEFfAy+FFn12qIUgdOjlZUVtvje6BOu+SzDYPb0kHoMEsEmiw5wtQV4lfCudDhdPbTU/qMRbSfpgS9PmU/6ajfLnWtbFo+FGnOAsZyqdrdCS7/xk=","v":16,"cv":1}"#
  let daemon = Data(base64Encoded: "V9tLNZ8jrl4Ubk4lEgVnBHIlBjSMFQwUdT0Mkz0E1CE=")!
  let greeting = SecureChannel.Greeting(keys: NaClBox.keys(secret: Data(repeating: 3, count: 32)))
  #expect(greeting.frame == text(#"{"v":16,"eph":"Xf7dO2vUf2+ijuFdlp1bsOpTd01Ii9r53xxuASSz7yI=","cv":1,"minV":5,"maxV":16}"#))
  var channel = try greeting.finish(text(answer), daemon: daemon)
  #expect(channel.seal(text(#"{"n":1}"#)) == text(#"{"c":"dCp9CtfOZ0RMFkiJA5hx/ppotMeZsAs="}"#))
  #expect(channel.seal(text(#"{"n":2}"#)) == text(#"{"c":"4SEh3ULVkJ1vS/oUtOvPp8fNl20nfMI="}"#))
  let first = text(#"{"c":"X15nrXCwRFxwXXGRoz0mKuUj2AIX/R5Lf9I/vp3Uug=="}"#)
  #expect(try channel.open(first) == text(#"{"hi":"世界"}"#))
  // The same message again, as from someone who recorded it.
  #expect(throws: SecureChannel.Failure.damaged) { try channel.open(first) }
  #expect(try channel.open(text(#"{"c":"3ruMlhG0C9fc3JUPc7/wV7JnsaAd/2s="}"#)) == text(#"{"n":2}"#))

  #expect(throws: SecureChannel.Failure.untrusted) { try greeting.finish(text(answer), daemon: NaClBox.keys().publicKey) }
  #expect(throws: SecureChannel.Failure.version) { try greeting.finish(text(answer.replacingOccurrences(of: #""v":16"#, with: #""v":15"#)), daemon: daemon) }
  #expect(throws: SecureChannel.Failure.untrusted) { try SecureChannel.Greeting().finish(text(answer), daemon: daemon) }
}

private func code(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> String {
  var value: [String: Any] = ["v": 7, "name": "Studio", "addrs": ["192.168.1.2", "fd00::1", "192.168.1.2"], "port": 4343, "token": "0123456789abcdef", "pubKey": Data(repeating: 250, count: 32).base64EncodedString()]
  change(&value)
  let data = try JSONSerialization.data(withJSONObject: value)
  return "prospero://pair?d=" + data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

@Test func binaryBoxesKeepTheHelloCounters() throws {
  let alice = NaClBox.keys(), bob = NaClBox.keys()
  var client = SecureChannel(key: try #require(NaClBox.shared(with: bob.publicKey, secret: alice.secretKey)), client: true)
  var server = SecureChannel(key: try #require(NaClBox.shared(with: alice.publicKey, secret: bob.secretKey)), client: false)
  let message = text(#"{"type":"connection.ping","id":"one"}"#)
  let hello = client.seal(message)
  #expect(try server.open(hello) == message)
  #expect(try client.open(server.seal(message)) == message)
  server.binary = true
  client.binary = true
  let frame = client.seal(message)
  #expect(frame.count == message.count + 16)
  let previous = try #require(try JSONDecoder().decode([String: Data].self, from: hello)["c"])
  #expect(throws: SecureChannel.Failure.damaged) { try server.open(previous) }
  var damaged = frame
  damaged[0] ^= 1
  #expect(throws: SecureChannel.Failure.damaged) { try server.open(damaged) }
  #expect(try server.open(frame) == message)
  #expect(throws: SecureChannel.Failure.damaged) { try server.open(frame) }
  #expect(try client.open(server.seal(message)) == message)
}

@Test func bulkAndEchoHaveIndependentOrderAfterHello() throws {
  let alice = NaClBox.keys(), bob = NaClBox.keys()
  let key = try #require(NaClBox.shared(with: bob.publicKey, secret: alice.secretKey))
  var client = SecureChannel(key: key, client: true), server = SecureChannel(key: key, client: false)
  #expect(try server.open(client.seal(text("hello"))) == text("hello"))
  #expect(try client.open(server.seal(text("ok"))) == text("ok"))
  client.binary = true
  server.binary = true
  client.lanes = true
  server.lanes = true
  let page = server.seal(text("page"), bulk: true), next = server.seal(text("next"), bulk: true)
  let keyDown = client.seal(text("key")), echo = server.seal(text("echo"))
  #expect(throws: SecureChannel.Failure.format) { try server.open(Data([1]) + keyDown.dropFirst()) }
  #expect(try server.open(keyDown) == text("key"))
  #expect(throws: SecureChannel.Failure.damaged) { try client.open(Data([0]) + page.dropFirst()) }
  #expect(throws: SecureChannel.Failure.damaged) { try client.open(next) }
  #expect(try client.open(echo) == text("echo"))
  #expect(client.bulkReceived == 0)
  #expect(try client.open(page) == text("page"))
  #expect(throws: SecureChannel.Failure.damaged) { try client.open(echo) }
  #expect(throws: SecureChannel.Failure.damaged) { try client.open(page) }
  #expect(try client.open(next) == text("next"))
  #expect(client.bulkReceived == 2)
}

@Test func pairingCodes() throws {
  let host = try RemoteHost(code: " \(try code())\n")
  #expect(host.name == "Studio" && host.id == "vr6vr6vr6vr6" && host.keys.publicKey.count == 32)
  #expect(host.routes.map(\.absoluteString) == ["ws://192.168.1.2:4343/ws", "ws://[fd00::1]:4343/ws"])
  #expect(throws: RemoteHost.BadCode.notACode) { try RemoteHost(code: "https://example.com") }
  #expect(throws: RemoteHost.BadCode.newer) { try RemoteHost(code: code { $0["v"] = 8 }) }
  #expect(throws: RemoteHost.BadCode.damaged) { try RemoteHost(code: code { $0["addrs"] = [String]() }) }
  #expect(throws: RemoteHost.BadCode.damaged) { try RemoteHost(code: code { $0["pubKey"] = "AAAA" }) }
  let relay = ["v": 1, "url": "wss://r.example/base/v1", "routeId": "r", "deviceId": "d", "token": "t"] as [String: Any]
  #expect(try RemoteHost(code: code { $0["addrs"] = [String](); $0["relay"] = relay }).relay?.routeId == "r")
  #expect(throws: RemoteHost.BadCode.damaged) { try RemoteHost(code: code { $0["relay"] = relay.merging(["url": "ws://r.example"]) { $1 } }) }
  #expect(RemoteHost.relayAddress("wss://r.example/base/v1/")?.absoluteString == "wss://r.example/base/v1/client")
  #expect(RemoteHost.relayAddress("wss://r.example")?.absoluteString == "wss://r.example/v1/client")
}

@Test func remoteFolders() {
  #expect(RemoteWorkspace(host: "a", cwd: "/home/me/app/").id == RemoteWorkspace(host: "a", cwd: "/home/me/app").id)
  #expect(RemoteWorkspace(host: "a", cwd: "/x").id != RemoteWorkspace(host: "b", cwd: "/x").id)
  #expect(RemoteWorkspace(host: "a", cwd: "c:/Users/me/app/").cwd == "C:\\Users\\me\\app" && RemoteWorkspace(host: "a", cwd: "c:/Users/me/app/").name == "app")
  #expect(RemoteWorkspace(host: "a", cwd: "/").cwd == "/" && RemoteWorkspace(host: "a", cwd: "C:\\").cwd == "C:\\")
  #expect(RemotePlace().entering("a").entering("b") == RemotePlace(path: "a/b") && RemotePlace(path: "a/b").parent == RemotePlace(path: "a") && RemotePlace().parent == nil)
  #expect(RemotePlace(root: "computer").entering("d:") == RemotePlace(root: "D:") && RemotePlace(root: "D:").parent == RemotePlace(root: "computer"))
  let id = RemoteSession.id("s1", on: "host")
  #expect(RemoteSession.parse(id)?.host == "host" && RemoteSession.parse(id)?.session == "s1" && RemoteSession.parse("s1") == nil)
}

// MARK: Against a real daemon

/// Runs with PROSPERO_TEST_DAEMON set to a built prosperod-rs, on data of its own.
private let binary = ProcessInfo.processInfo.environment["PROSPERO_TEST_DAEMON"]

private final class Log: @unchecked Sendable {
  private let lock = NSLock()
  private var bytes = Data(), grids: [TerminalSize] = [], last = TerminalStatus(), states: [RemoteLink.State] = [], sessions: [String: RemoteSession] = [:]
  private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }
  var output: String { locked { String(decoding: bytes, as: UTF8.self) } }
  var status: TerminalStatus { locked { last } }
  var grid: TerminalSize? { locked { grids.last } }
  var state: RemoteLink.State? { locked { states.last } }
  var history: [RemoteLink.State] { locked { states } }
  var list: [String: RemoteSession] { locked { sessions } }
  var terminal: TerminalStream.Handlers { .init(feed: { part in self.locked { self.bytes.append(contentsOf: part) } }, grid: { size in self.locked { self.grids.append(size) } }, status: { status in self.locked { self.last = status } }) }
  var link: RemoteLink.Handlers { .init(state: { state in self.locked { self.states.append(state) } }, sessions: { next in self.locked { self.sessions = next } }) }
}
private func until(_ what: String, seconds: Double = 15, seen: () -> String = { "" }, _ test: () async -> Bool) async throws {
  let end = Date().addingTimeInterval(seconds)
  while Date() < end { if await test() { return }; try await Task.sleep(for: .milliseconds(30)) }
  struct TimedOut: Error { var what, seen: String }
  throw TimedOut(what: what, seen: seen())
}

@Test(.enabled(if: binary != nil)) func remoteTerminal() async throws {
  let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("prospero-remote-\(UUID().uuidString.prefix(8))")
  let data = folder.appendingPathComponent("daemon"), home = folder.appendingPathComponent("home")
  for path in ["home/work/inner", "home/.hidden", "daemon"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(path), withIntermediateDirectories: true) }
  try text("x").write(to: home.appendingPathComponent("file"))
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: data.path)
  let port = UInt16.random(in: 20000..<40000)
  try text(#"{"port":\#(port),"bind":"127.0.0.1"}"#).write(to: data.appendingPathComponent("config.json"))
  func daemon() throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binary!)
    process.arguments = ["serve", "--data-dir", data.path, "--remote-ws"]
    process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": "/bin/sh", "PROSPERO_RUST_HOME": folder.path, "TMPDIR": NSTemporaryDirectory()]
    process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
    try process.run()
    return process
  }
  func endpoint() -> DaemonEndpoint? { (try? Data(contentsOf: data.appendingPathComponent("connection.json"))).flatMap { try? JSONDecoder().decode(DaemonEndpoint.self, from: $0) } }
  func ready() async -> Bool { if let endpoint = endpoint() { (try? await DaemonClient(endpoint).health()) != nil } else { false } }
  var process = try daemon()
  defer { if process.isRunning { process.terminate(); process.waitUntilExit() }; try? FileManager.default.removeItem(at: folder) }
  try await until("the daemon") { await ready() }

  var host = try RemoteHost(code: await DaemonClient(endpoint()!).pair(name: "test", shell: true, orchestration: false))
  // The daemon offers its addresses on the network; it listens only here.
  host.addrs = ["127.0.0.1"]
  var options = RemoteLink.Options()
  options.platform = "ios"
  let log = Log(), link = RemoteLink(host, options: options, handlers: log.link)
  let top = try await link.folder(RemotePlace())
  #expect(top.folders.contains("work") && !top.folders.contains("file") && top.cwd == home.path + "/" || top.cwd == home.path)
  #expect(try await link.folder(RemotePlace(path: "work")).folders == ["inner"])
  await #expect(throws: RemoteProblem.self) { try await link.folder(RemotePlace(path: "nothing")) }
  #expect(log.state == .online(relay: false))

  let session = try await link.create(in: home.path + "/work")
  #expect(session.cwd.hasSuffix(home.path + "/work"))
  try await until("the list") { log.list[session.id] != nil }
  let local = Log(), endpointNow = try #require(endpoint())
  let mac = TerminalStream(session: session.id, endpoint: { endpointNow }, handlers: local.terminal)
  let initial = TerminalSize(cols: 114, rows: 32), resized = TerminalSize(cols: 101, rows: 33)
  mac.resize(initial)
  mac.open()
  try await until("Mac controller") { local.status.acceptsInput && local.grid == initial }
  let first = Log(), terminal = RemoteTerminal(session: session.id, link: link, handlers: first.terminal)
  let phone = TerminalSize(cols: 91, rows: 27)
  terminal.resize(phone)
  terminal.open()
  try await until("live") { first.status.phase == .live }
  #expect(first.status.canSizePhone && !first.status.phoneSizing && first.grid == initial)
  // A report from the emulator does not count as typing.
  terminal.reply(text("stty size; echo report$((3+2))\r"))
  try await until("the original grid") { first.output.contains("report5") && first.output.contains("32 114") }
  #expect(!local.status.phoneSizing && !first.status.phoneSizing)
  terminal.input(text("stty size; pwd; echo a$((40+2))b\r"))
  try await until("the answer", seconds: 6, seen: { "\(first.output.suffix(600)) \(String(describing: first.grid)) \(session.cwd)" }) { first.output.contains("a42b") && first.output.contains("27 91") && first.grid == TerminalSize(cols: 91, rows: 27) }

  try await until("Mac notice") { first.status.phoneSizing && local.status.phoneSizing && local.status.acceptsInput }
  mac.resize(resized)
  mac.input(text("echo mac$((4+2))\r"))
  try await until("Mac input") { first.output.contains("mac6") }
  #expect(local.grid == phone)
  mac.takeControl()
  try await until("Mac reclaim") { !first.status.phoneSizing && !local.status.phoneSizing && first.grid == resized }
  terminal.input(text("stty size; echo after$((4+3))\r"))
  try await until("no automatic retake") { first.output.contains("after7") && first.output.contains("33 101") }
  terminal.takeControl()
  try await until("explicit phone fit") { first.status.phoneSizing && local.grid == phone }
  terminal.release()
  try await until("phone release") { !local.status.phoneSizing && first.grid == resized }
  await withCheckedContinuation { done in mac.close { done.resume() } }

  terminal.input(text("i=0; while [ $i -lt 60000 ]; do i=$((i+1)); echo \"line $i of many\"; done; echo fin$((1+1))\r"))
  try await until("the flood", seconds: 60) { first.output.contains("fin2") }
  // When it falls behind it gets the screen and what is above it instead; nothing is missing from there on.
  let last = (first.output.components(separatedBy: "\u{1b}c").last ?? "").replacingOccurrences(of: "\u{1b}\\[[?0-9;]*[A-Za-z]", with: "", options: .regularExpression)
  let lines = last.split(whereSeparator: \.isNewline).compactMap { $0.hasPrefix("line ") && $0.contains(" of many") ? Int($0.split(separator: " ")[1]) : nil }
  #expect(lines.count > 1000 && lines.last == 60000 && lines == Array(lines[0]...60000), "\(lines.count) lines from \(lines.first ?? 0) to \(lines.last ?? 0): \(zip(lines, lines.dropFirst()).filter { $1 != $0 + 1 }.prefix(5).map { $0 })")

  // A second view of it sees what is on the screen.
  let second = Log(), other = RemoteTerminal(session: session.id, link: link, handlers: second.terminal)
  other.open()
  try await until("the second view") { second.output.contains("fin2") }
  await withCheckedContinuation { done in other.close { done.resume() } }

  // The daemon restarts; the terminal lives on and comes back without a gap.
  terminal.input(text("sleep 1; echo while$((2+1))away\r"))
  // The shell echoes what is typed, and breaks it where the line is full: a long host name puts that in the middle.
  try await until("typing", seen: { "\(first.status.phase) \(log.history.suffix(4)) \(first.output.suffix(200).debugDescription)" }) { first.output.suffix(400).filter { !$0.isWhitespace }.contains("+1))away") }
  process.terminate(); process.waitUntilExit()
  try await until("noticing") { if case .reconnecting = first.status.phase { true } else { false } }
  process = try daemon()
  try await until("coming back", seconds: 30) { first.status.phase == .live && log.state == .online(relay: false) }
  try await until("what was missed", seen: { String(first.output.suffix(500)) }) { first.output.contains("while3away") }
  terminal.input(text("echo still$((3+1))\r"))
  try await until("input again") { first.output.contains("still4") }

  link.end(session.id)
  try await until("the end") { if case .exited = first.status.phase { log.list[session.id] == nil } else { false } }
  await withCheckedContinuation { done in terminal.close { done.resume() } }

  // Another computer at the same address, and a pairing that was revoked.
  var wrong = host
  wrong.daemonKey = NaClBox.keys().publicKey
  await #expect(throws: RemoteProblem.untrusted) { try await RemoteLink(wrong, handlers: Log().link).connect() }
  wrong = host; wrong.token = "0000000000000000"
  // The daemon says why and hangs up at once. Its reason is read every time, also when it comes with the hanging up.
  for _ in 0..<40 { await #expect(throws: RemoteProblem.unpaired) { try await RemoteLink(wrong, handlers: Log().link).connect() } }
  wrong = host; wrong.port = 1
  await #expect(throws: RemoteProblem.unreachable) { try await RemoteLink(wrong, handlers: Log().link).connect() }
  let client = DaemonClient(endpoint()!)
  try await client.revoke(device: client.devices()[0].id)
  try await until("being turned away") { if case .failed(.unpaired) = log.state { true } else { false } }
  link.disconnect()
}

@Test func remoteScreenAppliesOnlyContiguousPages() throws {
  let log = Log(), link = RemoteLink(try RemoteHost(code: code()), handlers: log.link)
  let terminal = RemoteTerminal(session: "s", link: link, handlers: log.terminal)
  func show(_ message: String) throws {
    terminal.show(try JSONDecoder().decode(RemoteLink.Message.self, from: text(message)))
  }
  try show(#"{"type":"term.snapshot","seq":100,"ansi":"first\u001b[5n","cols":81,"rows":24}"#)
  try show(#"{"type":"term.output","seq":103,"baseSeq":100,"ansi":"\u001b[14tsecond","replay":true}"#)
  try show(#"{"type":"term.output","seq":103,"baseSeq":100,"ansi":"duplicate"}"#)
  try show(#"{"type":"term.output","seq":107,"baseSeq":106,"ansi":"skipped"}"#)
  try show(#"{"type":"term.output","seq":108,"baseSeq":107,"ansi":"stale"}"#)
  #expect(log.output == "\u{18}\u{1b}cfirstsecond")
  #expect(log.grid == TerminalSize(cols: 81, rows: 24))
  try show(#"{"type":"term.snapshot","seq":111,"ansi":"replacement"}"#)
  try show(#"{"type":"term.output","seq":112,"baseSeq":111,"ansi":"live"}"#)
  #expect(log.output.hasSuffix("\u{18}\u{1b}creplacementlive"))
}

// Requires PROSPERO_TEST_NODE (absolute path to node) and the relay's ws dependency.
private let node = ProcessInfo.processInfo.environment["PROSPERO_TEST_NODE"]
@Test(.enabled(if: binary != nil && node != nil)) func remoteRouteSwitch() async throws {
  let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("p-route-\(UUID().uuidString.prefix(6))")
  let data = folder.appendingPathComponent("daemon")
  try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  let port = UInt16.random(in: 20000..<40000)
  try text(#"{"port":\#(port),"bind":"127.0.0.1"}"#).write(to: data.appendingPathComponent("config.json"))
  func route(_ name: String) throws { try text(name).write(to: folder.appendingPathComponent("route"), options: .atomic) }
  func read(_ name: String) -> String? { try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
  try route("silent")
  var env = ["HOME": folder.path, "CFFIXED_USER_HOME": folder.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": "/bin/sh", "PROSPERO_RUST_HOME": folder.path, "TMPDIR": NSTemporaryDirectory()]
  for agent in ["CLAUDE", "CODEX", "PI", "AGY", "OPENCODE", "DEEPSEEK"] { env["PROSPERO_\(agent)_BIN"] = "/usr/bin/false" }
  func run(_ path: String, _ args: [String]) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.currentDirectoryURL = folder
    process.arguments = args
    process.environment = env
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    return process
  }
  let daemon = try run(binary!, ["serve", "--data-dir", data.path, "--remote-ws"])
  defer { if daemon.isRunning { daemon.terminate(); daemon.waitUntilExit() }; try? FileManager.default.removeItem(at: folder) }
  let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("perf/route-switch.mjs")
  let proxy = try run(node!, [fixture.path, String(port)])
  defer { if proxy.isRunning { proxy.terminate(); proxy.waitUntilExit() } }
  try await until("route listeners") { read("ports") != nil && read("daemon/connection.json") != nil }
  let endpoint = try JSONDecoder().decode(DaemonEndpoint.self, from: text(read("daemon/connection.json")!))
  var host = try RemoteHost(code: await DaemonClient(endpoint).pair(name: "Route", shell: true, orchestration: false))
  let ports = read("ports")!.split(separator: " ").compactMap { UInt16($0) }
  try #require(ports.count == 2)
  host.addrs = ["127.0.0.1"]; host.port = ports[1]
  host.relay = .init(url: "ws://127.0.0.1:\(ports[0])", routeId: "test", deviceId: "test", token: "fixture-token")
  var options = RemoteLink.Options()
  options.platform = "ios"; options.persistent = true
  let log = Log(), link = RemoteLink(host, options: options, handlers: log.link)
  defer { link.disconnect() }
  try await link.connect()
  #expect(log.state == .online(relay: true))
  let session = try await link.create(in: folder.path)
  let terminal = RemoteTerminal(session: session.id, link: link, handlers: log.terminal)
  terminal.open()
  try await until("terminal") { log.status.acceptsInput }
  terminal.input(text("stty -echo; echo ready$((40+2))\r"))
  try await until("echo") { log.output.contains("ready42") }

  // A different computer at the old address cannot displace the authenticated one.
  try route("wrong")
  link.wake()
  try await until("probe") { read("probed") != nil }
  _ = try await link.folder(RemotePlace())
  #expect(log.state == .online(relay: true))
  try route("direct")
  link.wake()
  link.wake()
  for index in 0..<30 {
    terminal.input(text("echo \(index) >> received; echo key\(index)\r"))
    try await Task.sleep(for: .milliseconds(17))
  }
  try await until("switching to direct") { log.state == .online(relay: false) && log.output.contains("key29") }
  #expect(log.history == [.connecting, .online(relay: true), .online(relay: false)])
  terminal.input(text("echo direct$((1+3))\r"))
  try await until("direct echo") { log.output.contains("direct4") }
  try route("disconnect")
  try await until("fallback") { log.state == .online(relay: true) && log.status.acceptsInput }
  terminal.input(text("echo relay$((1+3))\r"))
  try await until("relay echo") { log.output.contains("relay4") }
  let old = log.history.count
  try route("drop")
  try await until("relay reconnect") { log.history.count > old && log.state == .online(relay: true) && log.status.acceptsInput }
  terminal.input(text("echo resumed$((1+3))\r"))
  try await until("resumed echo") { log.output.contains("resumed4") }
  #expect(read("received") == (0..<30).map { "\($0)\n" }.joined())

  // An explicit route change can race the previous keystrokes too.
  try route("direct")
  for index in 0..<8 { terminal.input(text("echo \(index) >> manual\r")) }
  link.update(host, way: .direct)
  try await until("manual direct") { log.state == .online(relay: false) && log.status.acceptsInput }
  terminal.input(text("echo directdone$((1+3))\r"))
  try await until("manual echo") { log.output.contains("directdone4") }
  #expect(read("manual") == (0..<8).map { "\($0)\n" }.joined())
  link.update(host, way: .auto)
  link.update(host, way: .relay)
  try await until("latest preference") { log.state == .online(relay: true) && log.status.acceptsInput }

  // Simulate a newer turn arriving on the relay while a direct hello
  // containing the previous revision is in flight.
  try route("silent")
  let phone = await Computer(PairedComputer(host: host))
  await phone.connect()
  try await until("phone over relay") { await phone.state == .online(relay: true) }
  let current = await phone.sessions[session.id]
  var recent = try #require(current)
  recent.revision = .max; recent.agentStateAt = 123456
  var archived = recent
  archived.id = "older-page"; archived.archived = true
  await phone.learn([recent, archived])
  let version = await phone.listVersion
  try route("direct")
  await phone.wake()
  try await until("phone over LAN") { await phone.state == .online(relay: false) }
  let kept = await phone.sessions
  #expect(kept[session.id]?.agentStateAt == 123456 && kept[archived.id] == archived)
  #expect(await phone.listVersion == version)
  await phone.disconnect()

  await withCheckedContinuation { done in terminal.close { done.resume() } }
  link.end(session.id)
  try await until("exited") { log.list[session.id] == nil }
  link.disconnect()
  try await until("offline") { log.state == .idle }
  // A stale LAN entry cannot poison a fresh race either.
  try route("wrong")
  link.update(host, way: .auto)
  try await link.connect()
  #expect(log.state == .online(relay: true))

  var wrong = host
  wrong.id = "another-host"
  link.update(wrong, way: .direct)
  _ = try await link.folder(RemotePlace())
  #expect(log.state == .online(relay: true))
  wrong = host; wrong.token = "invalid-token-000000"
  link.update(wrong, way: .relay)
  try await until("rechecking credentials") { log.state == .failed(.unpaired) }
  link.update(host, way: .relay)
  try await link.connect()
  // Closing during a manual handoff also cancels its timeout.
  link.update(host, way: .direct)
  link.disconnect()
  try await until("closing during switch") { log.state == .idle }
  try await Task.sleep(for: .milliseconds(4200))
  #expect(log.state == .idle)
}
