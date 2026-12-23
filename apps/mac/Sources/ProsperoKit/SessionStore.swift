import Foundation
import Observation

/// Everything the daemon knows about sessions and projects, kept current from
/// its event stream. One per app; windows only read it.
@MainActor @Observable
public final class SessionStore {
  public enum Link: Equatable, Sendable { case connecting, online, offline(String) }

  public private(set) var link: Link = .connecting
  public private(set) var sessions: [String: Session] = [:]
  public private(set) var workspaces: [Workspace] = []
  public private(set) var tabs: [String: WorkspaceTabs] = [:]
  public private(set) var health: DaemonHealth?
  /// The first complete read has arrived, so an empty list means "none".
  public private(set) var loaded = false

  @ObservationIgnored public private(set) var client: DaemonClient?
  @ObservationIgnored private let locate: @Sendable () -> DaemonEndpoint?
  @ObservationIgnored private var sequence: Int64 = 0
  @ObservationIgnored private var pending: [ChangeEvent] = []
  @ObservationIgnored private var runner: Task<Void, Never>?
  @ObservationIgnored private var flusher: Task<Void, Never>?
  /// Full reads and targeted reads, for tests and diagnostics.
  @ObservationIgnored public private(set) var reads = (full: 0, targeted: 0)

  public init(locate: @escaping @Sendable () -> DaemonEndpoint?) { self.locate = locate }

  public func start() {
    guard runner == nil else { return }
    runner = Task { [weak self] in
      var failures = 0
      while !Task.isCancelled {
        guard let self else { return }
        let began = ContinuousClock.now
        await self.follow()
        failures = ContinuousClock.now - began > .seconds(5) ? 0 : failures + 1
        try? await Task.sleep(for: .milliseconds(min(2000, 100 << min(failures, 5))))
      }
    }
  }

  public func stop() {
    runner?.cancel(); runner = nil
    flusher?.cancel(); flusher = nil
  }

  /// One connection: read everything, then apply changes until it ends. Data
  /// already on screen stays there while the daemon is away.
  private func follow() async {
    guard let endpoint = locate() else {
      link = .offline("The Prospero daemon is not running.")
      return
    }
    let client = DaemonClient(endpoint)
    self.client = client
    pending = []
    do {
      try await load(client)
      link = .online
      for try await event in client.events(scope: "sessions", after: sequence) {
        guard case .change(let change) = event else { return }
        pending.append(change)
        flushSoon(client)
      }
    } catch is CancellationError {
    } catch { link = .offline(error.localizedDescription) }
  }

  private func load(_ client: DaemonClient) async throws {
    reads.full += 1
    async let counts = client.counts()
    async let active = client.activeSessions()
    async let archived = client.sessions(archived: true)
    async let projects = client.workspaces()
    async let tabList = try? client.workspaceTabs()
    async let health = try? client.health()
    let (c, a, r, p, t, h) = try await (counts, active, archived, projects, tabList, health)
    try Task.checkCancellation()
    let next = Dictionary((a.items + r.items).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    if next != sessions { sessions = next }
    if p.items != workspaces { workspaces = p.items }
    if let t { apply(t) }
    if let h { self.health = h }
    // The oldest of the reads: a change between them is then applied twice, never missed.
    sequence = min(c.latestSeq, a.latestSeq, r.latestSeq, p.latestSeq)
    loaded = true
  }

  private func apply(_ list: WorkspaceTabsList) {
    let next = Dictionary(list.items.map { ($0.workspace, $0) }, uniquingKeysWith: { first, _ in first })
    if next != tabs { tabs = next }
  }

  /// One flush at a time; changes that arrive meanwhile join the next one.
  private func flushSoon(_ client: DaemonClient) {
    guard flusher == nil else { return }
    flusher = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(16))
      while let self, !self.pending.isEmpty, !Task.isCancelled, self.client?.endpoint == client.endpoint {
        let changes = self.pending
        self.pending = []
        do {
          if try await !self.patch(changes, client) { try await self.load(client) }
        } catch {
          self.pending = changes + self.pending
          try? await Task.sleep(for: .milliseconds(250))
        }
      }
      self?.flusher = nil
    }
  }

  /// Reads only the changed sessions. Returns false when lists or counts may
  /// have changed too, which needs a full read.
  private func patch(_ changes: [ChangeEvent], _ client: DaemonClient) async throws -> Bool {
    var next = sequence
    for change in changes.sorted(by: { $0.seq < $1.seq }) where change.seq > next {
      guard change.seq == next + 1 else { return false }
      next = change.seq
    }
    let ids = Set(changes.filter { $0.kind == "session.updated" }.map(\.entityId))
    let other = changes.contains { $0.kind != "session.updated" && $0.kind != "workspace.tabs" }
    guard !other, ids.count <= 100, ids.allSatisfy({ sessions[$0] != nil }) else { return false }
    reads.targeted += 1
    if changes.contains(where: { $0.kind == "workspace.tabs" }) { apply(try await client.workspaceTabs()) }
    if !ids.isEmpty {
      let found = try await client.lookup(Array(ids)).items
      guard found.count == ids.count else { return false }
      for session in found {
        guard let old = sessions[session.id], old.isArchived == session.isArchived,
          old.needsAttention == session.needsAttention, old.workspace == session.workspace else { return false }
      }
      for session in found { adopt(session) }
    }
    sequence = max(sequence, next)
    return true
  }

  /// Shows the result of an action at once; the event for it follows.
  public func adopt(_ session: Session) {
    if let old = sessions[session.id], old.revision > session.revision { return }
    if sessions[session.id] != session { sessions[session.id] = session }
  }
}
