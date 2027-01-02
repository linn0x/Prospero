import Foundation

public struct FileDiff: Codable, Hashable, Sendable {
  public var path, patch: String
  public var additions, deletions: Int
  public var truncated: Bool?
}

public struct AgentQuestion: Codable, Hashable, Identifiable, Sendable {
  public struct Option: Codable, Hashable, Sendable { public var label: String; public var description, preview: String? }
  public var id, header, question: String
  public var options: [Option]
  public var multiSelect, allowOther: Bool
  public var secret: Bool?
}

/// One entry of a conversation. `preview` holds only the first 4 KB of its text.
public struct TimelineRecord: Decodable, Hashable, Identifiable, Sendable {
  public struct Attachment: Codable, Hashable, Sendable { public var id, mimeType: String; public var name: String? }
  /// Marks a session that this conversation started, not a helper of its agent.
  public static let childRole = "跨模型子 Agent"
  /// The daemon tells the agent about its child sessions in the user's name.
  public var isChildReport: Bool { if case .message(user: true, _, _) = body { preview.hasPrefix(Self.childRole + " ") && preview.contains("fan-in") || preview.hasPrefix(Self.childRole + " 定时检查") } else { false } }
  public enum ToolState: String, Codable, Sendable { case running, success, failed }
  public enum Body: Hashable, Sendable {
    case message(user: Bool, final: Bool, attachments: [Attachment])
    case reasoning
    case tool(name: String, state: ToolState, summary: String, diff: FileDiff?)
    case permission(request: String, tool: String, resolved: Bool)
    case question(request: String, questions: [AgentQuestion], resolved: Bool)
    /// `diffs` is nil when the daemon did not say, which is not the same as none.
    case turnEnd(finish: String, diffs: [FileDiff]?)
    case subagent(id: String, name: String, role: String?, status: String, summary: String)
    case error
    case unknown(String)
  }
  public static let previewBytes = 4096
  public var id, turnId: String
  public var position, revision: Int64
  public var body: Body
  public var allowed, cancelled: Bool?
  public var preview: String
  public var bytes, generation: Int64
  /// How far its text is known beyond what is stored, in bytes: it says that
  /// the entry looks different now, though the store has nothing new of it.
  public var ahead = 0

  public init(id: String, turn: String = "t", position: Int64, revision: Int64 = 1, body: Body, preview: String = "", bytes: Int64? = nil, generation: Int64 = 1) {
    self.id = id; turnId = turn; self.position = position; self.revision = revision; self.body = body
    self.preview = preview; self.bytes = bytes ?? Int64(preview.utf8.count); self.generation = generation
  }

  /// Its text is longer than the preview. A tool's output is read on request.
  public var isCut: Bool {
    guard bytes > Self.previewBytes else { return false }
    switch body { case .message, .reasoning, .error: return true; default: return false }
  }

