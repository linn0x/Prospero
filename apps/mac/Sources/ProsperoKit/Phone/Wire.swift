import Foundation

// What a computer tells a phone, as in packages/protocol's schemas.ts. Fields a
// later daemon adds are ignored, and so are messages of an unknown type.

extension SessionStatus {
  public static let waitingApproval = Self(rawValue: "waiting_approval")
  public static let done = Self(rawValue: "done"), died = Self(rawValue: "died")
}

public struct SubagentInfo: Codable, Hashable, Identifiable, Sendable {
  public var id, name: String
  public var role, task, preview: String?
  public var status: String
  public var canMessage: Bool
  public var createdAt, updatedAt: Int64
  public var isLive: Bool { ["starting", "running", "waiting_input"].contains(status) }
}

public struct WireQueued: Codable, Hashable, Identifiable, Sendable {
  public var id, text, kind: String
  public var createdAt: Int64
  public var attachmentCount: Int
  /// A report the daemon queued itself: it starts its own turn and cannot steer the running one.
  public var `internal`: Bool?
}

public struct AgentControls: Codable, Hashable, Sendable {
  public var compact, model, mode: Bool
  public var currentModel, currentEffort, currentMode: String?
}

/// A session as a phone sees it.
public struct WireSession: Decodable, Hashable, Identifiable, Sendable {
  public struct Totals: Codable, Hashable, Sendable { public var costUsd: Double; public var inputTokens, outputTokens: Int64 }
  public var id: String
  public var agent: AgentKind
  public var kind: Session.Kind
  public var title, cwd: String
  public var status: SessionStatus
  public var createdAt: Int64
  public var revision: Int64?
  public var archived: Bool?
  public var nativeSession: NativeSession?
  public var accountId, accountName, approvalPolicy, model, effort, preview: String?
  public var pendingPermissions, pendingQuestions: Int?
  public var busySince: Int64?
  public var agentState: String?
  public var agentStateAt: Int64?
  public var messageQueue: [WireQueued]?
  public var agentControls: AgentControls?
  public var subagents: [SubagentInfo]?
  public var totals: Totals?

  public var isArchived: Bool { archived == true }
  public var isOver: Bool { ["completed", "done", "died", "failed", "killed", "cancelled", "error"].contains(status.rawValue) }
  public var isBusy: Bool { status == .running || status == .starting }
  public var needsApproval: Bool { status == .waitingApproval || (pendingPermissions ?? 0) > 0 }
  public var needsInput: Bool { status == .waitingInput || (pendingQuestions ?? 0) > 0 }
  public var needsAttention: Bool { attention().waiting }
  public var pending: Int { (pendingPermissions ?? 0) + (pendingQuestions ?? 0) }
}

public struct HostInfo: Decodable, Equatable, Sendable {
  public var name, daemonVersion: String
  public var protocolVersion: Int
  public var capabilities: [String]?
  public var platform, osVersion, arch: String?
  public var cpus: Int?
  public var memTotal, memFree, uptimeSec: Double?
  public var loadAvg: [Double]?
  public var daemonStartedAt: Int64?
  /// Whether the sessions live in tmux and so outlast the daemon.
  public var tmuxManaged: Bool?
}

public struct QuestionAnswer: Codable, Hashable, Sendable {
  public var questionId: String
  public var values: [String]
  public init(questionId: String, values: [String]) { self.questionId = questionId; self.values = values }
}
public struct UserAttachment: Codable, Hashable, Identifiable, Sendable { public var id, mimeType: String; public var name: String? }

/// One thing an agent did. Every kind in one shape; what a kind does not have is nil.
public struct ChatEvent: Decodable, Sendable {
  public var kind: String
  public var msgId, textId, delta, phase, agentId, callId, tool, summary, state, reqId, action, policy, reply: String?
  public var subagentId, status, text, message, turnId, finish, recordId, recordKind, title, detail: String?
  public var replace, hasMore, cancelled, canMessage, resolved, allowed: Bool?
  public var diff: FileDiff?
  public var diffs: [FileDiff]?
  public var resources: [String]?
  public var questions: [AgentQuestion]?
  public var answers: [QuestionAnswer]?
  public var subagent: SubagentInfo?
  public var attachments: [UserAttachment]?
  public var costUsd: Double?
  public var inputTokens, outputTokens, startedAt, durationMs: Int64?
  public var turn, step: Int?
}

public struct AgentModel: Codable, Hashable, Identifiable, Sendable {
  public var id, label: String
  public var description, defaultEffort: String?
  public var supportedEfforts: [String]
  public var isDefault: Bool?
}
public struct AgentPreset: Codable, Hashable, Identifiable, Sendable { public var id, name: String; public var description: String?; public var isDefault, custom: Bool? }
public struct AgentMode: Codable, Hashable, Identifiable, Sendable { public var id, label: String; public var description: String? }

public struct FsEntry: Codable, Hashable, Identifiable, Sendable {
  public var name, kind: String
  public var size, mtime: Int64
  public var id: String { name }
  public var isFolder: Bool { kind == "dir" }
}
public struct WireGitFile: Codable, Hashable, Identifiable, Sendable {
  public var path, index, worktree: String
  public var originalPath: String?
  public var untracked: Bool
  public var id: String { path }
  public var isStaged: Bool { !untracked && index != " " && index != "?" && !index.isEmpty }
  public var isUnstaged: Bool { untracked || (worktree != " " && !worktree.isEmpty) }
}
public struct GitState: Decodable, Equatable, Sendable {
  public var branch: String?
  public var ahead, behind: Int
  public var files: [WireGitFile]

  /// A partly staged file has two different patches and two sets of actions.
  public struct Change: Identifiable, Sendable {
    public struct ID: Hashable, Sendable { public var path: String; public var staged: Bool }
    public var file: WireGitFile
    public var staged: Bool
    public var id: ID { ID(path: file.path, staged: staged) }
    public var paths: [String] {
      guard (staged ? file.index : file.worktree) == "R", let old = file.originalPath else { return [file.path] }
      return [file.path, old]
    }
    /// The daemon restores the worktree from the index. A conflict has no single version to restore.
    public var canDiscard: Bool { !staged && !file.untracked && file.index != "D" && ["M", "D", "T"].contains(file.worktree) }
  }
  public var changes: [Change] {
    files.filter(\.isStaged).map { Change(file: $0, staged: true) } + files.filter(\.isUnstaged).map { Change(file: $0, staged: false) }
  }
}
public struct UsageWindow: Codable, Hashable, Sendable { public var label: String; public var utilization: Double; public var resetsAt: String? }
public struct UsageAccount: Decodable, Hashable, Sendable {
  public var agent: AgentKind
  public var accountId, accountName, source, subscription, reason: String?
  public var available: Bool
  public var costUsd: Double?
  public var inputTokens, outputTokens, lifetimeTokens: Int64?
  public var windows: [UsageWindow]
}
public struct WireUsage: Decodable, Equatable, Sendable {
  public var available: Bool
  public var subscription, reason: String?
  public var costUsd: Double?
  public var inputTokens, outputTokens: Int64?
  public var windows: [UsageWindow]?
  public var accounts: [UsageAccount]?
}
public struct ResumableConversation: Decodable, Hashable, Identifiable, Sendable {
  public var id, title, cwd: String
  public var agent: AgentKind
  public var preview: String?
  public var updatedAt: Int64
}
public struct WorkspaceBrief: Decodable, Equatable, Sendable { public var branch: String?; public var sizeBytes: Int64?; public var sizeComplete: Bool }
