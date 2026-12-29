import Foundation

/// A conversation, built from what the agent did.
public struct ChatLog: Sendable {
  public struct Item: Identifiable, Equatable, Sendable {
    public enum Body: Equatable, Sendable {
      case user(text: String, attachments: [UserAttachment])
      case assistant(Reply)
      case tool(Tool)
      case permission(Permission)
      case question(Question)
      case subagent(SubagentInfo)
      case trajectory(Trajectory)
      case changes(msgId: String, files: [FileDiff])
      case turnEnd(finish: String?)
      case error(String)
    }
    public var id: String
    public var msgId: String?
    public var agentId: String?
    public var body: Body
  }
  public struct Reply: Equatable, Sendable {
    public var text = "", reasoning = ""
    public var phase: String?
    public var done = false
    public var finish: String?
    public var costUsd: Double?
    public var inputTokens, outputTokens: Int64?
  }
  public struct Tool: Equatable, Sendable {
    public var callId, tool, input, state: String
    public var result: String?
    public var diff: FileDiff?
    public var hasMore = false
    public var fullOutput: String?
    public var outputTruncated = false
  }
  public struct Permission: Equatable, Sendable {
    public var reqId, action, summary: String
    public var resources: [String]
    public var diff: FileDiff?
    public var resolved, auto: String?
    public var isOpen: Bool { resolved == nil && auto == nil }
  }
  public struct Question: Equatable, Sendable {
    public var reqId: String
    public var questions: [AgentQuestion]
    public var answers: [QuestionAnswer]?
    public var cancelled = false, outcomeKnown = false
    public var isOpen: Bool { answers == nil && !cancelled }
  }
  public struct Trajectory: Equatable, Sendable {
    public var recordKind, phase, title: String
    public var detail: String?
    public var turn, step: Int?
    public var durationMs, inputTokens, outputTokens: Int64?
  }

  // The log only appends or replaces in place. A first delta or turn end
  // would otherwise walk the entire history to discover it is new.
  private var positions: [String: Int] = [:]
  public private(set) var items: [Item] = [] { didSet { revision &+= 1 } }
  /// Changes whenever the items do, so that what is made from them can be kept until then.
  public private(set) var revision = 0
  /// The last event that is in it.
  public var seq: Int64 = 0
  public init() {}

  public mutating func reset(_ events: [ChatEvent], seq: Int64) {
    items = []; positions = [:]
    events.forEach { apply($0) }
    self.seq = seq
  }

  private func last(_ test: (Item) -> Bool) -> Int? { items.lastIndex(where: test) }