  private enum Key: String, CodingKey { case id, turnId, position, revision, body, preview, bytes, generation }
  private enum Part: String, CodingKey {
    case kind, role, finalAnswer, attachments, name, state, summary, diff, requestId, tool, resolved, allowed, cancelled, questions, finish, diffs, subagentId, status, task
  }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Key.self)
    id = try c.decode(String.self, forKey: .id)
    turnId = try c.decode(String.self, forKey: .turnId)
    position = try c.decode(Int64.self, forKey: .position)
    revision = try c.decode(Int64.self, forKey: .revision)
    preview = try c.decode(String.self, forKey: .preview)
    bytes = try c.decode(Int64.self, forKey: .bytes)
    generation = try c.decode(Int64.self, forKey: .generation)
    let b = try c.nestedContainer(keyedBy: Part.self, forKey: .body)
    func string(_ key: Part) -> String { (try? b.decode(String.self, forKey: key)) ?? "" }
    let kind = string(.kind), resolved = (try? b.decode(Bool.self, forKey: .resolved)) ?? false
    allowed = try b.decodeIfPresent(Bool.self, forKey: .allowed)
    cancelled = try b.decodeIfPresent(Bool.self, forKey: .cancelled)
    switch kind {
    case "message":
      body = .message(user: string(.role) == "user", final: (try? b.decode(Bool.self, forKey: .finalAnswer)) ?? false,
        attachments: try b.decodeIfPresent([Attachment].self, forKey: .attachments) ?? [])
    case "reasoning": body = .reasoning
    case "tool":
      body = .tool(name: string(.name), state: ToolState(rawValue: string(.state)) ?? .success, summary: string(.summary), diff: try b.decodeIfPresent(FileDiff.self, forKey: .diff))
    case "permission_request": body = .permission(request: string(.requestId), tool: string(.tool), resolved: resolved)
    case "question": body = .question(request: string(.requestId), questions: try b.decode([AgentQuestion].self, forKey: .questions), resolved: resolved)
    case "turn_end": body = .turnEnd(finish: string(.finish), diffs: try b.decodeIfPresent([FileDiff].self, forKey: .diffs))
    case "subagent":
      let role = try b.decodeIfPresent(String.self, forKey: .role), task = string(.task)
      // The daemon names a child session after its model source.
      let child = role?.hasPrefix(TimelineRecord.childRole) == true
      body = .subagent(id: string(.subagentId), name: child && !task.isEmpty ? task : string(.name), role: child ? TimelineRecord.childRole : role, status: string(.status), summary: string(.summary))
    case "error": body = .error
    default: body = .unknown(kind)
    }
  }
}

public struct TimelinePage: Decodable, Sendable {
  public var items: [TimelineRecord]
  public var older, newer: Int64?
  public var latestPosition, revision: Int64
}
public struct TimelineLookup: Decodable, Sendable { public var items: [TimelineRecord] }
public struct TimelineText: Decodable, Sendable {
  public var text: String
  public var part: Int
  public var nextPart: Int?
  public var totalBytes, generation: Int64
}

public struct QueuedMessage: Decodable, Hashable, Identifiable, Sendable {
  public var id, text: String
  /// Pictures wait with it; the app never sees them again.
  public var attachmentCount: Int?
  /// A report the daemon queued itself: it starts its own turn and cannot steer the running one.
  public var `internal`: Bool?
}
public struct AgentQueue: Decodable, Sendable { public var items: [QueuedMessage] }
public struct ChatAttachment: Codable, Hashable, Sendable {
  public var mimeType, dataB64: String
  public var name: String?
  public init(mimeType: String, data: Data, name: String?) { self.mimeType = mimeType; dataB64 = data.base64EncodedString(); self.name = name }
}

/// A user's message with everything the agent did for it.
public struct Turn: Hashable, Identifiable, Sendable {
  public var id: String
  public var users: [TimelineRecord] = []
  /// Folded away once the turn is over.
  public var activity: [TimelineRecord] = []
  /// Always on screen: the answer, open requests, failures.
  public var outcomes: [TimelineRecord] = []
  public var final: TimelineRecord?
  public var completed = false
  public var finish = ""
  public var diffs: [FileDiff] = []
  /// Worked on beside this conversation, by a session of its own.
  public var job: BotJob?

  /// `asks` are the open requests of the session that works on it.
  public init(_ job: BotJob, asks: [TimelineRecord] = []) {
    id = "work:" + job.id
    self.job = job
    users = [TimelineRecord(id: id + "/q", position: 0, body: .message(user: true, final: false, attachments: []), preview: job.prompt + ((job.images ?? 0) > 0 ? (job.prompt.isEmpty ? "" : " ") + "📎" : ""))]
    if let result = job.result, !result.isEmpty { final = TimelineRecord(id: id + "/a", position: 1, revision: job.updatedAt, body: .message(user: false, final: true, attachments: []), preview: result) }
    outcomes = asks + (final.map { [$0] } ?? [])
    completed = job.isOver || job.state == "paused"
    finish = job.state
  }
  /// Puts jobs after the turn that was last when they were asked for. Those
  /// that belong before what is loaded wait until it is, unless they still run.
  public static func merge(_ turns: [Turn], _ jobs: [Turn], hasOlder: Bool) -> [Turn] {
    if jobs.isEmpty { return turns }
    let known = Set(turns.map(\.id)), last = turns.last?.id ?? ""
    let places = Dictionary(grouping: jobs) { turn in turn.job?.dispatch != nil ? last : known.contains(turn.job?.anchor ?? "") ? turn.job!.anchor : "" }
    let first = (places[""] ?? []).filter { !hasOlder || last.isEmpty || $0.job?.isOver == false || $0.job?.number == 0 }
    return first + turns.flatMap { [$0] + (places[$0.id] ?? []) }
  }

