// A phone without the view. Pairing material arrives on stdin and never goes into the results.
import Foundation
import ProsperoKit

private func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

private struct Failure: Error { let detail: String; init(_ message: String) { detail = message } }

@MainActor private func wait(_ label: String, _ done: () -> Bool) async throws {
  let until = now() + 25_000
  while !done() {
    if now() > until { throw Failure("timeout waiting for \(label)") }
    try await Task.sleep(for: .microseconds(200))
  }
}

private final class Screen: @unchecked Sendable {
  private let lock = NSLock()
  private var bytes = Data(), stamp = 0.0, live = false
  var ready: Bool { lock.withLock { live } }
  var count: Int { lock.withLock { bytes.count } }
  var arrived: Double { lock.withLock { stamp } }
  func clear() { lock.withLock { bytes.removeAll(keepingCapacity: true) } }
  func has(_ text: String) -> Bool { lock.withLock { bytes.suffix(4096).range(of: Data(text.utf8)) != nil } }
  func matches(_ data: Data) -> Bool { lock.withLock { bytes == data } }
  var handlers: TerminalStream.Handlers {
    .init(feed: { part in self.lock.withLock { self.bytes.append(contentsOf: part); self.stamp = now() } },
          grid: { _ in }, status: { state in self.lock.withLock { self.live = state.acceptsInput } })
  }
}