  public mutating func apply(_ event: ChatEvent) {
    let agent = event.agentId
    func key(_ prefix: String, _ id: String) -> String { agent.map { "\(prefix):\($0):\(id)" } ?? "\(prefix):\(id)" }
    func add(_ id: String, _ body: Item.Body) {
      positions[id] = items.count
      items.append(Item(id: id, msgId: event.msgId, agentId: agent, body: body))
    }
    switch event.kind {
    case "user.message":
      add(key("u", event.msgId ?? "\(items.count)"), .user(text: Self.withoutMemory(event.text ?? ""), attachments: event.attachments ?? []))
    case "text.delta", "reasoning.delta":
      let id = key("a", event.msgId ?? ""), delta = event.delta ?? ""
      var reply = Reply()
      let index = positions[id]
      if let index, case .assistant(let old) = items[index].body { reply = old }
      if event.kind == "text.delta" {
        reply.text = event.replace == true ? delta : reply.text + delta
        if let phase = event.phase { reply.phase = phase }
      } else { reply.reasoning = event.replace == true ? delta : reply.reasoning + delta }
      if let index { items[index].body = .assistant(reply) } else { add(id, .assistant(reply)) }
    case "assistant.text", "reasoning":
      // A sub-agent's history comes as whole texts, one a record, named by the record and not by the turn.
      let id = key("a", event.callId ?? event.msgId ?? "\(items.count)")
      var reply = Reply()
      let index = positions[id]
      if let index, case .assistant(let old) = items[index].body { reply = old }
      if event.kind == "reasoning" { reply.reasoning = event.text ?? "" } else { reply.text = event.text ?? "" }
      reply.done = true
      if let index { items[index].body = .assistant(reply) } else { add(id, .assistant(reply)) }
    case "tool.start", "tool.end":
      guard let call = event.callId else { return }
      let id = key("t", call)
      var tool = Tool(callId: call, tool: event.tool ?? "tool", input: "", state: "running")
      if let index = positions[id], case .tool(let old) = items[index].body { tool = old }
      if let name = event.tool { tool.tool = name }
      if let diff = event.diff { tool.diff = diff }
      if event.kind == "tool.start" {
        tool.input = event.summary ?? tool.input
      } else {
        tool.state = event.state ?? "success"
        tool.result = event.summary
        if event.hasMore == true { tool.hasMore = true }
      }
      if let index = positions[id] { items[index].body = .tool(tool) } else { add(id, .tool(tool)) }
    case "permission.auto", "permission.request", "permission.resolved":
      guard let request = event.reqId else { return }
      let id = key("p", request)
      var it = Permission(reqId: request, action: event.action ?? event.tool ?? "", summary: event.summary ?? "", resources: event.resources ?? [], diff: event.diff)
      if let index = positions[id], case .permission(let old) = items[index].body { it = old }
      if event.kind == "permission.auto" { it.auto = event.policy ?? "standard" }
      if event.kind == "permission.resolved" || event.resolved == true {
        // Older snapshots sent a bare resolution with a guessed outcome.
        guard positions[id] != nil || !it.action.isEmpty || !it.summary.isEmpty else { return }
        it.resolved = event.reply ?? event.allowed.map { $0 ? "once" : "reject" } ?? "resolved"
      }
      if let index = positions[id] { items[index].body = .permission(it) } else { add(id, .permission(it)) }
    case "question.request", "question.resolved":
      guard let request = event.reqId else { return }
      let id = key("q", request)
      var it = Question(reqId: request, questions: event.questions ?? [])
      if let index = positions[id], case .question(let old) = items[index].body { it = old }
      if event.kind == "question.resolved" || event.resolved == true {
        guard !it.questions.isEmpty else { return }
        it.answers = (event.answers ?? []).filter { answer in it.questions.contains { $0.id == answer.questionId && $0.secret != true } }
        it.cancelled = event.cancelled == true
        it.outcomeKnown = event.cancelled != nil || event.answers?.isEmpty == false
      }
      if let index = positions[id] { items[index].body = .question(it) } else { add(id, .question(it)) }
    case "subagent.started":
      guard let subagent = event.subagent else { return }
      if let index = last({ $0.id == "s:\(subagent.id)" }) { items[index].body = .subagent(subagent) }
      else { items.append(Item(id: "s:\(subagent.id)", msgId: nil, agentId: nil, body: .subagent(subagent))) }
    case "subagent.updated":
      guard let index = last({ $0.id == "s:\(event.subagentId ?? "")" }), case .subagent(var subagent) = items[index].body else { return }
      if let status = event.status { subagent.status = status }
      if let can = event.canMessage { subagent.canMessage = can }
      if let summary = event.summary, !summary.isEmpty { subagent.preview = summary }
      items[index].body = .subagent(subagent)
    case "trajectory.record":
      let id = key("tr", event.recordId ?? ""), record = Trajectory(recordKind: event.recordKind ?? "step", phase: event.phase ?? "info", title: event.title ?? "", detail: event.detail,
        turn: event.turn, step: event.step, durationMs: event.durationMs, inputTokens: event.inputTokens, outputTokens: event.outputTokens)
      if let index = positions[id] { items[index].body = .trajectory(record) } else { add(id, .trajectory(record)) }
    case "turn.end":
      let msg = event.msgId ?? "", id = key("a", msg)
      // What changed is counted before the reply is closed, since a closed reply ends the turn before.
      let changed = changes(agent, event.diffs)
      // Every reply of the turn is over, and the one it names says how it ended.
      for index in items.indices.reversed() where items[index].agentId == agent {
        if case .turnEnd = items[index].body { break }
        guard case .assistant(var reply) = items[index].body, !reply.done || items[index].id == id else { continue }
        reply.done = true
        if items[index].id == id {
          reply.finish = event.finish ?? reply.finish; reply.costUsd = event.costUsd ?? reply.costUsd
          reply.inputTokens = event.inputTokens ?? reply.inputTokens; reply.outputTokens = event.outputTokens ?? reply.outputTokens
        }
        items[index].body = .assistant(reply)
      }
      let summary = key("d", msg), end = key("end", event.turnId ?? msg)
      guard positions[summary] == nil, positions[end] == nil else { return }
      if !changed.isEmpty { add(summary, .changes(msgId: msg, files: changed)) }
      add(end, .turnEnd(finish: event.finish))
    case "agent.error":
      add(key("e", "\(items.count)"), .error(event.message ?? ""))
    default: break
    }
  }

