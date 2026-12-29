import Foundation

/// The sessions a window has shown, for Back and Forward.
public struct Visits: Equatable, Sendable {
  private var items: [String] = []
  private var place = -1
  private static let limit = 100
  public init() {}

  public mutating func visit(_ id: String) {
    guard place < 0 || items[place] != id else { return }
    items.removeSubrange((place + 1)...)
    items.append(id)
    if items.count > Self.limit { items.removeFirst(items.count - Self.limit) }
    place = items.count - 1
  }

  public var current: String? { items.indices.contains(place) ? items[place] : nil }

  /// The nearest one that still exists and is not the current one.
  public func peek(_ step: Int, where exists: (String) -> Bool) -> String? { find(step, exists).map { items[$0] } }
  public mutating func go(_ step: Int, where exists: (String) -> Bool) -> String? {
    guard let next = find(step, exists) else { return nil }
    place = next
    return items[next]
  }
  private func find(_ step: Int, _ exists: (String) -> Bool) -> Int? {
    guard step != 0, items.indices.contains(place) else { return nil }
    var index = place + step
    while items.indices.contains(index) {
      if items[index] != items[place], exists(items[index]) { return index }
      index += step
    }
    return nil
  }
}

/// A result already present on launch, or manually marked unread, is not
/// a fresh notification. Keep its identity even while it is visible or read.
public struct AttentionTracker: Sendable {
  private struct Event: Equatable, Sendable {
    let stamp: Int64
    let waiting: Bool
  }
  private var events: [String: Event]?
  private var notifying: Set<String> = []
  public init() {}

  public mutating func update(
    _ sessions: some Sequence<Session>, readAt: [String: Int64] = [:], visible: Set<String> = []
  ) -> (began: [Session], ended: [String]) {
    var next: [String: Event] = [:], current = Set<String>(), began: [Session] = []
    for session in sessions {
      let id = session.id
      let state = session.attention(readAt: readAt[id], visible: visible.contains(id))
      guard state.waiting || state.finished else { continue }
      let event = Event(stamp: state.stamp, waiting: state.waiting)
      next[id] = event
      guard state.notify else { continue }
      current.insert(id)
      if let events, events[id] != event { began.append(session) }
    }
    let ended = notifying.subtracting(current).sorted()
    events = next
    notifying = current
    return (began, ended)
  }
}

public struct Conversation: Decodable, Identifiable, Hashable, Sendable {
  public var id, title: String
  public var preview: String?
  public var updatedAt: Int64
}

extension AgentKind {
  /// Pi and older terminals need a manual choice. Managed launchers bind their own conversation.
  fileprivate func needsLink(_ kind: Session.Kind, _ title: String, _ nativeSession: NativeSession?) -> Bool {
    guard kind == .pty, ["claude", "codex", "agy", "pi"].contains(rawValue), !title.hasSuffix(" · 登录") else { return false }
    guard let nativeSession else { return true }
    return nativeSession.nativeId == nil && !nativeSession.managed && !["binding", "resuming", "archiving", "failed"].contains(nativeSession.state)
  }
}

extension WireSession {
  public var needsLink: Bool { agent.needsLink(kind, title, nativeSession) }
}

extension Session {
  public var needsLink: Bool { agent.needsLink(kind, title, nativeSession) }
  public var hasEnded: Bool { ["completed", "failed", "cancelled"].contains(status.rawValue) }
}

extension DaemonClient {
  public func conversations(for session: String, matching query: String) async throws -> [Conversation] {
    try await get("/v1/sessions/\(session)/native-candidates", ["query": query], timeout: 30)
  }
  public func shutdown() async throws { _ = try await send("POST", "/v1/shutdown", body: [String: String](), timeout: 3) }
}