  public static func group(_ records: [TimelineRecord]) -> [Turn] {
    var result: [Turn] = [], open: [TimelineRecord] = []
    for record in records {
      if case .turnEnd(let finish, let diffs) = record.body {
        result.append(Turn(open, end: record, finish: finish, diffs: diffs))
        open = []
      } else { open.append(record) }
    }
    if !open.isEmpty { result.append(Turn(open, end: nil, finish: "", diffs: nil)) }
    return result
  }

  private init(_ records: [TimelineRecord], end: TimelineRecord?, finish: String, diffs reported: [FileDiff]?) {
    id = (records.first ?? end!).id
    completed = end != nil
    self.finish = finish
    let answers = records.filter { if case .message(user: false, _, _) = $0.body { true } else { false } }
    // Older adapters do not mark the final answer; the last text is then it.
    final = answers.last { if case .message(_, final: true, _) = $0.body { true } else { false } } ?? (end == nil ? nil : answers.last)
    var changed: [String: FileDiff] = [:], order: [String] = []
    for record in records {
      var shown = record.id == final?.id
      switch record.body {
      case .message(user: true, _, _): users.append(record); continue
      case .error: shown = true
      case .tool(_, let state, _, let diff):
        shown = state == .failed
        if reported == nil, state == .success, let diff, !diff.path.isEmpty { if changed.updateValue(diff, forKey: diff.path) == nil { order.append(diff.path) } }
      case .permission(_, _, let resolved): shown = !resolved
      case .question(_, _, let resolved): shown = !resolved
      case .subagent(_, _, let role, let status, _): shown = role == TimelineRecord.childRole || ["running", "starting", "waiting_input", "failed"].contains(status)
      case .unknown: continue
      default: break
      }
      if shown { outcomes.append(record) } else { activity.append(record) }
    }
    diffs = reported ?? order.compactMap { changed[$0] }
  }
}

/// Something to choose while writing a message: a skill, a file or a command.
public struct SkillSuggestion: Decodable, Hashable, Sendable {
  public var value: String
  public var label, detail: String?
  public init(value: String, label: String? = nil, detail: String? = nil) { self.value = value; self.label = label; self.detail = detail }
}

extension DaemonClient {
  public func skills(_ id: String, _ query: String) async throws -> [SkillSuggestion] {
    struct Page: Decodable { var items: [SkillSuggestion] }
    let page: Page = try await get("/v1/agent-sessions/\(id)/suggestions", ["kind": "skill", "query": query])
    return page.items
  }

  private struct Done: Decodable {}
  public func timeline(_ session: String, before: Int64? = nil, limit: Int = 40) async throws -> TimelinePage {
    try await get("/v1/sessions/\(session)/timeline", ["before": before.map(String.init), "limit": String(limit)])
  }
  public func timeline(_ session: String, ids: [String]) async throws -> TimelineLookup { try await post("/v1/sessions/\(session)/timeline/lookup", ["ids": ids]) }
  public func text(_ session: String, _ record: String, part: Int, generation: Int64?) async throws -> TimelineText {
    try await get("/v1/sessions/\(session)/timeline/\(record)/body", ["part": String(part), "generation": generation.map(String.init)])
  }
  public func say(_ session: String, _ text: String, steer: Bool = false, attachments: [ChatAttachment] = []) async throws {
    struct Body: Encodable { var text: String; var delivery: String?; var attachments: [ChatAttachment] }
    let _: Done = try await post("/v1/agent-sessions/\(session)/send", Body(text: text, delivery: steer ? "steer" : nil, attachments: attachments), timeout: 180)
  }
  public func permit(_ session: String, _ request: String, _ allow: Bool) async throws {
    struct Body: Encodable { var requestId: String; var allow: Bool }
    let _: Done = try await post("/v1/agent-sessions/\(session)/permission", Body(requestId: request, allow: allow))
  }
  /// No answers cancels the questions.
  public func answer(_ session: String, _ request: String, _ answers: [(id: String, values: [String])]?) async throws {
    struct Answer: Encodable { var questionId: String; var values: [String] }
    struct Body: Encodable { var requestId: String; var answers: [Answer]; var cancelled: Bool }
    let _: Done = try await post("/v1/agent-sessions/\(session)/question",
      Body(requestId: request, answers: (answers ?? []).map { Answer(questionId: $0.id, values: $0.values) }, cancelled: answers == nil))
  }
  public func setPolicy(_ session: String, _ policy: String) async throws { let _: Done = try await post("/v1/agent-sessions/\(session)/approval-policy", ["policy": policy]) }
  public func queue(_ session: String) async throws -> AgentQueue { try await get("/v1/agent-sessions/\(session)/queue") }
  public func queue(_ session: String, _ item: String, guide: Bool) async throws {
    let _: Done = try await post("/v1/agent-sessions/\(session)/queue/\(item)/\(guide ? "guide" : "remove")", [String: String]())
  }
}