  /// The files this turn changed: what the agent says, or what its tools did.
  private func changes(_ agent: String?, _ told: [FileDiff]?) -> [FileDiff] {
    if let told { return told }
    let from = last { item in
      guard item.agentId == agent else { return false }
      if case .turnEnd = item.body { return true }
      if case .assistant(let reply) = item.body { return reply.done }
      return false
    }.map { $0 + 1 } ?? 0
    var order: [String] = [], found: [String: FileDiff] = [:]
    for item in items[from...] where item.agentId == agent {
      var diff: FileDiff?
      if case .tool(let tool) = item.body, tool.state == "success" { diff = tool.diff }
      if case .permission(let it) = item.body, it.auto != nil || it.resolved == "once" || it.resolved == "always" { diff = it.diff }
      guard let diff, !diff.path.isEmpty else { continue }
      if found[diff.path] == nil { order.append(diff.path) }
      found[diff.path] = diff
    }
    return order.compactMap { found[$0] }
  }

  public mutating func output(_ callId: String, _ text: String, truncated: Bool) {
    guard let index = last({ if case .tool(let tool) = $0.body { tool.callId == callId } else { false } }), case .tool(var tool) = items[index].body else { return }
    tool.fullOutput = text
    tool.outputTruncated = truncated
    items[index].body = .tool(tool)
  }

  /// What the daemon puts before a message for the agent is not the user's.
  public static func withoutMemory(_ text: String) -> String { BotText.plain(text) }

  // MARK: What is shown

  public enum Row: Identifiable, Equatable, Sendable {
    case item(Item)
    /// Finished work that is folded away: its items, and whether the turn is over.
    case group(id: String, items: [Item], done: Bool, finish: String?)
    public var id: String { switch self { case .item(let item): item.id; case .group(let id, _, _, _): id } }
    /// All that led to one answer, as Codex works, and not a run of steps.
    public var isTurn: Bool { if case .group(let id, _, _, _) = self { id.hasPrefix("turn:") } else { false } }
  }

  /// The main conversation, or one subagent's.
  public func rows(agent: String? = nil, byTurn: Bool) -> [Row] {
    let mine = items.filter { if case .subagent = $0.body { agent == nil } else { $0.agentId == agent } }
    return byTurn ? Self.turns(mine) : Self.runs(mine)
  }

  /// Everything, whoever did it: for a log that holds one subagent's work only.
  public func allRows(byTurn: Bool) -> [Row] { byTurn ? Self.turns(items) : Self.runs(items) }

  private static func foldable(_ item: Item) -> Bool {
    switch item.body {
    case .tool(let tool): tool.state == "success"
    case .permission(let it): !it.isOpen
    default: false
    }
  }

  /// Three or more finished steps in a row become one line.
  private static func runs(_ items: [Item]) -> [Row] {
    var rows: [Row] = [], run: [Item] = []
    func flush() {
      if run.count >= 3 { rows.append(.group(id: "g:" + run[0].id, items: run, done: true, finish: nil)) } else { rows += run.map(Row.item) }
      run = []
    }
    for item in items {
      if case .turnEnd = item.body { flush(); continue }
      if foldable(item) { run.append(item) } else { flush(); rows.append(.item(item)) }
    }
    flush()
    return rows
  }

  /// Codex works in turns: all that led to the answer is one line, the answer and what needs the user stay.
  private static func turns(_ items: [Item]) -> [Row] {
    var rows: [Row] = [], turn: [Item] = []
    func flush(_ end: Item?) {
      guard !turn.isEmpty else { return }
      var finish: String?
      if let end, case .turnEnd(let reason) = end.body { finish = reason }
      func reply(_ item: Item) -> Reply? { if case .assistant(let reply) = item.body { reply } else { nil } }
      let final = turn.last { reply($0)?.phase == "final_answer" } ?? (end.flatMap { end in turn.last { reply($0) != nil && $0.msgId == end.msgId && reply($0)?.phase != "commentary" } })
      var activity: [Item] = [], kept: [Item] = []
      for item in turn {
        if case .user = item.body { rows.append(.item(item)); continue }
        if item.id == final?.id, var answer = reply(item) {
          if !answer.reasoning.isEmpty {
            var thought = answer
            thought.text = ""; thought.done = true; thought.finish = nil
            activity.append(Item(id: item.id + ":reasoning", msgId: item.msgId, agentId: item.agentId, body: .assistant(thought)))
            answer.reasoning = ""
          }
          kept.append(Item(id: item.id, msgId: item.msgId, agentId: item.agentId, body: .assistant(answer)))
          continue
        }
        let stays: Bool = switch item.body {
        case .changes, .error: true
        case .tool(let tool): tool.state == "failed"
        case .permission(let it): it.isOpen
        case .question(let it): it.isOpen
        case .subagent(let it): it.isLive || it.status == "failed"
        default: false
        }
        if stays { kept.append(item) } else { activity.append(item) }
      }
      if !activity.isEmpty { rows.append(.group(id: "turn:" + turn[0].id, items: activity, done: end != nil, finish: finish)) }
      rows += kept.map(Row.item)
      if let end, final == nil, !kept.contains(where: { if case .error = $0.body { true } else { false } }) {
        var none = Reply()
        none.text = "本轮未生成最终答复。"; none.done = true; none.finish = finish ?? "completed"
        rows.append(.item(Item(id: end.id + ":status", msgId: end.msgId, agentId: end.agentId, body: .assistant(none))))
      }
      turn = []
    }
    for item in items {
      if case .turnEnd = item.body { flush(item) } else { turn.append(item) }
    }
    flush(nil)
    return rows
  }

