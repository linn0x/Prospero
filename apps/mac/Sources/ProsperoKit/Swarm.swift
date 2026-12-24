import Foundation

/// A group of agents that works on one goal and talks on a board.
public struct SwarmSummary: Decodable, Hashable, Identifiable, Sendable {
  public var id, title, goal, workspace, status: String
  public var mode, latestPostPreview: String?
  public var coordinatorSessionId: String
  public var memberCount, workingCount, waitingCount, postCount: Int
  /// Of all its members; a blackboard's explorers come and go.
  public var sessionIds: [String]?
  public var createdAt, updatedAt: Int64
  public var isActive: Bool { status == "active" }
  public var isBlackboard: Bool { mode == "blackboard" }
  /// The id of its pane among the tabs.
  public var pane: String { Self.pane(id) }
  public static func pane(_ id: String) -> String { prefix + id }
  public static func parse(_ pane: String) -> String? { pane.hasPrefix(prefix) ? String(pane.dropFirst(prefix.count)) : nil }
  private static let prefix = "swarm:"
}

public struct SwarmMember: Decodable, Hashable, Identifiable, Sendable {
  public var name, role, sessionId, agent, state: String
  public var groupName, accountId, model, effort, wakeMode: String?
  public var workspaceMode, workspacePath: String
  public var lastPostSeq: Int64?
  public var pendingPermissions, pendingQuestions: Int?
  public var id: String { name }
  public var isCoordinator: Bool { role == "coordinator" }
  public var isKilled: Bool { state == "killed" }
  /// It has a folder of its own, which may hold work that is not merged.
  public var hasWorktree: Bool { workspaceMode != "inherit" }
  public var waiting: Int { (pendingPermissions ?? 0) + (pendingQuestions ?? 0) }
}

public struct SwarmChannel: Decodable, Hashable, Identifiable, Sendable {
  public var name, topic: String
  public var archived: Bool
  public var id: String { name }
}

