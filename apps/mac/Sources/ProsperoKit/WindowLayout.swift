import Foundation

/// One tab: a split tree of sessions and the pane that has the keyboard.
public struct SessionTab: Codable, Hashable, Identifiable, Sendable {
  public var id: UUID
  public var tree: PaneTree
  public var focused: String
  public init(_ session: String, id: UUID = UUID()) { self.id = id; tree = .leaf(session); focused = session }
}

public struct TabGroup: Codable, Hashable, Sendable {
  public var tabs: [SessionTab] = []
  public var selected: UUID?
  public init() {}

  public var index: Int? { tabs.firstIndex { $0.id == selected } }
  public var current: SessionTab? { index.map { tabs[$0] } }
  public var sessions: [String] { tabs.flatMap(\.tree.sessions) }
  func index(of session: String) -> Int? { tabs.firstIndex { $0.tree.contains(session) } }
}

/// What one window shows: a group of tabs for every project visited in it.
/// A session appears at most once per window.
public struct WindowLayout: Codable, Hashable, Sendable {
  public private(set) var groups: [String: TabGroup] = [:]
  public var workspace: String?
  public init() {}

  public var group: TabGroup { workspace.flatMap { groups[$0] } ?? TabGroup() }
  public var tab: SessionTab? { group.current }
  public var sessions: Set<String> { Set(groups.values.flatMap(\.sessions)) }

  private mutating func edit(_ change: (inout TabGroup) -> Void) {
    if let workspace { change(&groups[workspace, default: TabGroup()]) }
  }

  /// Shows a session, in the tab that already has it or a new one after the current.
  public mutating func open(_ session: String, in workspace: String) {
    self.workspace = workspace
    edit { group in
      if let index = group.index(of: session) {
        group.tabs[index].focused = session
        group.selected = group.tabs[index].id
      } else {
        let tab = SessionTab(session)
        group.tabs.insert(tab, at: group.index.map { $0 + 1 } ?? group.tabs.count)
        group.selected = tab.id
      }
    }
  }

  /// Browser pages live in the same trees as sessions. They belong to this Mac,
  /// so their ids never go to the daemon and its tab lists never close them.
  public static func newPage() -> String { pagePrefix + UUID().uuidString.lowercased() }
  public static func isPage(_ id: String) -> Bool { id.hasPrefix(pagePrefix) }
  private static let pagePrefix = "browser:"
  /// Pages, swarms, Bots and the terminals of other computers mean nothing to this Mac's daemon.
  public static func isLocal(_ id: String) -> Bool { isPage(id) || SwarmSummary.parse(id) != nil || Bot.parse(id) != nil || RemoteSession.parse(id) != nil }

  /// Adds a page without changing what has the keyboard: beside `session` if
  /// that is alone in its tab, or else in a tab of its own.
  public mutating func add(_ page: String, beside session: String?, in workspace: String) {
    guard !sessions.contains(page) else { return }
    var group = groups[workspace] ?? TabGroup()
    let place = session.flatMap(group.index(of:))
    if let session, let place, group.tabs[place].tree == .leaf(session) {
      group.tabs[place].tree = group.tabs[place].tree.inserting(page, beside: session, at: .right)
    } else {
      let tab = SessionTab(page)
      group.tabs.insert(tab, at: (place ?? group.index).map { $0 + 1 } ?? group.tabs.count)
      if group.selected == nil { group.selected = tab.id }
    }
    groups[workspace] = group
    if self.workspace == nil { self.workspace = workspace }
  }

  /// Moves or adds `session` beside the focused pane and focuses it.
  public mutating func split(_ session: String, at edge: PaneTree.Edge) {
    guard let tab, tab.focused != session else { return }
    remove(session, selectingNeighbour: false)
    edit { group in
      guard let index = group.index(of: tab.focused) else { return }
      group.tabs[index].tree = group.tabs[index].tree.inserting(session, beside: tab.focused, at: edge)
      group.tabs[index].focused = session
      group.selected = group.tabs[index].id
    }
  }

  public mutating func close(_ session: String) { remove(session, selectingNeighbour: true) }

