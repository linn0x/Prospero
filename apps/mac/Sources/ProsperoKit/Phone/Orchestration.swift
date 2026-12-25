import Foundation

/// The runs of a computer with their tasks, workers and decisions, as the daemon
/// last told them. States are kept as the daemon's words, so that one this
/// version does not know never loses the rest.
public struct Orchestration: Decodable, Equatable, Sendable {
  public struct Automation: Decodable, Equatable, Sendable {
    public var state: String
    public var agent, accountId, approvalPolicy, workspace, cwd, workspacePath, branch, lastError: String?
    public var isRunning: Bool { state == "running" }
  }
  public struct Run: Decodable, Identifiable, Equatable, Sendable {
    public var id, objective, status: String
    public var coordinatorSessionId: String?
    public var graphRevision: Int64?
    public var automation: Automation?
    public var createdAt, updatedAt: Int64?
    public var isActive: Bool { status == "active" }
    /// Kept by a person, not by a coordinating agent.
    public var isManual: Bool { coordinatorSessionId == nil }
  }
  public struct Job: Decodable, Identifiable, Equatable, Sendable {
    public var id, runId, title, status: String
    public var spec, parentId, result: String?
    public var deps: [String]?
    public var updatedAt: Int64?
  }
  public struct Dispatch: Decodable, Identifiable, Equatable, Sendable {
    public var id, runId, taskId, sessionId, state: String
    public var worktreePath, outcome: String?
    public var startedAt, settledAt: Int64?
    public var isActive: Bool { state == "starting" || state == "running" }
  }
  public struct Gate: Decodable, Identifiable, Equatable, Sendable {
    public var id, runId, question, status: String
    public var taskId, decision: String?
    public var options: [String]?
    public var createdAt: Int64?
  }
  public struct Worktree: Decodable, Identifiable, Equatable, Sendable {
    public struct Inspection: Decodable, Equatable, Sendable {
      public var state: String
      public var targetRef, branch, message: String?
      public var checkedAt: Int64?
      public var aheadCommitCount, equivalentCommitCount: Int?
    }
    public struct Cleanup: Decodable, Equatable, Sendable { public var removedAt: Int64?; public var branchDeleted: Bool?; public var warning: String? }
    public var id, runId, path, state: String
    public var kind, taskId, dispatchId, repo, branch, lastError: String?
    public var runDeletedAt: Int64?
    public var lastInspection: Inspection?
    public var cleanup: Cleanup?

    /// A cleanup that happened counts for more than an older inspection.
    public var standing: String { state == "cleaned" || cleanup != nil ? "cleaned" : lastInspection?.state ?? state }
    /// Only what the computer found when it looked allows a cleanup.
    public var canClean: Bool { standing != "cleaned" && ["safe_to_clean", "equivalent"].contains(lastInspection?.state ?? "") }
  }

  public var runs: [Run] = []
  public var tasks: [Job] = []
  public var dispatches: [Dispatch] = []
  public var gates: [Gate] = []
  public var worktrees: [Worktree] = []

  public init() {}
  enum Key: String, CodingKey { case runs, tasks, dispatches, gates, worktreeAssets }
  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Key.self)
    func list<Item: Decodable>(_ key: Key) -> [Item] { ((try? fields.decodeIfPresent(Readable<Item>.self, forKey: key)) ?? nil)?.items ?? [] }
    runs = list(.runs); tasks = list(.tasks); dispatches = list(.dispatches); gates = list(.gates); worktrees = list(.worktreeAssets)
  }
  /// From a snapshot kept as any JSON.
  public init(_ snapshot: JSON?) {
    guard let snapshot, let data = try? JSONEncoder().encode(snapshot), let read = try? JSONDecoder().decode(Orchestration.self, from: data) else { return }
    self = read
  }

  /// Where a run stands and what it waits for.
  public struct Standing: Equatable, Sendable {
    public var tasks: [Job] = []
    public var done = 0, failed = 0, blocked = 0, cancelled = 0, waiting = 0
    /// Pending tasks of which every dependency is done.
    public var ready: Set<String> = []
    /// The worker now at each task, by the task.
    public var working: [String: Dispatch] = [:]
    public var gates: [Gate] = []
    public var canComplete = false
    public var progress: Double { tasks.isEmpty ? 0 : Double(done) / Double(tasks.count) }
  }

  public func standing(_ run: Run) -> Standing {
    var found = Standing()
    found.tasks = tasks.filter { $0.runId == run.id }
    let status = Dictionary(found.tasks.map { ($0.id, $0.status) }) { $1 }
    found.gates = gates.filter { $0.runId == run.id && $0.status == "pending" }.sorted { ($0.createdAt ?? 0, $0.id) < ($1.createdAt ?? 0, $1.id) }
    for dispatch in dispatches where dispatch.runId == run.id && dispatch.isActive {
      if let old = found.working[dispatch.taskId], (old.startedAt ?? 0) >= (dispatch.startedAt ?? 0) { continue }
      found.working[dispatch.taskId] = dispatch
    }
    for task in found.tasks {
      switch task.status {
      case "done": found.done += 1
      case "failed": found.failed += 1
      case "blocked": found.blocked += 1; found.waiting += 1
      case "cancelled": found.cancelled += 1
      case "pending": if (task.deps ?? []).allSatisfy({ status[$0] == "done" }) { found.ready.insert(task.id) } else { found.waiting += 1 }
      default: break
      }
    }
    found.canComplete = run.isActive && found.gates.isEmpty && found.working.isEmpty && run.automation?.isRunning != true
      && found.tasks.allSatisfy { $0.status == "done" || $0.status == "cancelled" }
    return found
  }

  /// The tasks of a run with what they depend on before them, and how deep each is.
  public static func ordered(_ tasks: [Job]) -> [(task: Job, depth: Int)] {
    let known = Dictionary(tasks.map { ($0.id, $0) }) { $1 }
    var depth: [String: Int] = [:]
    func level(_ id: String, _ path: Set<String>) -> Int {
      if let found = depth[id] { return found }
      // A dependency that leads back here counts for nothing.
      let above = (known[id]?.deps ?? []).filter { known[$0] != nil && !path.contains($0) }.map { level($0, path.union([id])) + 1 }.max() ?? 0
      depth[id] = above
      return above
    }
    var out: [(task: Job, depth: Int)] = [], placed = Set<String>()
    func place(_ task: Job, _ path: Set<String>) {
      guard !placed.contains(task.id), !path.contains(task.id) else { return }
      for dep in task.deps ?? [] { if let before = known[dep] { place(before, path.union([task.id])) } }
      guard placed.insert(task.id).inserted else { return }
      out.append((task, level(task.id, [])))
    }
    tasks.forEach { place($0, []) }
    return out
  }

  /// Whether following what tasks depend on ever comes back to where it began.
  public static func hasCycle(_ deps: [String: [String]]) -> Bool {
    var state: [String: Int] = [:]
    func visit(_ id: String) -> Bool {
      if state[id] == 1 { return true }
      if state[id] == 2 { return false }
      state[id] = 1
      defer { state[id] = 2 }
      return (deps[id] ?? []).contains { deps[$0] != nil && visit($0) }
    }
    return deps.keys.contains(where: visit)
  }
}