/// The loaded part of one conversation, kept current while it is on screen.
@MainActor
public final class TimelineStore {
  public let session: String
  public private(set) var records: [TimelineRecord] = []
  public private(set) var turns: [Turn] = []
  public private(set) var loaded = false
  public private(set) var hasOlder = false
  public private(set) var loadingOlder = false
  public private(set) var problem: String?
  public var onChange: (() -> Void)?

  private struct Text { var parts: [String]; var bytes, generation: Int64; lazy var whole = parts.joined() }
  private var texts: [String: Text] = [:]
  /// Text that came ahead of the store: the bytes of an entry from `start` on,
  /// and the whole text it makes with what is stored up to `over` bytes.
  private struct Ahead { var start: Int; var bytes: Data; var whole: (over: Int, count: Int, text: String)? }
  private var ahead: [String: Ahead] = [:]
  private let endpoint: @Sendable () -> DaemonEndpoint?
  private var client: DaemonClient?
  private var sequence: Int64 = 0
  private var loop, flusher: Task<Void, Never>?
  private var pending: Set<String> = []
  /// Longer texts are shown up to here.
  public nonisolated static let longest: Int64 = 2 << 20

  public init(_ session: String, endpoint: @escaping @Sendable () -> DaemonEndpoint?) { self.session = session; self.endpoint = endpoint }

  public func text(_ record: TimelineRecord) -> String {
    let stored = texts[record.id]?.whole ?? record.preview
    guard var more = ahead[record.id] else { return stored }
    // How far the stored text goes, in the bytes the daemon counts.
    let over = Int(texts[record.id]?.bytes ?? record.bytes)
    if over >= more.start + more.bytes.count { ahead[record.id] = nil; return stored }
    // What lies between the two has not been read yet; it is on its way.
    if over < more.start { return stored }
    if let whole = more.whole, whole.over == over, whole.count == more.bytes.count { return whole.text }
    var text = stored
    if texts[record.id] == nil, !record.isCut {
      // A short text is stored cleaned up, without the white space at its end.
      // What came ahead has that white space; it goes back in between, and the
      // text is shown without white space at its end, as the store will have it.
      let known = more.bytes.prefix(over - more.start)
      let white = known.suffix(from: known.lastIndex { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }.map { $0 + 1 } ?? known.startIndex)
      text += String(decoding: white + more.bytes.dropFirst(over - more.start), as: UTF8.self)
      while text.last?.isWhitespace == true { text.removeLast() }
    } else if stored.utf8.count == over {
      text += String(decoding: more.bytes.dropFirst(over - more.start), as: UTF8.self)
    } else {
      // A text too long to be read whole is not all here: nothing can follow it.
      return stored
    }
    more.whole = (over, more.bytes.count, text)
    ahead[record.id] = more
    return text
  }