public struct SwarmPost: Decodable, Hashable, Identifiable, Sendable {
  public struct Picture: Decodable, Hashable, Sendable { public var path, caption: String }
  public var seq: Int64
  public var channel, author, kind, body: String
  public var screenshots: [Picture]
  public var createdAt: Int64
  public var id: Int64 { seq }
  /// The first line that says something, without whom it was for.
  public var summary: String {
    let plain = text.replacingOccurrences(of: "[done]", with: "").replacingOccurrences(of: #"^\s*(@\S+\s+)+"#, with: "", options: .regularExpression)
    return String((plain.split(separator: "\n").first { !$0.allSatisfy(\.isWhitespace) } ?? "").trimmingCharacters(in: .whitespaces).prefix(300))
  }
  /// Without the lines that only name its pictures, which are shown below it.
  public var text: String {
    guard !screenshots.isEmpty else { return body }
    return body.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
      !line.drop { " -*".contains($0) }.lowercased().hasPrefix("screenshot:")
    }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

public struct SwarmPicture: Decodable, Hashable, Identifiable, Sendable {
  public var path, caption, author: String
  public var seq, createdAt: Int64
  public var id: String { "\(seq):\(path)" }
  public init(path: String, caption: String, author: String, seq: Int64, createdAt: Int64) { self.path = path; self.caption = caption; self.author = author; self.seq = seq; self.createdAt = createdAt }
}

public struct SwarmOverview: Decodable, Hashable, Sendable {
  public struct Thread: Decodable, Hashable, Identifiable, Sendable { public var id, title, goal: String; public var tasks: [String] }
  public var goalTitle, goalLine: String
  public var tasks: [String: String]
  public var threads: [Thread]
}

public struct SwarmFact: Decodable, Hashable, Identifiable, Sendable { public var id, description, creator: String; public var createdAt: Int64 }
public struct SwarmHint: Decodable, Hashable, Identifiable, Sendable { public var id, content, creator: String }
public struct SwarmIntent: Decodable, Hashable, Identifiable, Sendable {
  public var id, description, kind, status, creator: String
  public var from: [String]
  public var toFactId, workerName, sessionId: String?
  public var isOpen: Bool { status == "open" || status == "running" }
}
public struct SwarmBlackboard: Decodable, Hashable, Sendable {
  public struct Config: Decodable, Hashable, Sendable { public var paused: Bool; public var maxConcurrency: Int; public var exploreAgent, exploreModel: String? }
  public struct Reason: Decodable, Hashable, Sendable { public var id, status: String; public var sessionId: String? }
  public var origin, goal: String
  public var config: Config
  public var facts: [SwarmFact]
  public var intents: [SwarmIntent]
  public var hints: [SwarmHint]
  public var activeReason: Reason?
}

public struct SwarmDetail: Decodable, Hashable, Sendable {
  public var swarm: SwarmSummary
  public var overview: SwarmOverview
  public var channels: [SwarmChannel]
  public var members: [SwarmMember]
  public var posts: [SwarmPost]
  public var screenshots: [SwarmPicture]
  public var blackboard: SwarmBlackboard?

  /// Takes what is newer: a reading since a post brings only later posts.
  public func updated(with next: SwarmDetail) -> SwarmDetail {
    var result = next, seen = Set(next.posts.map(\.seq)), shown = Set(next.screenshots.map(\.id))
    result.posts = (posts.filter { seen.insert($0.seq).inserted } + next.posts).sorted { $0.seq < $1.seq }
    result.screenshots = screenshots.filter { shown.insert($0.id).inserted } + next.screenshots
    result.blackboard = next.blackboard ?? blackboard
    return result
  }

  /// Everything there is to see, also what is attached to posts, oldest first.
  public var pictures: [SwarmPicture] {
    var seen: Set<String> = []
    let attached = posts.flatMap { post in post.screenshots.map { SwarmPicture(path: $0.path, caption: $0.caption, author: post.author, seq: post.seq, createdAt: post.createdAt) } }
    return (screenshots + attached).filter { seen.insert($0.id).inserted }.sorted { $0.seq < $1.seq }
  }

  /// The coordinator, then the workers by group.
  public var roster: [(group: String?, members: [SwarmMember])] {
    var groups: [String?] = [], found: [String?: [SwarmMember]] = [:]
    for member in members where !member.isCoordinator { if found[member.groupName, default: []].isEmpty { groups.append(member.groupName) }; found[member.groupName, default: []].append(member) }
    let ordered = groups.filter { $0 != nil } + groups.filter { $0 == nil }
    let lead = members.filter(\.isCoordinator)
    return (lead.isEmpty ? [] : [(nil, lead)]) + ordered.map { ($0, found[$0] ?? []) }
  }

  /// The daemon does not record who works on a thread; its text names them.
  public func members(of thread: SwarmOverview.Thread) -> [SwarmMember] {
    let words = Set(([thread.id, thread.title, thread.goal] + thread.tasks.flatMap { [$0, overview.tasks[$0] ?? ""] }).joined(separator: " ").lowercased()
      .split { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }.map(String.init))
    return members.filter { member in words.contains(member.name.lowercased()) || member.groupName.map { words.contains($0.lowercased()) } == true }
  }
  public func reports(of thread: SwarmOverview.Thread) -> [SwarmPost] {
    let names = Set(members(of: thread).map(\.name))
    return posts.filter { ($0.kind == "done" || $0.body.contains("[done]")) && (names.contains($0.author) || $0.body.lowercased().contains(thread.id.lowercased())) }.suffix(3)
  }
}

public struct SwarmStall: Decodable, Hashable, Sendable { public var stalled: Bool; public var summary: String }

public struct SwarmResult: Decodable, Sendable {
  public var ok: Bool
  public var swarms: [SwarmSummary]?
  public var swarm: SwarmDetail?
  public var stall: SwarmStall?
  public var warning: String?
  public var error: FeatureError?
}

/// How the agents of a swarm run.
public struct SwarmRuntime: Sendable {
  public var agent: String
  public var account, model, effort: String?
  public var source: (id: String, route: String, revision: Int64)?
  public init(agent: String, account: String? = nil, model: String? = nil, effort: String? = nil, source: (id: String, route: String, revision: Int64)? = nil) {
    self.agent = agent; self.account = account; self.model = model; self.effort = effort; self.source = source
  }
  var fields: [String: JSON?] { [
    "agent": .string(agent), "accountId": account.map(JSON.string), "model": model.map(JSON.string), "effort": effort.map(JSON.string),
    "sourceId": source.map { .string($0.id) }, "routeId": source.map { .string($0.route) }, "revision": source.map { .int($0.revision) },
  ] }
}

public enum SwarmAction: Sendable {
  case create(goal: String, title: String, workspace: String, SwarmRuntime, prompt: String, monitored: Bool)
  case createBlackboard(goal: String, title: String, workspace: String, SwarmRuntime, origin: String, hint: String, bootstrap: Bool, concurrency: Int, explorer: SwarmRuntime?)
  case rename(String), archive, delete, checkStall
  case add(name: String, brief: String, SwarmRuntime, folder: String, fork: String?, copies: Int, tasks: [String], channels: [String])
  case post(String, channel: String?)
  case addChannel(String, topic: String)
  case model(member: String, SwarmRuntime, reason: String, force: Bool)
  case kill(String, discard: Bool)
  case hint(String), intent(from: String, String)
  case conclude(String, String?), abandon(String), complete(facts: [String], String), control(String)

  /// Starting and stopping agents takes long.
  var timeout: Double { switch self { case .create, .createBlackboard, .add, .model, .kill: 180; default: 45 } }

  func json(_ swarm: String?) -> JSON {
    func make(_ kind: String, _ more: [String: JSON?] = [:]) -> JSON { .object((["kind": .string(kind), "swarmId": swarm.map(JSON.string)] as [String: JSON?]).merging(more) { $1 }.compactMapValues { $0 }) }
    func some(_ text: String) -> JSON? { let text = text.trimmingCharacters(in: .whitespacesAndNewlines); return text.isEmpty ? nil : .string(text) }
    func list(_ texts: [String]) -> JSON? { texts.isEmpty ? nil : .list(texts.map(JSON.string)) }
    switch self {
    case .create(let goal, let title, let workspace, let runtime, let prompt, let monitored):
      return make("create", ["mode": "collaborative", "goal": some(goal), "title": some(title), "workspace": .string(workspace), "initialPrompt": some(prompt), "monitorEnabled": .bool(monitored)].merging(runtime.fields) { $1 })
    case .createBlackboard(let goal, let title, let workspace, let runtime, let origin, let hint, let bootstrap, let concurrency, let explorer):
      let config: [String: JSON?] = ["bootstrapEnabled": .bool(bootstrap), "maxIntentsPerReason": 4, "maxConcurrency": .int(Int64(concurrency)), "paused": false,
        "exploreAgent": explorer.map { .string($0.agent) }, "exploreAccountId": explorer?.account.map(JSON.string), "exploreModel": explorer?.model.map(JSON.string), "exploreEffort": explorer?.effort.map(JSON.string)]
      return make("create", ["mode": "blackboard", "goal": some(goal), "title": some(title), "workspace": .string(workspace), "origin": some(origin), "initialHints": some(hint).map { .list([$0]) },
        "blackboardConfig": .object(config.compactMapValues { $0 })].merging(runtime.fields) { $1 })
    case .rename(let title): return make("title", ["title": .string(title), "caller": "user"])
    case .archive: return make("archive")
    case .delete: return make("delete")
    case .checkStall: return make("check_stall", ["forcePost": true])
    case .add(let name, let brief, let runtime, let folder, let fork, let copies, let tasks, let channels):
      return make("add", ["name": .string(name), "brief": .string(brief), "workspace": .string(folder), "fork": fork.map(JSON.string), "n": tasks.isEmpty && copies > 1 ? .int(Int64(copies)) : nil,
        "tasks": list(tasks), "channels": list(channels), "addedBy": "user"].merging(runtime.fields) { $1 })
    case .post(let text, let channel): return make("post", ["text": .string(text), "channel": channel.map(JSON.string), "author": "user"])
    case .addChannel(let name, let topic): return make("channel", ["op": "create", "channel": .string(name), "topic": some(topic), "name": "user"])
    case .model(let member, let runtime, let reason, let force): return make("model", ["name": .string(member), "reason": some(reason), "force": force ? true : nil, "caller": "user"].merging(runtime.fields) { $1 })
    case .kill(let member, let discard): return make("kill", ["name": .string(member), "forceCleanupWorktree": discard ? true : nil, "caller": "user"])
    case .hint(let text): return make("blackboard_hint", ["content": .string(text), "creator": "user"])
    case .intent(let fact, let text): return make("blackboard_intent", ["fromFacts": .list([.string(fact)]), "description": .string(text), "creator": "user"])
    case .conclude(let intent, let text): return make("blackboard_conclude", ["intentId": .string(intent), "description": text.map(JSON.string), "forcePrompt": text == nil ? true : nil, "creator": "user"])
    case .abandon(let intent): return make("blackboard_abandon", ["intentId": .string(intent)])
    case .complete(let facts, let text): return make("blackboard_complete", ["fromFacts": .list(facts.map(JSON.string)), "description": .string(text), "creator": "user"])
    case .control(let op): return make("blackboard_control", ["op": .string(op)])
    }
  }
}

extension DaemonClient {
  public func swarms() async throws -> [SwarmSummary] {
    struct Page: Decodable { var swarms: [SwarmSummary] }
    let page: Page = try await get("/v1/swarms")
    return page.swarms
  }
  public func swarm(_ id: String, since: Int64?) async throws -> SwarmDetail {
    struct Page: Decodable { var swarm: SwarmDetail }
    let page: Page = try await get("/v1/swarms/\(id)", ["sinceSeq": since.map(String.init)])
    return page.swarm
  }
  @discardableResult
  public func swarm(_ action: SwarmAction, _ id: String? = nil) async throws -> SwarmResult {
    let result: SwarmResult = try await post("/v1/swarms", action.json(id), timeout: action.timeout)
    guard result.ok else { throw result.error ?? FeatureError(code: "", message: "Swarm") }
    return result
  }
}

public enum SwarmText {
  /// As the daemon takes it: lower case, other signs become dashes.
  public static func name(_ text: String, limit: Int = 24) -> String {
    var out = ""
    for sign in text.lowercased() {
      if sign.isASCII, sign.isLetter || sign.isNumber || sign == "_" { out.append(sign) } else if !out.isEmpty, out.last != "-" { out.append("-") }
      if out.count == limit { break }
    }
    while let last = out.last, last == "-" || last == "_" { out.removeLast() }
    while let first = out.first, first == "_" { out.removeFirst() }
    return out
  }
  public static func isFree(_ name: String) -> Bool { !name.isEmpty && !["all", "user", "system"].contains(name) && !name.hasPrefix("coordinator") }

  /// The daemon names the sessions of a swarm so. Known before the swarm itself is.
  public static func isMember(_ title: String) -> Bool { title.hasPrefix("[Swarm] ") || title.hasPrefix("[Blackboard] ") }

  /// Members and channels that a post names become links, outside code.
  public static func linked(_ text: String, in detail: SwarmDetail) -> String {
    let known = Set(detail.members.map { $0.name.lowercased() } + detail.channels.map { "#" + $0.name.lowercased() })
    var fenced = false
    return text.components(separatedBy: "\n").map { line in
      if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { fenced.toggle(); return line }
      if fenced || !line.contains("@") { return line }
      return line.components(separatedBy: "`").enumerated().map { index, part in
        index % 2 == 1 ? part : part.replacing(/(^|[\s(,;:，。、（])@(#?[A-Za-z0-9_-]+)/) { found in
          known.contains(found.2.lowercased()) ? "\(found.1)[@\(found.2)](\(scheme)\(found.2.hasPrefix("#") ? "channel" : "member")/\(found.2.drop { $0 == "#" }))" : String(found.0)
        }
      }.joined(separator: "`")
    }.joined(separator: "\n")
  }
  private static let scheme = "prospero-swarm:"
  /// Whom such a link means.
  public static func target(of link: String) -> (isChannel: Bool, name: String)? {
    guard link.hasPrefix(scheme) else { return nil }
    let parts = link.dropFirst(scheme.count).split(separator: "/")
    return parts.count == 2 ? (parts[0] == "channel", String(parts[1])) : nil
  }

  /// The mention being typed at the end of a text, without its "@".
  public static func mention(in text: String) -> String? {
    guard let at = text.lastIndex(of: "@"), at == text.startIndex || text[text.index(before: at)].isWhitespace else { return nil }
    let rest = text[text.index(after: at)...]
    return rest.allSatisfy { $0.isLetter || $0.isNumber || "#-_".contains($0) } ? String(rest) : nil
  }
  public static func mentions(_ typed: String, in detail: SwarmDetail) -> [String] {
    let typed = typed.lowercased()
    let all = ["all"] + detail.members.filter { !$0.isKilled }.map(\.name) + detail.channels.filter { !$0.archived }.map { "#" + $0.name }
    return all.filter { typed.isEmpty || $0.lowercased().contains(typed) }.sorted { a, b in (a.lowercased().hasPrefix(typed) ? 0 : 1) < (b.lowercased().hasPrefix(typed) ? 0 : 1) }
  }
}

/// Where the facts and intents of a blackboard stand: what follows from
/// something is in a column further right.
public struct SwarmGraph: Equatable, Sendable {
  public struct Node: Equatable, Sendable { public var id: String; public var x, y: Double }
  public struct Edge: Equatable, Sendable { public var from, to: String; public var status: String }
  public static let width = 196.0, height = 68.0, gapX = 56.0, gapY = 20.0, padding = 20.0
  public private(set) var nodes: [Node] = []
  public private(set) var edges: [Edge] = []
  public private(set) var size = (width: 0.0, height: 0.0)
  public static func == (a: Self, b: Self) -> Bool { a.nodes == b.nodes && a.edges == b.edges }

  public init(_ board: SwarmBlackboard) {
    let ids = board.facts.map(\.id) + board.intents.map(\.id), known = Set(ids)
    for intent in board.intents {
      for from in intent.from where known.contains(from) { edges.append(Edge(from: from, to: intent.id, status: intent.status)) }
      if let to = intent.toFactId, known.contains(to) { edges.append(Edge(from: intent.id, to: to, status: intent.status)) }
    }
    var depth: [String: Int] = [:]
    // A circle must not go on for ever.
    for _ in 0..<max(1, min(ids.count, 200)) {
      var moved = false
      for edge in edges { let next = depth[edge.from, default: 0] + 1; if next > depth[edge.to, default: 0], next <= ids.count { depth[edge.to] = next; moved = true } }
      if !moved { break }
    }
    var columns: [Int: [String]] = [:]
    for id in ids { columns[depth[id, default: 0], default: []].append(id) }
    let order = columns.keys.sorted(), tallest = Double(columns.values.map(\.count).max() ?? 0)
    size = (Self.padding * 2 + Double(order.count) * (Self.width + Self.gapX) - (order.isEmpty ? 0 : Self.gapX), Self.padding * 2 + tallest * (Self.height + Self.gapY) - (tallest > 0 ? Self.gapY : 0))
    for (column, key) in order.enumerated() {
      let list = columns[key] ?? [], tall = Double(list.count) * (Self.height + Self.gapY) - Self.gapY
      for (row, id) in list.enumerated() { nodes.append(Node(id: id, x: Self.padding + Double(column) * (Self.width + Self.gapX), y: (size.height - tall) / 2 + Double(row) * (Self.height + Self.gapY))) }
    }
  }
}