  private mutating func remove(_ session: String, selectingNeighbour: Bool) {
    for key in groups.keys {
      guard let index = groups[key]?.index(of: session), var tab = groups[key]?.tabs[index] else { continue }
      guard let tree = tab.tree.removing(session) else {
        let wasCurrent = groups[key]?.selected == tab.id
        groups[key]?.tabs.remove(at: index)
        if wasCurrent, selectingNeighbour, let rest = groups[key]?.tabs {
          groups[key]?.selected = rest.isEmpty ? nil : rest[max(0, index - 1)].id
        }
        continue
      }
      if tab.focused == session {
        let order = tab.tree.sessions, place = order.firstIndex(of: session) ?? 0
        tab.focused = order[place == 0 ? 1 : place - 1]
      }
      tab.tree = tree
      groups[key]?.tabs[index] = tab
    }
  }

  /// Forgets a project and its tabs.
  public mutating func leave(_ workspace: String) {
    groups[workspace] = nil
    if self.workspace == workspace { self.workspace = nil }
  }

  public mutating func focus(_ session: String) {
    edit { group in
      guard let index = group.index(of: session) else { return }
      group.tabs[index].focused = session
      group.selected = group.tabs[index].id
    }
  }

  public mutating func focus(_ edge: PaneTree.Edge) {
    if let tab, let next = tab.tree.neighbour(of: tab.focused, edge) { focus(next) }
  }

  public mutating func setRatio(_ ratio: Double, at path: [Bool]) {
    edit { group in if let index = group.index { group.tabs[index].tree = group.tabs[index].tree.settingRatio(ratio, at: path) } }
  }

  public mutating func select(_ id: UUID) {
    edit { group in if group.tabs.contains(where: { $0.id == id }) { group.selected = id } }
  }

  /// Steps through the tabs, wrapping at both ends.
  public mutating func step(_ offset: Int) {
    edit { group in
      guard let index = group.index, !group.tabs.isEmpty else { return }
      let count = group.tabs.count
      group.selected = group.tabs[((index + offset) % count + count) % count].id
    }
  }

  public mutating func move(_ id: UUID, to index: Int) {
    edit { group in
      guard let from = group.tabs.firstIndex(where: { $0.id == id }) else { return }
      let tab = group.tabs.remove(at: from)
      group.tabs.insert(tab, at: min(max(0, index), group.tabs.count))
    }
  }

  /// Applies a change another client made to a project's tabs. `known` is the
  /// list last seen from the daemon: only a session that has left it was closed
  /// elsewhere. Splits and tab order here are this window's own.
  public mutating func merge(workspace: String, open: [String], known: [String], adding: Bool) {
    for session in Set(known).subtracting(open) where !Self.isLocal(session) && groups[workspace]?.index(of: session) != nil { close(session) }
    guard adding else { return }
    for session in open where !sessions.contains(session) {
      let tab = SessionTab(session)
      groups[workspace, default: TabGroup()].tabs.append(tab)
      if groups[workspace]?.selected == nil { groups[workspace]?.selected = tab.id }
    }
  }
}

extension Session {
  /// The title without the project and agent names that the daemon puts in it.
  public var label: String { Self.label(title, agent: agent, workspace: workspace) }
  public static func label(_ title: String, agent: AgentKind, workspace: String) -> String {
    let agentName = Self.agentNames[agent.rawValue] ?? agent.rawValue.capitalized
    // "\u{FFFD}" alone is what an older daemon stored for a title it cut inside a character.
    var text = title.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFD}")))
    let separators = CharacterSet(charactersIn: "·:—- ")
    let project = (workspace as NSString).lastPathComponent
    if text.caseInsensitiveCompare(project) == .orderedSame { return agentName }
    if !project.isEmpty, let range = text.range(of: project, options: [.caseInsensitive, .anchored, .backwards]),
      let last = text[..<range.lowerBound].last(where: { $0 != " " }), "·:—-".contains(last) {
      text = text[..<range.lowerBound].trimmingCharacters(in: separators)
    }
    if text.isEmpty || text.caseInsensitiveCompare(agent.rawValue) == .orderedSame { return agentName }
    for name in [agent.rawValue + " code", agent.rawValue] {
      guard let range = text.range(of: name, options: [.caseInsensitive, .anchored]) else { continue }
      let rest = text[range.upperBound...].drop { $0 == " " }
      if let first = rest.first, "·:—-".contains(first) {
        let trimmed = rest.trimmingCharacters(in: separators)
        if !trimmed.isEmpty { return trimmed }
      }
    }
    return text
  }

  public static let agentNames = ["claude": "Claude", "codex": "Codex", "opencode": "OpenCode", "pi": "Pi", "agy": "Antigravity",
    "deepseek": "DeepSeek", "grok": "Grok", "trae": "Trae", "shell": "Terminal", "custom": "Terminal"]
}