// A phone has no daemon of its own to start.
#if os(macOS)
/// Runs the bundled daemon when nothing else does.
@MainActor
public final class DaemonProcess {
  public enum State: Equatable, Sendable { case idle, starting, failed(String) }
  public private(set) var state = State.idle { didSet { if state != oldValue { onChange?(state) } } }
  public var onChange: ((State) -> Void)?
  public let binary: URL?
  private let folder: URL
  private let locate: @Sendable () -> DaemonEndpoint?
  private var child: Process?
  private var busy = false
  private var failures = 0
  private var retry = Date.distantPast
  private static let agent = "ai.prospero.daemon.rust"

  public init(folder: URL, binary: URL?, locate: @escaping @Sendable () -> DaemonEndpoint?) {
    self.folder = folder
    self.binary = binary.flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
    self.locate = locate
  }

  public var owned: Bool { child?.isRunning == true }
  /// The user stopped it, so it is not started again by itself.
  public private(set) var halted = false

  /// Lets the daemon save its state; its terminals keep running.
  public func halt() async {
    guard owned, !busy, let child else { return }
    busy = true
    halted = true
    if let endpoint = locate() { try? await DaemonClient(endpoint).shutdown() }
    for _ in 0..<80 where child.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
    if child.isRunning { child.terminate() }
    self.child = nil
    state = .idle
    busy = false
  }

  /// Starts the daemon unless one answers. A second one is harmless: the data
  /// folder is locked, so it ends at once. Repeated failures wait longer.
  public func ensure(now: Bool = false) async {
    guard !busy, !owned, now || Date() >= retry else { return }
    busy = true
    halted = false
    defer { busy = false }
    if let endpoint = locate(), (try? await DaemonClient(endpoint).health()) != nil { state = .idle; return }
    if launchAgentOwnsFolder {
      // launchd keeps it running; a second copy here would fight over the folder.
      state = .starting
      _ = await Self.run("/bin/launchctl", ["kickstart", "gui/\(getuid())/\(Self.agent)"], seconds: 5)
    } else {
      guard let binary else { return }
      state = .starting
      do { try await launch(binary) } catch { return fail(error.localizedDescription) }
    }
    for _ in 0..<200 {
      if let endpoint = locate(), (try? await DaemonClient(endpoint).health()) != nil { state = .idle; failures = 0; return }
      if let child, !child.isRunning { return fail(lastWords ?? "exit \(child.terminationStatus)") }
      try? await Task.sleep(for: .milliseconds(100))
    }
    fail("timeout")
  }

  private func fail(_ reason: String) {
    child = child?.isRunning == true ? child : nil
    failures += 1
    retry = Date().addingTimeInterval(min(60, pow(2, Double(failures))))
    state = .failed(reason)
  }

  /// Sessions keep running: their terminals belong to a process of their own.
  public func restart() async {
    guard !busy, let endpoint = locate() else { return await ensure(now: true) }
    busy = true
    state = .starting
    let client = DaemonClient(endpoint)
    try? await client.shutdown()
    for _ in 0..<80 where locate() == endpoint || owned { try? await Task.sleep(for: .milliseconds(100)) }
    busy = false
    await ensure(now: true)
  }

  /// Ends only a daemon that this app started.
  public func stop() { if owned { child?.terminate() }; child = nil }

