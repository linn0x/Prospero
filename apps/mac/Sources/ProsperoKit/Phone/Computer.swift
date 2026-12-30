import Foundation
import Observation

/// What a computer refused, in its own words.
public struct WireFailure: Error, LocalizedError, Equatable, Sendable {
  public var code, message: String
  public var reason: String?
  public init(code: String = "", message: String, reason: String? = nil) { self.code = code; self.message = message; self.reason = reason }
  public var errorDescription: String? { message }
}

/// One conversation as it arrives, for the view that shows it.
@MainActor @Observable public final class ChatFeed {
  public let sid: String
  public private(set) var log = ChatLog()
  /// Something of it has arrived.
  public private(set) var loaded = false
  /// A message of the user that the computer has not sent back yet.
  public struct Sending: Identifiable, Equatable, Sendable {
    public let id: String
    public var text: String
    public var pictures: Int
    public var failure: String?
    /// How many messages of the user were there before it.
    var after: Int
    var at = Date()
  }
  /// What the user sent and is on its way, or waits for the connection.
  public private(set) var sending: [Sending] = []
  var viewers = 0
  init(sid: String) { self.sid = sid }
  private var said: [String] { log.items.compactMap { if $0.agentId == nil, case .user(let text, _) = $0.body { text } else { nil } } }
  func reset(_ events: [ChatEvent], seq: Int64) {
    log.reset(events, seq: seq); loaded = true
    guard !sending.isEmpty else { return }
    // Each message that came back answers one that was sent, the oldest first.
    var said = said
    sending.removeAll { one in
      guard one.failure == nil else { return false }
      guard let place = said.indices.dropFirst(one.after).first(where: { said[$0] == one.text }) else { return false }
      said[place] = "\u{0}"
      return true
    }
  }
  func add(_ event: ChatEvent, seq: Int64) {
    guard seq > log.seq else { return }
    log.apply(event)
    log.seq = seq
    loaded = true
    if event.kind == "user.message", event.agentId == nil { arrived(ChatLog.withoutMemory(event.text ?? "")) }
  }
  func sent(_ text: String, pictures: Int, id: String) { sending.append(Sending(id: id, text: text, pictures: pictures, after: said.count)) }
  func failed(_ id: String, reason: String) {
    if let index = sending.firstIndex(where: { $0.id == id }) { sending[index].failure = reason }
  }
  public func dismissFailure(_ id: String) { sending.removeAll { $0.id == id && $0.failure != nil } }
  /// It came back, was put in the session's queue, or was lost: it is no longer on its way.
  func arrived(_ text: String) { if let place = sending.firstIndex(where: { $0.failure == nil && $0.text == text }) { sending.remove(at: place) } }
  /// What got no answer for a while is not waited for any longer.
  func forgetOld() { let limit = Date().addingTimeInterval(-30); sending.removeAll { $0.at < limit } }
  func output(_ call: String, _ text: String, truncated: Bool) { log.output(call, text, truncated: truncated) }
}

/// A paired computer and the connection to it.
@MainActor @Observable public final class Computer: Identifiable {
  public nonisolated let id: String
  public private(set) var paired: PairedComputer
  public private(set) var state = RemoteLink.State.idle
  /// Milliseconds a question takes to come back.
  public private(set) var latency: Int?
  public private(set) var info: HostInfo?
  public private(set) var capabilities: Set<String> = []
  public private(set) var sessions: [String: WireSession] = [:]
  // Cursors describe the list from one hello. Both archive views share the same pages.
  public private(set) var listVersion = 0
  public private(set) var readingArchive = false
  public private(set) var readArchive = false
  private var archiveCursor: String?
  public var hasMoreArchive: Bool { isOnline && has("session.lifecycle.v1") && (!readArchive || archiveCursor != nil) }
  /// The assistants, as last pushed.
  public private(set) var bots: [Bot]?
  public private(set) var orchestration: JSON?
  /// What waits for the connection to come back.
  public private(set) var queued = 0
  /// The address that worked, to be kept.
  public var onFailure: ((String) -> Void)?
  public var onRoute: ((String) -> Void)?

  @ObservationIgnored private var link: RemoteLink
  @ObservationIgnored private var feeds: [String: ChatFeed] = [:]
  @ObservationIgnored private var outbox: [[String: JSON]] = []
  @ObservationIgnored private let platform: String