  /// Text arrived before the store has it. It joins what came before it. Where
  /// some is missing in between, the store fills that within a second; until
  /// then the text that is shown stays as it is, and never gets shorter.
  func arrived(_ live: DaemonClient.LiveText) {
    let bytes = Data(live.text.utf8), at = records.lastIndex { $0.id == live.id }
    if var run = ahead[live.id] {
      let end = run.start + run.bytes.count
      if live.offset >= run.start, live.offset <= end {
        guard end - live.offset < bytes.count else { return }
        run.bytes.append(bytes.dropFirst(end - live.offset))
        ahead[live.id] = run
      } else {
        let over = at.map { Int(texts[live.id]?.bytes ?? records[$0].bytes) } ?? 0
        if end > over, run.start <= over { return }
        ahead[live.id] = Ahead(start: live.offset, bytes: bytes)
      }
    } else {
      ahead[live.id] = Ahead(start: live.offset, bytes: bytes)
    }
    guard let at, let run = ahead[live.id] else { return }
    records[at].ahead = run.start + run.bytes.count
    publish()
  }

  public func start() {
    guard loop == nil else { return }
    loop = Task { [weak self] in
      var failures = 0
      while !Task.isCancelled {
        guard let self else { return }
        let good = await self.follow()
        failures = good ? 0 : failures + 1
        if failures > 1 || !self.loaded && failures > 0 { self.report(L10n.unavailable) }
        try? await Task.sleep(for: .milliseconds(good ? 50 : min(8000, 250 << min(failures, 5))))
      }
    }
  }
  public func stop() {
    loop?.cancel(); loop = nil
    flusher?.cancel(); flusher = nil
    pending = []
  }
  private enum L10n { static let unavailable = "unavailable" }
  private func report(_ text: String?) { if problem != text { problem = text; onChange?() } }

  /// Reads what is missing, then every change until the stream ends.
  /// True when it got that far.
  private func follow() async -> Bool {
    guard let endpoint = endpoint() else { return false }
    let client = DaemonClient(endpoint)
    self.client = client
    var reached = false
    do {
      if !loaded { try await load(client) }
      reached = true
      report(nil)
      for try await event in client.events(scope: "timeline:\(session)", after: sequence, live: true) {
        if case .live(let text) = event { arrived(text); continue }
        guard case .change(let change) = event else { loaded = false; break }
        sequence = max(sequence, change.seq)
        pending.insert(change.entityId)
        flushSoon(client)
      }
    } catch {}
    // No more text comes this way: the store says what there is from here on.
    if dropAhead() { publish() }
    return reached
  }

  /// Forgets the text that came ahead of the store. True when an entry looks different for it.
  private func dropAhead() -> Bool {
    guard !ahead.isEmpty else { return false }
    ahead = [:]
    var changed = false
    for at in records.indices where records[at].ahead != 0 { records[at].ahead = 0; changed = true }
    return changed
  }

  private func load(_ client: DaemonClient) async throws {
    let page = try await client.timeline(session)
    var items = page.items
    try await completeFirstTurn(&items, client)
    let next = try await read(items, client)
    try Task.checkCancellation()
    texts = next
    ahead = [:]
    records = items
    sequence = page.revision
    hasOlder = (items.first?.position ?? 1) > 1
    loaded = true
    publish()
  }

  /// A page ends anywhere, but an answer must not lose its question.
  private func completeFirstTurn(_ items: inout [TimelineRecord], _ client: DaemonClient) async throws {
    for _ in 0..<8 {
      guard let first = items.first, first.position > 1 else { return }
      if case .message(user: true, _, _) = first.body { return }
      let older = try await client.timeline(session, before: first.position).items
      // Up to and including the end of the turn before.
      let cut = older.lastIndex { if case .turnEnd = $0.body { true } else { false } }
      items = older[(cut.map { $0 + 1 } ?? 0)...] + items
      if cut != nil || older.isEmpty { return }
    }
  }

