import Foundation

/// A string from the daemon that may gain values in later versions.
public protocol OpenValue: RawRepresentable, Codable, Hashable, Sendable where RawValue == String {
  init(rawValue: String)
}

public struct AgentKind: OpenValue {
  public var rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public static let claude = Self(rawValue: "claude"), codex = Self(rawValue: "codex")
  public static let shell = Self(rawValue: "shell"), custom = Self(rawValue: "custom")

  /// Only launchers that translate policy into CLI arguments offer a TUI policy.
  public var terminalPolicy: Bool { ["codex", "claude", "agy"].contains(rawValue) }
  /// Headless agy can run in Plan mode, but has no interactive approval channel.
  public var chatApprovals: Bool { rawValue != "agy" }
}

public struct SessionStatus: OpenValue {
  public var rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public static let idle = Self(rawValue: "idle"), starting = Self(rawValue: "starting")
  public static let running = Self(rawValue: "running"), failed = Self(rawValue: "failed")
  public static let completed = Self(rawValue: "completed")
  public static let waitingPermission = Self(rawValue: "waiting_permission")
  public static let waitingInput = Self(rawValue: "waiting_input")
}

public struct NativeSession: Codable, Hashable, Sendable {
  public var runtimeId: String
  public var nativeId: String?
  public var managed: Bool
  public var state: String
  public var error: String?
}

public struct Session: Codable, Hashable, Identifiable, Sendable {
  public enum Kind: String, Codable, Sendable { case structured, pty }
  public var id: String
  public var agent: AgentKind
  public var kind: Kind
  public var title: String
  public var workspace: String
  public var lifecycle: String
  public var status: SessionStatus
  public var accountId, model, effort, approvalPolicy: String?
  public var busySince: Int64?
  public var agentState: String?
  public var agentStateAt: Int64?
  public var createdAt, updatedAt, revision: Int64
  public var nativeSession: NativeSession?

  /// A session that is still being archived stays in the active list.
  public var isArchived: Bool { lifecycle == "archived" && nativeSession?.state != "archiving" }
  public var needsAttention: Bool { attention().waiting }
}

public struct SessionPage: Decodable, Sendable {
  public var items: [Session]
  public var nextCursor: String?
  public var latestSeq: Int64
}

public struct SessionLookup: Decodable, Sendable {
  public var items: [Session]
  public var missingIds: [String]
}

public struct SessionCounts: Codable, Hashable, Sendable {
  public var total, active, archived, attention, latestSeq: Int64
}

public struct Workspace: Codable, Hashable, Identifiable, Sendable {
  public var workspace: String
  public var summary: SessionCounts
  public var id: String { workspace }
  public var name: String { (workspace as NSString).lastPathComponent }
}

public struct WorkspacePage: Decodable, Sendable {
  public var items: [Workspace]
  public var nextCursor: String?
  public var latestSeq: Int64
}

/// The tabs of one project, shared with the phone.
public struct WorkspaceTabs: Codable, Hashable, Sendable {
  public var workspace: String
  public var openSessionIds: [String]
  public var activeSessionId, splitSessionId: String?
  public var updatedAt, revision: Int64
}

public struct WorkspaceTabsList: Decodable, Sendable { public var items: [WorkspaceTabs] }

public struct DaemonHealth: Decodable, Sendable {
  public var apiVersion: Int
  public var daemonVersion, buildId, status: String
  public var activeRuntimeSessions: Int
  public var capabilities: [String]?
}

public struct ChangeEvent: Decodable, Equatable, Sendable {
  public var scope, kind, entityId: String
  public var seq: Int64
  public init(scope: String, kind: String, entityId: String, seq: Int64) {
    self.scope = scope; self.kind = kind; self.entityId = entityId; self.seq = seq
  }
}

public struct NewTerminal: Encodable, Sendable {
  public var title, workspace: String
  public var size: Size
  public var agent: AgentKind
  public var command, accountId, model, effort: String?
  public var approvalPolicy = "standard"
  public struct Size: Encodable, Sendable { public var cols, rows: UInt16 }
  public init(title: String, workspace: String, agent: AgentKind, command: String? = nil, size: TerminalSize = .init(cols: 120, rows: 40)) {
    self.title = title; self.workspace = workspace; self.agent = agent; self.command = command
    self.size = .init(cols: size.cols, rows: size.rows)
  }
}

public struct NewAgentSession: Encodable, Sendable {
  public var agent: AgentKind
  public var title, workspace: String
  public var approvalPolicy: String
  public var autoApprove: Bool
  public var mode, model, effort, agentPreset, accountId: String?
  public init(agent: AgentKind, title: String, workspace: String, approvalPolicy: String = "standard") {
    self.agent = agent; self.title = title; self.workspace = workspace
    self.approvalPolicy = approvalPolicy; autoApprove = approvalPolicy == "yolo"
  }
}
