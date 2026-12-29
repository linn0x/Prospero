/// Rank, badge and notification policy for both representations of a session.
/// A read receipt is a daemon turn stamp. Phone and host clocks can disagree.
public struct SessionAttention: Equatable, Sendable {
  public let waiting, working, finished, unread, notify: Bool
  public let rank: Int
  public let stamp: Int64

  public static func decide(
    status: SessionStatus, kind: Session.Kind, archived: Bool, pending: Int,
    phase: String?, at: Int64?, busySince: Int64?, fallback: Int64,
    readAt: Int64? = nil, visible: Bool = false
  ) -> Self {
    let stamp = at ?? busySince ?? fallback
    let waiting = !archived && (pending > 0 || phase == "waiting" || status == .waitingInput ||
      status == .waitingPermission || status == .waitingApproval)
    let finished = !archived && !waiting && (phase == "finished" ||
      ["completed", "done", "died", "failed", "killed", "cancelled", "error"].contains(status.rawValue))
    let working = !archived && !waiting && !finished && (phase == "working" || status == .starting ||
      (status == .running && (kind == .structured || busySince != nil)))
    let unread = (waiting || finished) && !visible && (readAt.map { $0 < stamp } ?? true)
    return Self(waiting: waiting, working: working, finished: finished, unread: unread, notify: unread,
                rank: waiting ? 0 : unread ? 1 : working ? 2 : 3, stamp: stamp)
  }
}

public extension Session {
  func attention(readAt: Int64? = nil, visible: Bool = false) -> SessionAttention {
    .decide(status: status, kind: kind, archived: isArchived, pending: 0,
            phase: agentState, at: agentStateAt, busySince: busySince, fallback: createdAt,
            readAt: readAt, visible: visible)
  }
}

public extension WireSession {
  func attention(readAt: Int64? = nil, visible: Bool = false) -> SessionAttention {
    .decide(status: status, kind: kind, archived: isArchived, pending: pending,
            phase: agentState, at: agentStateAt, busySince: busySince, fallback: createdAt,
            readAt: readAt, visible: visible)
  }
}