  public func loadOlder() { Task { await older() } }
  /// False when nothing came: there is no more, or it is being read already.
  @discardableResult
  public func older() async -> Bool {
    guard hasOlder, !loadingOlder, loaded, let client, let first = records.first else { return false }
    loadingOlder = true
    do {
      defer { loadingOlder = false }
      do {
        var items = try await client.timeline(session, before: first.position).items
        try await completeFirstTurn(&items, client)
        let more = try await read(items, client)
        guard records.first?.id == first.id else { return false }
        texts.merge(more) { old, _ in old }
        records = items + records
        hasOlder = !items.isEmpty && items[0].position > 1
        publish()
        return true
      } catch {
        // Asked again when the user is still at the top.
        try? await Task.sleep(for: .seconds(1))
        return false
      }
    }
  }

  private func flushSoon(_ client: DaemonClient) {
    guard flusher == nil else { return }
    flusher = Task { [weak self] in
      while let self, !self.pending.isEmpty, !Task.isCancelled {
        let ids = Array(self.pending)
        self.pending = []
        do {
          var found: [TimelineRecord] = []
          for start in stride(from: 0, to: ids.count, by: 40) { found += try await client.timeline(self.session, ids: Array(ids[start..<min(ids.count, start + 40)])).items }
          let more = try await self.read(found, client)
          if Task.isCancelled { return }
          self.texts.merge(more) { _, new in new }
          self.merge(found)
        } catch {
          if Task.isCancelled { return }
          self.pending.formUnion(ids)
          try? await Task.sleep(for: .milliseconds(250))
        }
        try? await Task.sleep(for: .milliseconds(30))
      }
      if !Task.isCancelled { self?.flusher = nil }
    }
  }

  /// Newer versions replace older ones; new entries go to their place.
  func merge(_ found: [TimelineRecord]) {
    var places = Dictionary(uniqueKeysWithValues: records.enumerated().map { ($1.id, $0) }), changed = false, added = false
    for record in found {
      if let at = places[record.id] {
        // What came ahead belongs to the text as it was; a rewritten one starts over.
        if record.generation != records[at].generation { ahead[record.id] = nil }
        if record.revision > records[at].revision {
          records[at] = record
          records[at].ahead = ahead[record.id].map { $0.start + $0.bytes.count } ?? 0
          changed = true
        }
      } else if record.position > (records.first?.position ?? 0) || !hasOlder {
        places[record.id] = records.count
        records.append(record)
        records[records.count - 1].ahead = ahead[record.id].map { $0.start + $0.bytes.count } ?? 0
        added = true
      }
    }
    // A turn that is over has all of its text in the store. What came ahead
    // and is not there was lost on the way, and is not shown as if it were kept.
    if found.contains(where: { if case .turnEnd = $0.body { true } else { false } }), dropAhead() { changed = true }
    if added { records.sort { $0.position < $1.position } }
    if added || changed { publish() }
  }

  /// The whole text of entries longer than their preview. While one grows, only its last part is read again.
  private func read(_ items: [TimelineRecord], _ client: DaemonClient) async throws -> [String: Text] {
    try await withThrowingTaskGroup(of: (String, Text).self) { group in
      for record in items where record.isCut {
        let known = texts[record.id].flatMap { $0.generation == record.generation ? $0 : nil }
        if known?.bytes == record.bytes { continue }
        let shown = texts[record.id]
        group.addTask { [session] in
          // An answer may be rewritten between two requests; then start over.
          for attempt in 0..<3 {
            var parts = attempt == 0 ? known?.parts ?? [] : [], generation = attempt == 0 ? known?.generation : nil, read = known?.bytes ?? 0
            var part: Int? = max(0, parts.count - 1)
            parts = Array(parts.dropLast())
            do {
              while let index = part {
                let page = try await client.text(session, record.id, part: index, generation: generation)
                generation = page.generation
                parts.append(page.text)
                read = page.totalBytes
                part = parts.reduce(0) { $0 + $1.utf8.count } < Self.longest ? page.nextPart : nil
              }
              return (record.id, Text(parts: parts, bytes: read, generation: generation ?? record.generation))
            } catch let error as DaemonError where error.status == 409 { continue }
          }
          // The next change is already on its way.
          return (record.id, shown ?? Text(parts: [record.preview], bytes: 0, generation: record.generation))
        }
      }
      var result: [String: Text] = [:]
      for try await (id, text) in group { result[id] = text }
      return result
    }
  }

  private func publish() { turns = Turn.group(records); onChange?() }
}