  /// Approvals and questions that wait for the user.
  public var waiting: [Item] {
    items.filter { switch $0.body { case .permission(let it): it.isOpen; case .question(let it): it.isOpen; default: false } }
  }
}

/// The files of the project an answer names, in a link or as code: what the turn made.
public enum ResultFiles {
  public static func named(in text: String, root: String) -> [String] {
    var plain: [Substring] = [], fenced = false
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let start = line.drop { $0 == " " }
      if start.hasPrefix("```") || start.hasPrefix("~~~") { fenced.toggle() } else if !fenced { plain.append(line) }
    }
    var found: [String] = []
    for match in plain.joined(separator: "\n").matches(of: /\]\((?:<([^>\n]+)>|([^)\s]+))[^)\n]*\)|`([^`\n]+)`/) {
      let target = (match.1 ?? match.2).map { (String($0), true) } ?? match.3.map { (String($0), false) }
      if let target, let path = path(target.0, root: root, explicit: target.1), !found.contains(path) { found.append(path) }
    }
    return found
  }

  /// The path inside the project that a link or a piece of code means, when it means a file there.
  public static func path(_ target: String, root: String, explicit: Bool = false) -> String? {
    var raw = target.trimmingCharacters(in: .whitespaces)
    if raw.hasPrefix("<"), raw.hasSuffix(">") { raw = String(raw.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces) }
    if raw.hasPrefix("@") { raw.removeFirst() }
    if raw.lowercased().hasPrefix("file://") { raw.removeFirst(7) }
    else if raw.contains(/^[A-Za-z][A-Za-z0-9+.-]*:\/\//) || raw.contains(/^(?i:mailto|data):/) { return nil }
    raw = raw.replacing(/(#[Ll]\d+([Cc]\d+)?|:\d+(:\d+)?)\z/, with: "")
    guard let decoded = raw.removingPercentEncoding else { return nil }
    raw = decoded.replacingOccurrences(of: "\\", with: "/")
    let drive = raw.contains(/^[A-Za-z]:\//)
    if raw.hasSuffix("/") || (!drive && raw.contains(/^[A-Za-z][A-Za-z0-9+.-]*:/)) { return nil }
    func absolute(_ path: String) -> String? {
      let path = path.contains(/^[A-Za-z]:\//) ? "/" + path : path
      guard path.hasPrefix("/") else { return nil }
      var parts: [Substring] = []
      for part in path.split(separator: "/") where part != "." { if part == ".." { _ = parts.popLast() } else { parts.append(part) } }
      return "/" + parts.joined(separator: "/")
    }
    let inside: String
    if raw.hasPrefix("/") || drive {
      guard let whole = absolute(raw), let base = absolute(root.replacingOccurrences(of: "\\", with: "/")) else { return nil }
      let prefix = base == "/" ? "/" : base + "/", windows = root.contains(/^[A-Za-z]:[\\\/]/)
      guard windows ? whole.lowercased().hasPrefix(prefix.lowercased()) : whole.hasPrefix(prefix) else { return nil }
      inside = String(whole.dropFirst(prefix.count))
    } else {
      let parts = raw.split(separator: "/").filter { $0 != "." }
      guard !parts.contains("..") else { return nil }
      inside = parts.joined(separator: "/")
    }
    guard !inside.isEmpty, !inside.contains(/[?*{}$<>|]/), explicit || !inside.contains(/\s/) else { return nil }
    let name = inside.split(separator: "/").last.map(String.init) ?? ""
    if ["AGENTS.md", "Dockerfile", "Gemfile", "LICENSE", "Makefile", "Podfile", "README", "SKILL.md"].contains(name) || name.hasPrefix(".") { return inside }
    if name.contains(/\.[A-Za-z][A-Za-z0-9+_-]{0,12}\z/) { return inside }
    // A name without an ending is a file only when it is written as a path.
    return inside.contains("/") && !name.contains(/\s/) ? inside : nil
  }
}