  /// Neither the login-shell lookup nor the daemon needs the Mac signing configuration.
  nonisolated private static var childEnvironment: [String: String] {
    ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("PROSPERO_APNS_") }
  }

  private func launch(_ binary: URL) async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let process = Process()
    process.executableURL = binary
    process.arguments = ["serve", "--data-dir", folder.path, "--remote-ws"]
    var environment = Self.childEnvironment
    let path = await Self.loginPath(environment)
    environment["PATH"] = Self.join([binary.deletingLastPathComponent().path, path ?? "", environment["PATH"] ?? "", Self.usual, "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"])
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    FileManager.default.createFile(atPath: logFile.path, contents: nil, attributes: [.posixPermissions: 0o600])
    // Appending, so the file can be emptied while the daemon writes to it.
    let descriptor = open(logFile.path, O_WRONLY | O_APPEND | O_CLOEXEC)
    guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
    let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    process.standardOutput = output
    process.standardError = output
    try process.run()
    child = process
  }

  private var logFile: URL { folder.appendingPathComponent("app-launch.log") }
  private var lastWords: String? { Self.tail([logFile], bytes: 2000).split(separator: "\n").last.map { String($0.prefix(300)) } }

  /// What the daemon printed: its last 500 lines, without secrets.
  public var log: String { LogText.clean(Self.tail(logFiles, bytes: 1 << 20)) }
  public func clearLog() throws {
    for file in logFiles where FileManager.default.fileExists(atPath: file.path) { try FileHandle(forWritingTo: file).truncate(atOffset: 0) }
  }
  private var logFiles: [URL] {
    guard launchAgentOwnsFolder, let plist = NSDictionary(contentsOf: Self.agentFile) else { return [logFile] }
    var seen = Set<String>()
    return ["StandardOutPath", "StandardErrorPath"].compactMap { plist[$0] as? String }.filter { seen.insert($0).inserted }.map { URL(fileURLWithPath: $0) }
  }
  private static func tail(_ files: [URL], bytes: UInt64) -> String {
    files.compactMap { file in
      guard let handle = try? FileHandle(forReadingFrom: file), let end = try? handle.seekToEnd() else { return nil }
      try? handle.seek(toOffset: end > bytes ? end - bytes : 0)
      return (try? handle.readToEnd()).map { String(decoding: $0, as: UTF8.self) }
    }.joined(separator: "\n")
  }
  private static var agentFile: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(agent).plist") }

  private var launchAgentOwnsFolder: Bool {
    guard let plist = NSDictionary(contentsOf: Self.agentFile), let arguments = plist["ProgramArguments"] as? [String] else { return false }
    let ours = Set([folder.path, folder.resolvingSymlinksInPath().path])
    return arguments.contains { ours.contains($0) || ours.contains(URL(fileURLWithPath: $0).resolvingSymlinksInPath().path) }
  }

  /// The daemon that answers is not the file that came with this app: another
  /// copy, or one that was started before the app was replaced.
  public var isOutdated: Bool {
    guard let binary, !owned, let pid = locate()?.pid else { return false }
    var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN)), info = proc_bsdinfo()
    guard proc_pidpath(pid, &path, UInt32(path.count)) > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return false }
    let running = URL(fileURLWithPath: String(decoding: path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
    guard running.resolvingSymlinksInPath() == binary.resolvingSymlinksInPath() else { return true }
    let added = try? URL(fileURLWithPath: binary.path).resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
    return max(added?.creationDate ?? .distantPast, added?.contentModificationDate ?? .distantPast).timeIntervalSince1970 > Double(info.pbi_start_tvsec) + 1
  }

  /// Where agents are installed by tools that only interactive shells know.
  private static var usual: String {
    [".local/bin", ".local/share/mise/shims", ".mise/shims", ".volta/bin", ".bun/bin", ".cargo/bin"].map { NSHomeDirectory() + "/" + $0 }.joined(separator: ":")
  }

  /// Apps opened from the Dock do not get the user's PATH, where the agents are.
  /// Marked, because startup files may print things of their own.
  nonisolated static func loginPath(_ environment: [String: String]) async -> String? {
    let mark = "<<prospero-path>>"
    let text = await run(environment["SHELL"] ?? "/bin/zsh", ["-lc", "printf '\(mark)%s\\n' \"$PATH\""], seconds: 5)
    return text?.split(separator: "\n").last { $0.hasPrefix(mark) }.map { String($0.dropFirst(mark.count)) }
  }

  nonisolated static func join(_ paths: [String]) -> String {
    var seen = Set<Substring>()
    return paths.flatMap { $0.split(separator: ":") }.filter { seen.insert($0).inserted }.joined(separator: ":")
  }

  nonisolated static func run(_ tool: String, _ arguments: [String], seconds: Double) async -> String? {
    await withCheckedContinuation { done in
      DispatchQueue.global().async {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.environment = childEnvironment
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return done.resume(returning: nil) }
        let limit = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: limit)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        limit.cancel()
        done.resume(returning: String(decoding: data, as: UTF8.self))
      }
    }
  }
}
#endif
