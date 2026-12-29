import Foundation
import Observation

/// What this Mac remembers. The daemon's data stays in the daemon.
@MainActor @Observable
public final class Preferences {
  public struct Draft: Codable, Equatable, Sendable {
    public var text: String
    public var at: Double
    public init(text: String, at: Double) { self.text = text; self.at = at }
  }
  public struct Values: Codable, Equatable, Sendable {
    public var projects: [String] = []
    /// Folders of other computers.
    public var remoteWorkspaces: [RemoteWorkspace] = []
    /// Display names by lowercased path.
    public var projectNames: [String: String] = [:]
    public var pinnedProjects: Set<String> = []
    public var pinnedSessions: Set<String> = []
    /// Old versions recorded only the ids of unread completions.
    public var unreadSessions: Set<String> = []
    public var sessionReadAt: [String: Int64] = [:]
    public private(set) var importedSessionReads = false

    /// Run once after the active sessions have loaded. A result that was
    /// already read on the old Mac app must not light up after the upgrade.
    public mutating func importSessionReads(_ sessions: some Sequence<Session>) {
      guard !importedSessionReads else { return }
      for session in sessions where !unreadSessions.contains(session.id) {
        let state = session.attention()
        if state.finished { sessionReadAt[session.id] = state.stamp }
      }
      unreadSessions.removeAll()
      importedSessionReads = true
    }
    public var collapsed: Set<String> = []
    public var sortByName = false
    /// The sidebar lists the Bots in place of the workspaces.
    public var assistantMode = false
    public var sidebarWidth = 240.0
    public var sidebarHidden = false
    public var focusMode = false
    public var terminalFontSize = 14.0
    /// The conversations beside that of a Bot.
    public var botSide = true
    /// Programs in a terminal do not get the mouse.
    public var terminalMouseSelects = false
    public var newSessionAgent = "claude"
    /// What was last chosen for each agent, "structured" or "pty".
    public var newSessionKinds: [String: String] = [:]
    /// How much a new session may do without asking, as chosen last.
    public var newSessionPolicy: String?
    public var newSessionTerminalPolicy: String?
    /// The API model last used for a new session; nil when it ran on a subscription.
    public var newSessionSource: SourceChoice?
    /// "zh" or "en".
    public var language = "zh"
    /// "system", "light" or "dark".
    public var theme = "system"
    /// "crystal", "mist" or "quartz".
    public var tint = "crystal"
    public var glass = true
    /// A family name; empty for the system's font.
    public var interfaceFont = ""
    public var conversationFontSize = 16.0
    public var terminalFont = "Menlo"
    public var startsDaemon = true
    /// Closing the last window keeps Prospero in the menu bar.
    public var keepsRunning = true
    public var windows: [WindowLayout] = []
    /// Addresses of the browser pages in `windows`, by page id.
    public var pages: [String: String] = [:]
    /// Messages that were written and not sent, by session.
    public var drafts: [String: Draft] = [:]
    /// The tools panel by session. The width is 0 until it was dragged.
    public var docks: [String: ToolsDock] = [:]
    public var toolsWidth = 0.0
    /// The terminal in the tools panel, by project.
    public var shells: [String: String] = [:]
    /// To-dos of the Bot's reminders that were ticked, or taken on, by id.
    public var doneTodos: Set<String> = []
    public var claimedTodos: Set<String> = []
    public init() {}
  }

  public var values: Values { didSet { if values != oldValue { saveSoon() } } }
  @ObservationIgnored private let file: URL
  @ObservationIgnored private var saving: Task<Void, Never>?

  public init(home: URL) {
    file = home.appendingPathComponent("desktop/native.json")
    values = Self.read(file)
  }

  /// Fields missing from an older file take their defaults. A file that cannot
  /// be read is set aside, never overwritten.
  private static func read(_ file: URL) -> Values {
    guard let data = try? Data(contentsOf: file) else { return Values() }
    if let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let defaults = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Values())) as? [String: Any],
      let merged = try? JSONSerialization.data(withJSONObject: defaults.merging(saved) { $1 }),
      let values = try? JSONDecoder().decode(Values.self, from: merged) { return values }
    try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970))"))
    return Values()
  }

  private func saveSoon() {
    guard saving == nil else { return }
    saving = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(300))
      self?.save()
    }
  }

  public func save() {
    saving?.cancel()
    saving = nil
    guard let data = try? JSONEncoder().encode(values) else { return }
    let folder = file.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let next = folder.appendingPathComponent(".native.json.\(getpid())")
    guard FileManager.default.createFile(atPath: next.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
    if rename(next.path, file.path) != 0 { try? FileManager.default.removeItem(at: next) }
  }
}
