import Foundation

/// A session that another one started, possibly with a different agent.
public struct ChildSession: Decodable, Hashable, Identifiable, Sendable {
  public var sessionId, task, status: String
  public var id: String { sessionId }
}

public struct NewChild: Encodable, Sendable {
  public var agent: AgentKind
  public var task: String
  public var workspace, accountId, model, effort: String?
  /// These name a model of a model source.
  public var sourceId, routeId, credentialId: String?
  public var revision: Int64?
  public init(agent: AgentKind, task: String) { self.agent = agent; self.task = task }
}

/// A task of an orchestration run that a session works on.
public struct LinkedTask: Decodable, Hashable, Sendable {
  public var title, spec, status: String
  public var deps: [String]
}

extension DaemonClient {
  public func children(of session: String) async throws -> [ChildSession] {
    struct Page: Decodable { var items: [ChildSession] }
    let page: Page = try await get("/v1/agent-sessions/\(session)/cross-model-children")
    return page.items
  }
  /// Answers with the id of the new session.
  public func create(_ child: NewChild, of session: String) async throws -> String {
    let made: ChildSession = try await post("/v1/agent-sessions/\(session)/cross-model-children", child, timeout: 180)
    return made.sessionId
  }

  public func task(of session: String) async throws -> LinkedTask? {
    struct Dispatch: Decodable { var taskId, sessionId: String; var startedAt: Int64 }
    let all: [Dispatch] = try await get("/v1/dispatches")
    guard let last = all.filter({ $0.sessionId == session }).max(by: { $0.startedAt < $1.startedAt }) else { return nil }
    return try await get("/v1/tasks/\(last.taskId)")
  }

  /// What an agent's own helper did, as plain text.
  public func work(of helper: String, in session: String) async throws -> String {
    struct Snapshot: Decodable { var events: [JSON] }
    let found: Snapshot = try await get("/v1/agent-sessions/\(session)/subagents/\(helper)/events", timeout: 30)
    return HelperWork.text(found.events)
  }

  /// Tokens used so far; nil when the agent does not say.
  public func tokens(of session: String) async throws -> Int64? {
    struct Used: Decodable { var available: Bool; var inputTokens, outputTokens: Int64? }
    let used: Used = try await get("/v1/usage", ["sid": session], timeout: 25)
    return used.available && (used.inputTokens != nil || used.outputTokens != nil) ? (used.inputTokens ?? 0) + (used.outputTokens ?? 0) : nil
  }
}

public enum HelperWork {
  /// Pieces of one message follow each other; everything else gets a paragraph.
  public static func text(_ events: [JSON]) -> String {
    var parts: [(id: String, text: String)] = []
    for event in events {
      func string(_ keys: String...) -> String { keys.lazy.compactMap { event[$0]?.string }.first { !$0.isEmpty } ?? "" }
      let kind = string("kind")
      if kind == "tool.start" || kind == "tool.end" {
        let id = "tool" + string("callId"), name = string("toolName", "tool", "name"), more = string("summary", "output", "text")
        if let at = parts.firstIndex(where: { $0.id == id && id != "tool" }) { if !more.isEmpty, !parts[at].text.contains(more) { parts[at].text += "\n" + more } }
        else { parts.append((id, "› " + name + (more.isEmpty ? "" : "\n" + more))) }
        continue
      }
      let text = string("text", "message", "summary"), id = kind + string("msgId", "textId")
      if text.isEmpty { continue }
      if let last = parts.last, last.id == id, id != kind {
        // Some agents repeat the whole text, others send what is new.
        parts[parts.count - 1].text = event["replace"]?.bool == true || text.hasPrefix(last.text) ? text : last.text + text
      } else { parts.append((id, text)) }
    }
    return parts.map(\.text).joined(separator: "\n\n")
  }
}