@main @MainActor struct Phone {
  static func mark(_ name: String, _ fields: [String: Any] = [:]) throws {
    var fields = fields; fields["mark"] = name
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: fields) + Data([10]))
    guard readLine() == "next" else { throw Failure("driver closed") }
  }

  static func main() async {
    do { try await run() }
    catch {
      FileHandle.standardError.write(Data("phone: \(error)\n".utf8))
      exit(1)
    }
  }

  private static func run() async throws {
    let args = CommandLine.arguments, mode = args[1], samples = Int(args[2])!
    var host = try RemoteHost(code: readLine() ?? "")
    host.addrs = mode == "relay" ? [] : ["127.0.0.1"]
    host.port = UInt16(args[3])!
    let computer = Computer(PairedComputer(host: host, way: mode == "direct" ? .direct : .auto))
    computer.onFailure = { message in FileHandle.standardError.write(Data("request: \(message)\n".utf8)) }
    let dir = FileManager.default.currentDirectoryPath
    try mark("begin")
    var start = now()
    computer.connect()
    try await wait("hello") { computer.isOnline }
    guard computer.state == .online(relay: mode != "direct") else { throw Failure("unexpected connection") }
    let cold = now() - start, firstQUIC = computer.has("box.lanes.v1")
    if ProcessInfo.processInfo.environment["PROSPERO_BENCH_WAIT_QUIC"] == "1" {
      try await wait("QUIC adoption") { computer.has("box.lanes.v1") }
    }
    try mark("connected", ["cold": cold, "firstQUIC": firstQUIC, "transportReady": now() - start, "quic": computer.has("box.lanes.v1"),
                           "binary": computer.has("box.binary.v1"), "utf8": computer.has("terminal.utf8.v1"), "resume": computer.has("terminal.resume.v1")])
    let workloadVersion = computer.listVersion
    let workloadQUIC = computer.has("box.lanes.v1")
    func verifyRoute() throws {
      guard computer.listVersion == workloadVersion, computer.has("box.lanes.v1") == workloadQUIC,
        computer.state == .online(relay: mode != "direct") else { throw Failure("route changed during workload") }
    }
    var spec = Computer.NewSession(agent: "shell", cwd: dir)
    spec.kind = .pty
    let creating = now()
    let sid = try await computer.create(spec).id, bulkID = try await computer.create(spec).id
    try mark("created", ["createMs": now() - creating])
    let primary = Screen(), flood = Screen()
    let input = computer.terminal(sid, handlers: primary.handlers)
    let output = computer.terminal(bulkID, handlers: flood.handlers)
    defer { computer.end(sid); computer.end(bulkID) }
    input.open(); output.open()
    try await wait("terminals") { primary.ready && flood.ready }
    let launch = Data("exec ./fixture\r".utf8)
    input.input(launch); output.input(Data("exec ./fixture bulk\r".utf8))
    try await wait("PTY programs") { primary.has("STARTED") && flood.has("STARTED") }
    await withCheckedContinuation { done in input.close { done.resume() } }
    primary.clear()
    let terminal = computer.terminal(sid, handlers: primary.handlers)
    try mark("open")
    start = now()
    terminal.open()
    try await wait("first screen") { primary.ready && primary.has("STARTED") }
    try mark("screen", ["terminal": primary.arrived - start])
    start = now()
    let chat = computer.open(args[4])
    var chatEcho = [Double]()
    if ProcessInfo.processInfo.environment["PROSPERO_BENCH_CHAT_ECHO"] == "1" {
      while !chat.loaded && now() - start < 25_000 { chatEcho.append(try await echo(chatEcho.count)) }
    }
    try await wait("chat") { chat.loaded }
    let rows = chat.log.rows(byTurn: true).count
    guard chat.log.items.count == 400, chat.log.seq == 600, rows > 0 else { throw Failure("short snapshot \(rows)") }
    try mark("chat", ["chat": now() - start, "rows": rows, "chatEcho": chatEcho])
    computer.close(chat)
    func echo(_ i: Int) async throws -> Double {
      primary.clear()
      let key = Data([UInt8(97 + i % 26)])
      let sent = now()
      terminal.input(key)
      try await wait("echo \(i)") { primary.count > 0 }
      guard primary.matches(key) else { throw Failure("corrupt/duplicate echo \(i)") }
      return primary.arrived - sent
    }
    _ = try await echo(0)
    try await Task.sleep(for: .milliseconds(150))
    try verifyRoute()
    try mark("keyStart")
    var keys = [Double]()
    for i in 1...samples { keys.append(try await echo(i)) }
    try await Task.sleep(for: .milliseconds(150))
    try verifyRoute()
    try mark("keyEnd", ["keys": keys])
    flood.clear()
    start = now()
    output.input(Data("!".utf8))
    var loaded = [Double]()
    let deadline = now() + 30_000
    repeat {
      if now() > deadline { throw Failure("bulk timed out") }
      loaded.append(try await echo(loaded.count))
    } while !flood.has("BULK-END")
    let elapsed = flood.arrived - start
    let expected = Data((String(repeating: "x", count: 524288) + "BULK-END").utf8)
    try verifyRoute()
    try mark("bulk", ["bulkMs": elapsed, "bulkBytes": flood.count, "exact": flood.matches(expected), "loaded": loaded])
    guard flood.matches(expected) else { throw Failure("bulk data changed") }
    let actions = args.dropFirst(5)
    if actions.contains("stall") {
      // Verify delivery to the PTY separately from seeing the echo. The proxy
      // releases the downlink only after it observes the complete input.
      flood.clear()
      primary.clear()
      try mark("stall")
      output.input(Data("!".utf8))
      try await Task.sleep(for: .milliseconds(100))
      let probe = Data("ABCDEFGHIJKLMNOP".utf8)
      for key in probe { terminal.input(Data([key])) }
      try await wait("stalled output") { flood.has("BULK-END") && primary.count >= probe.count }
      guard primary.matches(probe), flood.matches(expected) else { throw Failure("stalled stream corrupted") }
      try mark("drained")
    }
    await withCheckedContinuation { done in output.close { done.resume() } }
    computer.end(bulkID)
    for (index, action) in actions.filter({ $0 != "stall" }).enumerated() {
      let version = computer.listVersion
      primary.clear()
      start = now()
      let wasQUIC = computer.has("box.lanes.v1")
      try mark(action, [action + "WasQUIC": wasQUIC])
      if ["roam", "address", "hubRestart", "outage"].contains(action) {
        let elapsed = try await echo(18)
        guard computer.listVersion == version, computer.state == .online(relay: mode != "direct"),
          mode == "direct" || (wasQUIC && computer.has("box.lanes.v1")) else {
          throw Failure("transport change reconnected the client")
        }
        try mark(action + "Back", [action + "Ms": now() - start, action + "Echo": elapsed])
        continue
      }
      if action == "loseWS" {
        try await Task.sleep(for: .seconds(6))
        try verifyRoute()
        try mark("loseWSBack", ["survivedEcho": try await echo(18)])
        continue
      }
      if action == "upgrade" || action == "autoUpgrade" {
        guard !computer.has("box.lanes.v1") else { throw Failure("UDP was not blocked") }
        if action == "upgrade" { computer.wake() }
        let probe = Data("ABCDEFGHIJKLMNOP".utf8)
        for key in probe {
          terminal.input(Data([key]))
          try await Task.sleep(for: .milliseconds(17))
        }
        try await wait("upgrade with concurrent writes") { primary.count >= probe.count && computer.has("box.lanes.v1") }
        let upgraded = now() - start
        try await Task.sleep(for: .milliseconds(150))
        guard primary.matches(probe), computer.listVersion == version else { throw Failure("unexpected handoff data") }
        try mark(action + "Back", [action + "Ms": upgraded])
        continue
      }
      if action == "wake" || action == "blackhole" || action == "directUp" { computer.wake() }
      if action == "directUp" {
        try await wait("direct takeover") { computer.state == .online(relay: false) }
      } else {
        try await wait("reconnect") { computer.listVersion > version && computer.state == .online(relay: mode != "direct") && primary.has("RESUME-\(index)") }
      }
      let resumed = now() - start
      if action != "directUp", computer.has("terminal.resume.v1") {
        guard primary.matches(Data("RESUME-\(index)".utf8)) else { throw Failure("replayed output on resume") }
      }
      // A snapshot may still arrive on the new link before the first echo.
      if action == "directUp" { try await Task.sleep(for: .milliseconds(250)) }
      let first = try await echo(8)
      try mark(action + "Back", [action + "Ms": resumed, action + "Echo": first, action + "QUIC": computer.has("box.lanes.v1")])
    }
    await withCheckedContinuation { done in terminal.close { done.resume() } }
    computer.end(sid)
    try await Task.sleep(for: .milliseconds(300))
    computer.disconnect()
    try mark("done")
  }
}