  public init(_ paired: PairedComputer, platform: String = "ios") {
    id = paired.id
    self.paired = paired
    self.platform = platform
    link = RemoteLink(paired.host, handlers: .init(state: { _ in }, sessions: { _ in }))
    link = makeLink()
  }

  private func makeLink() -> RemoteLink {
    var options = RemoteLink.Options()
    options.platform = platform; options.way = paired.way; options.persistent = true; options.measured = true
    var handlers = RemoteLink.Handlers(state: { [weak self] state in DispatchQueue.main.async { MainActor.assumeIsolated { self?.changed(state) } } }, sessions: { _ in })
    handlers.message = { [weak self] type, data in
      guard Push.wanted.contains(type), let push = try? JSONDecoder().decode(Push.self, from: data) else { return }
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(push) } }
    }
    handlers.latency = { [weak self] value in DispatchQueue.main.async { MainActor.assumeIsolated { self?.latency = value } } }
    handlers.failure = { [weak self] sid, request, reason in
      Task { @MainActor in
        if let sid, let request { self?.feeds[sid]?.failed(request, reason: reason) }
        self?.onFailure?(reason)
      }
    }
    handlers.route = { [weak self] address in DispatchQueue.main.async { MainActor.assumeIsolated { if let address { self?.onRoute?(address) } } } }
    return RemoteLink(paired.host, options: options, handlers: handlers)
  }

  // MARK: Connection

  public var isOnline: Bool { state.isOnline }
  public func has(_ capability: String) -> Bool { capabilities.contains(capability) }

  public func connect() { Task { try? await link.connect() } }
  public func disconnect() { link.disconnect() }
  public func wake() { link.wake() }

  /// After its addresses, relay or way of connecting changed.
  public func update(_ next: PairedComputer) {
    guard next.id == id, next != paired else { return }
    let reconnect = next.requiresReconnect(from: paired)
    paired = next
    guard reconnect else { return }
    state = .connecting
    latency = nil
    link.update(next.host, way: next.way)
  }

  private func changed(_ next: RemoteLink.State) {
    state = next
    guard next.isOnline else { latency = nil; return }
    for feed in feeds.values where feed.viewers > 0 { attach(feed) }
    let waiting = outbox
    outbox = []; queued = 0
    for message in waiting { link.post(message) }
  }

  /// The messages that come without being asked for.
  private struct Push: Decodable, Sendable {
    static let wanted: Set<String> = ["hello.ok", "session.state", "agent.event", "chat.snapshot", "tool.output", "bots.changed", "orchestration.snapshot",
      "session.create.result", "session.lifecycle.result", "session.fork.result"]
    enum Key: String, CodingKey { case type, sid, evSeq, body, events, session, sessions, host, callId, output, truncated, bots, snapshot }
    var type: String
    var sid, callId, output: String?
    var evSeq: Int64?
    var truncated: Bool?
    var body: ChatEvent?
    var events: [ChatEvent]?
    var session: WireSession?
    var sessions: [WireSession]?
    var host: HostInfo?
    var bots: [Bot]?
    var snapshot: JSON?
    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: Key.self)
      func read<Value: Decodable>(_ key: Key) -> Value? { try? fields.decodeIfPresent(Value.self, forKey: key) }
      type = try fields.decode(String.self, forKey: .type)
      sid = read(.sid); callId = read(.callId); output = read(.output); evSeq = read(.evSeq); truncated = read(.truncated)
      session = read(.session); host = read(.host); snapshot = type == "orchestration.snapshot" ? read(.snapshot) : nil
      if type == "agent.event" { body = read(.body) }
      if type == "chat.snapshot" { events = (read(.events) as Readable<ChatEvent>?)?.items }
      if type == "hello.ok" { sessions = (read(.sessions) as Readable<WireSession>?)?.items }
      if type == "bots.changed" { bots = (read(.bots) as Readable<Bot>?)?.items }
    }
  }

  private func receive(_ push: Push) {
    switch push.type {
    case "hello.ok":
      info = push.host
      capabilities = Set(push.host?.capabilities ?? [])
      // A seamless relay-to-LAN handoff keeps the same daemon and list.
      // It can deliver an older hello after a newer session update from
      // the relay. Keep loaded archive pages and monotonic turn stamps.
      if state.isOnline {
        for next in push.sessions ?? [] {
          if let old = sessions[next.id], (next.revision ?? -1) <= (old.revision ?? -1) { continue }
          note(next)
        }
        return
      }
      listVersion &+= 1
      archiveCursor = nil; readingArchive = false; readArchive = false
      sessions = Dictionary((push.sessions ?? []).map { ($0.id, $0) }) { $1 }
    case "session.state", "session.create.result", "session.lifecycle.result", "session.fork.result":
      if let session = push.session { note(session) }
    case "agent.event":
      if let sid = push.sid, let body = push.body, let seq = push.evSeq { feeds[sid]?.add(body, seq: seq) }
    case "chat.snapshot":
      if let sid = push.sid, let events = push.events { feeds[sid]?.reset(events, seq: push.evSeq ?? 0) }
    case "tool.output":
      if let sid = push.sid, let call = push.callId { feeds[sid]?.output(call, push.output ?? "", truncated: push.truncated == true) }
    case "bots.changed": if let bots = push.bots { self.bots = bots }
    case "orchestration.snapshot": orchestration = push.snapshot
    default: break
    }
  }

  /// A later state replaces an earlier one, never the other way round.
  private func note(_ session: WireSession) {
    if let old = sessions[session.id], let known = old.revision, let new = session.revision, new < known { return }
    sessions[session.id] = session
    // What waits for the turn to end is shown as waiting, not as on its way.
    if let feed = feeds[session.id], !feed.sending.isEmpty { session.messageQueue?.forEach { feed.arrived($0.text) } }
  }
  public func forget(_ sid: String) { sessions[sid] = nil }
  public func learn(_ found: [WireSession]) { found.forEach(note) }

  // MARK: Sending

  /// Sends now, or keeps what the user decided until the connection is back.
  /// Only the last fifty are kept, and never what is typed into a terminal.
  private func post(_ type: String, _ fields: [String: JSON?] = [:], keep: Bool = true) {
    let message = (["type": .string(type)] as [String: JSON?]).merging(fields) { $1 }.compactMapValues { $0 }
    guard isOnline else {
      if keep { hold(message) }
      return
    }
    link.post(message) { [weak self] in
      guard keep else { return }
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.hold(message) } }
    }
  }
  private func hold(_ message: [String: JSON]) {
    outbox.append(message)
    if outbox.count > 50 {
      let lost = outbox.removeFirst()
      let reason = "离线队列已满，最早的操作未发送。"
      if let sid = lost["sid"]?.string, let request = lost["requestId"]?.string { feeds[sid]?.failed(request, reason: reason) }
      onFailure?(reason)
    }
    queued = outbox.count
  }

  private struct Refusal: Decodable {
    var ok: Bool?
    var error: JSON?
    var code, reason, message: String?
  }

  private func ask<Value: Decodable>(_ type: String, _ fields: [String: JSON?] = [:], answer: Set<String>, sid: String? = nil, path: String? = nil, byTypeAlone: Bool = false, seconds: Double = 15) async throws -> Value {
    var message = (["type": .string(type)] as [String: JSON?]).merging(fields) { $1 }.compactMapValues { $0 }
    // Answers with neither a session nor a path are told apart by a requestId, which the link adds.
    let scoped = message["requestId"] == nil && (sid != nil || path != nil)
    if let sid { message["sid"] = .string(sid) }
    if let path { message["path"] = .string(path) }
    let data = try await link.ask(message, answer: .init(answer, sid: scoped ? sid : nil, path: scoped ? path : nil, byTypeAlone: byTypeAlone), seconds: seconds)
    if let refusal = try? JSONDecoder().decode(Refusal.self, from: data), refusal.ok == false {
      let text = refusal.error?.string ?? refusal.error?["message"]?.string ?? refusal.message ?? ""
      throw WireFailure(code: refusal.code ?? refusal.error?["code"]?.string ?? "", message: text, reason: refusal.reason)
    }
    return try JSONDecoder().decode(Value.self, from: data)
  }
  /// For questions whose answer says which session it is for but not which question.
  private func ask<Value: Decodable>(_ type: String, _ fields: [String: JSON?] = [:], answer: Set<String>, of sid: String, path: String? = nil, seconds: Double = 15) async throws -> Value {
    try await ask(type, fields, answer: answer, sid: sid, path: path, seconds: seconds)
  }
  private func asked<Value: Decodable>(_ type: String, _ fields: [String: JSON?] = [:], answer: Set<String>, seconds: Double = 15) async throws -> Value {
    try await ask(type, fields.merging(["requestId": .string(UUID().uuidString.lowercased())]) { $1 }, answer: answer, seconds: seconds)
  }
  private struct Nothing: Decodable {}

  // MARK: Sessions

  public struct NewSession: Sendable {
    public var agent: String
    public var kind = Session.Kind.structured
    public var cwd: String
    public var accountId, approvalPolicy, mode, model, effort, agentPreset, command, goal: String?
    public var resume: (id: String, title: String?, fork: Bool)?
    public var cols = 100, rows = 30
    public init(agent: String, cwd: String) { self.agent = agent; self.cwd = cwd }
  }
  private struct Made: Decodable { var session: WireSession? }

  public func create(_ new: NewSession) async throws -> WireSession {
    var fields: [String: JSON?] = ["agent": .string(new.agent), "kind": .string(new.kind.rawValue), "cwd": .string(new.cwd), "cols": .int(Int64(new.cols)), "rows": .int(Int64(new.rows))]
    for (key, value) in [("accountId", new.accountId), ("approvalPolicy", new.approvalPolicy), ("mode", new.mode), ("model", new.model), ("effort", new.effort), ("agentPreset", new.agentPreset),
      ("command", new.command), ("goal", new.goal)] { fields[key] = value.map(JSON.string) }
    if let resume = new.resume {
      var value: [String: JSON] = ["id": .string(resume.id)]
      value["title"] = resume.title.map(JSON.string)
      if resume.fork { value["fork"] = true }
      fields["resume"] = .object(value)
    }
    let made: Made = try await asked("session.create", fields, answer: ["session.create.result"], seconds: 200)
    guard let session = made.session else { throw WireFailure(message: "") }
    note(session)
    return session
  }

  private struct Lifecycle: Decodable { var session: WireSession?; var conversations: [ResumableConversation]? }
  @discardableResult public func archive(_ sid: String, native: String? = nil) async throws -> WireSession? { try await lifecycle("session.archive", sid, ["nativeId": native.map(JSON.string)]).session }
  @discardableResult public func resume(_ sid: String, native: String? = nil) async throws -> WireSession? { try await lifecycle("session.resume", sid, ["nativeId": native.map(JSON.string)]).session }
  public func nativeCandidates(_ sid: String, query: String) async throws -> [ResumableConversation] { try await lifecycle("session.native-candidates", sid, ["query": .string(query)]).conversations ?? [] }
  private func lifecycle(_ type: String, _ sid: String, _ more: [String: JSON?] = [:]) async throws -> Lifecycle {
    let done: Lifecycle = try await asked(type, more.merging(["sid": .string(sid)]) { $1 }, answer: ["session.lifecycle.result"], seconds: 60)
    if let session = done.session { note(session) }
    return done
  }
  public func fork(_ sid: String) async throws -> WireSession {
    let made: Made = try await asked("session.fork", ["sid": .string(sid)], answer: ["session.fork.result"], seconds: 60)
    guard let session = made.session else { throw WireFailure(message: "") }
    note(session)
    return session
  }
  public func moreArchive() async throws {
    guard hasMoreArchive, !readingArchive else { return }
    let version = listVersion
    readingArchive = true
    defer { if listVersion == version { readingArchive = false } }
    do {
      let page = try await history(after: archiveCursor)
      guard listVersion == version else { return }
      archiveCursor = page.next; readArchive = true
    } catch {
      if listVersion == version, isOnline { throw error }
    }
  }
  private struct History: Decodable { var sessions: Readable<WireSession>; var nextCursor: String? }
  public func history(after cursor: String? = nil) async throws -> (sessions: [WireSession], next: String?) {
    let version = listVersion
    let page: History = try await asked("session.history", ["cursor": cursor.map(JSON.string)], answer: ["session.history.result"], seconds: 30)
    if version == listVersion { page.sessions.items.forEach(note) }
    return (page.sessions.items, page.nextCursor)
  }
  public func interrupt(_ sid: String) { post("session.interrupt", ["sid": .string(sid)]) }
  public func end(_ sid: String) { post("session.kill", ["sid": .string(sid)]) }
  public func setPolicy(_ sid: String, _ policy: String) { post("approval.policy.set", ["sid": .string(sid), "policy": .string(policy)]) }

  private struct Conversations: Decodable { var conversations: Readable<ResumableConversation>; var error: String? }
  public func conversations(agent: String, account: String?, query: String) async throws -> [ResumableConversation] {
    let found: Conversations = try await asked("conversation.search", ["agent": .string(agent), "accountId": account.map(JSON.string), "query": .string(query), "limit": 50], answer: ["conversation.results"], seconds: 30)
    if let error = found.error, found.conversations.items.isEmpty { throw WireFailure(message: error) }
    return found.conversations.items
  }

  // MARK: Conversations

  /// The conversation of a session, kept up to date while someone looks at it.
  public func open(_ sid: String) -> ChatFeed {
    let feed = feeds[sid] ?? ChatFeed(sid: sid)
    feeds[sid] = feed
    feed.viewers += 1
    if feed.viewers == 1, isOnline { attach(feed) }
    return feed
  }
  public func close(_ feed: ChatFeed) {
    feed.viewers = max(0, feed.viewers - 1)
    guard feed.viewers == 0 else { return }
    if isOnline { feed.forgetOld() }
    post("session.detach", ["sid": .string(feed.sid)], keep: false)
    // A few are kept so that going back is instant; the rest are read again.
    if feeds.count > 12, let old = feeds.values.first(where: { $0.viewers == 0 && $0.sid != feed.sid }) { feeds[old.sid] = nil }
  }
  private func attach(_ feed: ChatFeed) {
    post("session.attach", ["sid": .string(feed.sid), "lastSeq": feed.log.seq > 0 ? .int(feed.log.seq) : nil], keep: false)
  }

  public struct Picture: Sendable {
    public var mimeType: String
    public var data: Data
    public var name: String?
    public init(mimeType: String, data: Data, name: String? = nil) { self.mimeType = mimeType; self.data = data; self.name = name }
  }
  /// `delivery` is "auto", "queue" (after this turn) or "steer" (into this turn).
  public func send(_ sid: String, _ text: String, pictures: [Picture] = [], delivery: String? = nil) {
    let attachments: JSON? = pictures.isEmpty ? nil : .list(pictures.map { picture in
      var value: [String: JSON] = ["mimeType": .string(picture.mimeType), "dataB64": .string(picture.data.base64EncodedString())]
      value["name"] = picture.name.map(JSON.string)
      return .object(value)
    })
    let request = UUID().uuidString.lowercased()
    feeds[sid]?.sent(text, pictures: pictures.count, id: request)
    post("chat.send", ["requestId": .string(request), "sid": .string(sid), "text": .string(text), "attachments": attachments, "delivery": delivery.map(JSON.string)])
  }
  public func unqueue(_ sid: String, _ id: String) { post("chat.queue.remove", ["sid": .string(sid), "queueId": .string(id)]) }
  public func steer(_ sid: String, queued id: String) { post("chat.queue.guide", ["sid": .string(sid), "queueId": .string(id)]) }
  /// "once" or "reject".
  public func answer(_ sid: String, permission: String, _ reply: String) { post("permission.respond", ["sid": .string(sid), "reqId": .string(permission), "reply": .string(reply)]) }
  public func answer(_ sid: String, question: String, _ answers: [QuestionAnswer], cancelled: Bool = false) {
    let list = JSON.list(answers.map { .object(["questionId": .string($0.questionId), "values": .list($0.values.map(JSON.string))]) })
    post("question.respond", ["sid": .string(sid), "reqId": .string(question), "answers": list, "cancelled": cancelled ? true : nil])
  }
  public func tell(_ sid: String, subagent: String, _ text: String) { post("subagent.send", ["sid": .string(sid), "subagentId": .string(subagent), "text": .string(text)]) }
  private struct SubagentHistory: Decodable { var events: Readable<ChatEvent>; var subagent: SubagentInfo? }
  /// A sub-agent's own history together with what the computer knows of it now.
  public func snapshot(_ sid: String, subagent: String) async throws -> (info: SubagentInfo?, events: [ChatEvent]) {
    let found: SubagentHistory = try await asked("subagent.history.get", ["sid": .string(sid), "subagentId": .string(subagent)], answer: ["subagent.history.result"])
    return (found.subagent, found.events.items)
  }
  public func history(_ sid: String, subagent: String) async throws -> [ChatEvent] {
    let found: SubagentHistory = try await asked("subagent.history.get", ["sid": .string(sid), "subagentId": .string(subagent)], answer: ["subagent.history.result"])
    return found.events.items
  }
  /// The whole output of a tool arrives in the conversation.
  public func wantOutput(_ sid: String, call: String) { post("tool.output.get", ["sid": .string(sid), "callId": .string(call)], keep: false) }

  private struct Chunk: Decodable { var dataB64: String; var total: Int; var eof: Bool; var mimeType: String? }
  /// A picture the user sent, read back from the computer.
  public func picture(_ sid: String, message: String, attachment: String) async throws -> Data {
    var data = Data()
    while data.count <= 8 << 20 {
      let chunk: Chunk = try await asked("chat.attachment.get", ["sid": .string(sid), "msgId": .string(message), "attachmentId": .string(attachment), "offset": .int(Int64(data.count)), "length": .int(192 << 10)],
        answer: ["chat.attachment.chunk"])
      guard let part = Data(base64Encoded: chunk.dataB64) else { throw WireFailure(message: "") }
      data += part
      if chunk.eof || part.isEmpty { return data }
    }
    throw WireFailure(code: "too_large", message: "")
  }

  // MARK: Models and modes

  public struct Models: Decodable, Sendable {
    public var models: [AgentModel]
    public var presets: [AgentPreset]?
    public var currentModel, currentEffort, currentPreset, error: String?
    public init(models: [AgentModel] = []) { self.models = models }
  }
  public func launchModels(agent: String, account: String?) async throws -> Models {
    try await asked("launch.models.get", ["agent": .string(agent), "accountId": account.map(JSON.string)], answer: ["launch.models"], seconds: 30)
  }
  public func models(_ sid: String) async throws -> Models { try await asked("agent.models.get", ["sid": .string(sid)], answer: ["agent.models"], seconds: 30) }
  public struct Modes: Decodable, Sendable {
    public var modes: [AgentMode]
    public var currentMode: String?
    public init(modes: [AgentMode] = []) { self.modes = modes }
  }
  public func modes(_ sid: String) async throws -> Modes { try await asked("agent.modes.get", ["sid": .string(sid)], answer: ["agent.modes"], seconds: 30) }
  public struct Controlled: Decodable, Sendable { public var ok: Bool; public var message, currentModel, currentEffort, currentMode: String? }
  private func control(_ type: String, _ sid: String, _ more: [String: JSON?] = [:]) async throws -> Controlled {
    let done: Controlled = try await asked(type, more.merging(["sid": .string(sid)]) { $1 }, answer: ["agent.control.result"], seconds: 200)
    return done
  }
  @discardableResult public func setModel(_ sid: String, _ model: String, effort: String?) async throws -> Controlled { try await control("agent.model.set", sid, ["model": .string(model), "effort": effort.map(JSON.string)]) }
  @discardableResult public func setMode(_ sid: String, _ mode: String) async throws -> Controlled { try await control("agent.mode.set", sid, ["mode": .string(mode)]) }
  @discardableResult public func compact(_ sid: String) async throws -> Controlled { try await control("agent.compact", sid) }

  public func usage(_ sid: String? = nil) async throws -> WireUsage {
    try await ask("usage.get", ["sid": sid.map(JSON.string)], answer: ["usage.result"], byTypeAlone: true, seconds: 30)
  }

  // MARK: Accounts, model sources, assistants

  /// `kind` is the message, such as "agent.accounts.list" or "agent.account.rename".
  public func account(_ kind: String, _ body: [String: JSON?] = [:], seconds: Double = 45) async throws -> AccountResult {
    try await asked(kind, body, answer: ["agent.accounts.result"], seconds: seconds)
  }
  public func sources(_ action: SourceAction) async throws -> SourceResult {
    let result: SourceResult = try await asked("model.source.action", ["action": action.json], answer: ["model.source.result"], seconds: 45)
    guard result.ok else { throw result.error ?? FeatureError(code: "storage", message: "") }
    return result
  }
  @discardableResult public func bot(_ kind: String, _ fields: [String: JSON?] = [:]) async throws -> BotResult {
    let action = (["kind": .string(kind)] as [String: JSON?]).merging(fields) { $1 }.compactMapValues { $0 }
    let result: BotResult = try await asked("bot.action", ["action": .object(action)], answer: ["bot.result"], seconds: kind == "list" ? 15 : 60)
    guard result.ok else { throw result.error ?? FeatureError(code: "", message: "") }
    if let all = result.bots { bots = all }
    else if let one = result.bot, let place = bots?.firstIndex(where: { $0.id == one.id }) { bots?[place] = one }
    return result
  }
  /// Any orchestration request; `type` without the "orchestration." before it.
  public func orchestrate(_ type: String, _ fields: [String: JSON?] = [:], answer: Set<String> = ["orchestration.snapshot"], seconds: Double = 30) async throws -> JSON {
    try await asked("orchestration." + type, fields, answer: answer, seconds: seconds)
  }
  /// The snapshot after an orchestration request. The daemon's answer names no
  /// question, so it is told by its type; a refusal arrives as an error.
  @discardableResult public func orchestrating(_ type: String = "snapshot", _ fields: [String: JSON?] = [:], seconds: Double = 30) async throws -> JSON? {
    let reply: JSON = try await ask("orchestration." + type, fields, answer: ["orchestration.snapshot"], byTypeAlone: true, seconds: seconds)
    if let snapshot = reply["snapshot"] { orchestration = snapshot }
    return reply["snapshot"]
  }

  // MARK: Folders, files, Git

  public func folder(_ place: RemotePlace) async throws -> RemoteFolder { try await link.folder(place) }
  private struct Listing: Decodable { var cwd: String?; var entries: Readable<FsEntry>?; var error: String? }
  /// Makes a folder in a place and lists the place again.
  public func makeFolder(_ name: String, in place: RemotePlace) async throws {
    let listing: Listing = try await ask("workspace.list", ["root": has("workspace.roots-mkdir.v1") ? .string(place.root) : nil, "mkdir": .string(name)], answer: ["workspace.listing"], sid: nil, path: place.path)
    if let error = listing.error { throw WireFailure(message: error) }
  }
  public func brief(_ sid: String) async throws -> WorkspaceBrief { try await asked("workspace.summary", ["sid": .string(sid)], answer: ["workspace.summary.result"], seconds: 30) }

  private struct Files: Decodable { var entries: Readable<FsEntry> }
  public func files(_ sid: String, _ path: String) async throws -> [FsEntry] {
    let found: Files = try await ask("fs.list", answer: ["fs.listing"], of: sid, path: path)
    return found.entries.items.sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
  /// The files a path that is being typed may mean, those that begin with it first. A folder ends in "/".
  /// The computer has no search for a phone, so the folder that is named is listed.
  public func complete(_ sid: String, file partial: String, limit: Int = 8) async throws -> [String] {
    let cut = partial.lastIndex(of: "/"), folder = cut.map { String(partial[..<$0]) } ?? ""
    let name = (cut.map { String(partial[partial.index(after: $0)...]) } ?? partial).lowercased()
    let found = try await files(sid, folder).filter { name.isEmpty ? !$0.name.hasPrefix(".") : $0.name.lowercased().contains(name) }
    let first = found.filter { $0.name.lowercased().hasPrefix(name) }, rest = found.filter { !$0.name.lowercased().hasPrefix(name) }
    return (first + rest).prefix(limit).map { (folder.isEmpty ? "" : folder + "/") + $0.name + ($0.isFolder ? "/" : "") }
  }
  /// What the computer offers for a word being typed after a `$`. A computer that does not know the request gives nothing.
  public struct Suggestion: Decodable, Hashable, Sendable { public var kind, label, value: String; public var detail: String? }
  private struct Suggestions: Decodable { var items: [Suggestion] }
  public func suggest(_ sid: String, skill query: String) async throws -> [Suggestion] {
    let found: Suggestions = try await asked("chat.complete", ["sid": .string(sid), "kind": .string("skill"), "query": .string(query)], answer: ["chat.suggestions"], seconds: 8)
    return found.items
  }
  public struct Content: Decodable, Sendable {
    public var contentB64: String
    public var size: Int64
    public var truncated, binary: Bool
    public var data: Data { Data(base64Encoded: contentB64) ?? Data() }
  }
  public func read(_ sid: String, _ path: String) async throws -> Content { try await ask("fs.read", answer: ["fs.content"], of: sid, path: path, seconds: 30) }
  public func write(_ sid: String, _ path: String, _ data: Data) async throws {
    let _: Nothing = try await ask("fs.write", ["contentB64": .string(data.base64EncodedString())], answer: ["fs.written"], of: sid, path: path, seconds: 30)
  }
  private struct Piece: Decodable { var dataB64: String; var total: Int64; var eof: Bool }
  /// Reads a whole file in pieces. `progress` is between 0 and 1.
  public func download(_ sid: String, _ path: String, limit: Int = 64 << 20, progress: (Double) -> Void = { _ in }) async throws -> Data {
    var data = Data()
    while true {
      let piece: Piece = try await ask("fs.get", ["offset": .int(Int64(data.count)), "length": .int(256 << 10)], answer: ["fs.chunk"], of: sid, path: path, seconds: 30)
      guard piece.total <= limit else { throw WireFailure(code: "too_large", message: "") }
      guard let part = Data(base64Encoded: piece.dataB64) else { throw WireFailure(message: "") }
      data += part
      progress(piece.total > 0 ? Double(data.count) / Double(piece.total) : 1)
      if piece.eof || part.isEmpty { return data }
    }
  }
  public func upload(_ sid: String, _ path: String, _ data: Data, progress: (Double) -> Void = { _ in }) async throws {
    var offset = 0
    repeat {
      let part = data.subdata(in: offset..<min(data.count, offset + (256 << 10))), last = offset + part.count >= data.count
      let _: Nothing = try await ask("fs.put", ["offset": .int(Int64(offset)), "dataB64": .string(part.base64EncodedString()), "final": .bool(last)], answer: ["fs.written"], of: sid, path: path, seconds: 60)
      offset += part.count
      progress(data.isEmpty ? 1 : Double(offset) / Double(data.count))
    } while offset < data.count
  }
  public func makeFolder(_ sid: String, _ path: String) async throws { let _: Nothing = try await ask("fs.mkdir", answer: ["fs.done"], of: sid, path: path) }
  public func remove(_ sid: String, _ path: String) async throws { let _: Nothing = try await ask("fs.remove", answer: ["fs.done"], of: sid, path: path) }
  public func rename(_ sid: String, _ path: String, to: String) async throws { let _: Nothing = try await ask("fs.rename", ["to": .string(to)], answer: ["fs.done"], of: sid, path: path) }

  public func git(_ sid: String) async throws -> GitState { try await ask("git.status", answer: ["git.status.result"], of: sid, seconds: 60) }
  private struct Diff: Decodable { var patch: String }
  public func diff(_ sid: String, _ path: String, staged: Bool) async throws -> String {
    let found: Diff = try await ask("git.diff", ["staged": .bool(staged)], answer: ["git.diff.result"], of: sid, path: path, seconds: 30)
    return found.patch
  }
  private struct GitDone: Decodable { var detail: String? }
  public func stage(_ sid: String, _ paths: [String], undo: Bool) async throws {
    let _: GitDone = try await ask("git.stage", ["paths": .list(paths.map(JSON.string)), "unstage": .bool(undo)], answer: ["git.done"], of: sid, seconds: 60)
  }
  public func discard(_ sid: String, _ path: String) async throws {
    // The answer names the session only, so the path goes in the message and not in what is waited for.
    let _: GitDone = try await ask("git.discard", ["path": .string(path)], answer: ["git.done"], of: sid, seconds: 60)
  }
  @discardableResult public func commit(_ sid: String, _ message: String) async throws -> String? {
    let done: GitDone = try await ask("git.commit", ["message": .string(message)], answer: ["git.done"], of: sid, seconds: 60)
    return done.detail
  }

  // MARK: Terminals

  public func terminal(_ sid: String, handlers: TerminalStream.Handlers) -> RemoteTerminal { RemoteTerminal(session: sid, link: link, handlers: handlers) }
}

extension Computer {
  // These use request-correlated round trips. A lock-screen action is never
  // queued for a later session or treated as accepted on a socket write.
  public func registerAlerts(token: String, key: Data, id: String, sandbox: Bool) async throws {
    let _: Nothing = try await asked("push.register", ["token": .string(token), "key": .string(key.base64EncodedString()),
      "keyId": .string(id), "sandbox": .bool(sandbox)], answer: ["push.result"], seconds: 6)
  }

  public func stopAlerts() async throws {
    let _: Nothing = try await asked("push.register", ["disabled": .bool(true)], answer: ["push.result"], seconds: 6)
  }

  public func decide(_ notice: PushNotice, allow: Bool) async throws {
    guard let id = notice.requestId, notice.actionable(now: Int64(Date().timeIntervalSince1970 * 1000)) else {
      throw PushNotice.Failure.invalid
    }
    let _: Nothing = try await asked("push.respond", ["sid": .string(notice.sid), "reqId": .string(id),
      "stamp": .int(notice.stamp), "reply": .string(allow ? "once" : "reject")], answer: ["push.result"], seconds: 6)
  }
}
