import AppKit
import ImageIO
import ProsperoKit
import UniformTypeIdentifiers

/// The swarms of this Mac. The list is read all the time, a whole swarm only
/// while it is on screen.
@MainActor @Observable
final class Swarms {
  private unowned let app: AppModel
  private(set) var items: [SwarmSummary] = []
  /// Until the first answer an empty list says nothing.
  private(set) var loaded = false
  @ObservationIgnored private var rooms: [String: SwarmRoom] = [:]
  @ObservationIgnored private var reader: Task<Void, Never>?

  init(_ app: AppModel) { self.app = app }

  func start() {
    reader = Task { [weak self] in
      while !Task.isCancelled, let self {
        await read()
        try? await Task.sleep(for: .seconds(!loaded ? 0.5 : items.contains(where: \.isActive) ? 3 : 8))
      }
    }
  }

  func read() async {
    guard app.store.link == .online, let client = app.store.client, let next = try? await client.swarms() else { return }
    if next != items { items = next }
    if !loaded { loaded = true }
    let known = Set(next.map(\.id))
    for window in app.windows { for pane in window.model.layout.sessions { if let id = SwarmSummary.parse(pane), !known.contains(id) { window.model.close(pane) } } }
    rooms = rooms.filter { known.contains($0.key) }
  }

  subscript(id: String) -> SwarmSummary? { items.first { $0.id == id } }
  func pane(_ pane: String) -> SwarmSummary? { SwarmSummary.parse(pane).flatMap { self[$0] } }
  func active(in workspace: String) -> [SwarmSummary] { items.filter { $0.workspace == workspace && $0.isActive } }
  func archived(in workspace: String) -> [SwarmSummary] { items.filter { $0.workspace == workspace && !$0.isActive } }

  /// Sessions that a swarm runs are reached through it.
  func owns(_ session: Session) -> Bool { SwarmText.isMember(session.title) || of(session.id) != nil }
  func of(_ session: String) -> SwarmSummary? { items.first { $0.coordinatorSessionId == session || $0.sessionIds?.contains(session) == true } }

  /// Who it is in its swarm. The daemon puts the name last in the title.
  func member(_ session: Session) -> (name: String, swarm: SwarmSummary)? {
    guard let swarm = of(session.id) else { return nil }
    let name = room(swarm.id).detail?.members.first { $0.sessionId == session.id }?.name ?? session.title.components(separatedBy: " · ").last ?? session.title
    return (name == "coordinator" ? L("Coordinator", "协调者") : name, swarm)
  }

  func room(_ id: String) -> SwarmRoom { rooms[id] ?? { let new = SwarmRoom(id, app); rooms[id] = new; return new }() }
}

/// One swarm on screen, and what the user does in it. It outlives its pane, so
/// that nothing written is lost.
@MainActor @Observable
final class SwarmRoom {
  enum Tab: Hashable { case overview, board, graph }
  struct Notes: Equatable { var kind: Notice.Kind; var text: String }

  let id: String
  @ObservationIgnored unowned let app: AppModel
  private(set) var detail: SwarmDetail?
  private(set) var problem: String?
  var tab: Tab?
  /// The conversation shown instead of the tab.
  var person: Person?
  var channel = "main"
  /// The posts of every channel.
  var everywhere = false
  /// Findings as a list; nil for what suits the width.
  var listed: Bool?
  var draft = ""
  var picture: String?
  var note: Notes?
  private(set) var busy: String?
  struct Person: Equatable { var name, session: String }

  init(_ id: String, _ app: AppModel) { self.id = id; self.app = app }

  func read() async {
    guard app.store.link == .online, let client = app.store.client else { return }
    let since = detail?.posts.last?.seq
    do {
      let next = try await client.swarm(id, since: since)
      take(next)
      if problem != nil { problem = nil }
    } catch { if !Task.isCancelled { problem = describe(error) } }
  }
  private func take(_ next: SwarmDetail) {
    let next = detail?.updated(with: next) ?? next
    if next != detail { detail = next }
    // A member that moved to another model has a new conversation.
    if let person, let now = next.members.first(where: { $0.name == person.name }), now.sessionId != person.session { self.person?.session = now.sessionId }
  }

  /// `done` runs only when it worked.
  func act(_ name: String, _ action: SwarmAction, notice: String? = nil, _ done: @escaping @MainActor (SwarmResult) -> Void = { _ in }) {
    guard busy == nil else { return }
    busy = name
    note = nil
    Task {
      do {
        let result = try await perform(action)
        if let warning = result.warning { note = Notes(kind: .warning, text: warning) } else if let notice { say(notice) }
        done(result)
      } catch { note = Notes(kind: .error, text: describe(error)) }
      busy = nil
    }
  }
  private func say(_ text: String) {
    let new = Notes(kind: .done, text: text)
    note = new
    Task { try? await Task.sleep(for: .seconds(5)); if note == new { note = nil } }
  }
  /// For the sheets, which show their own errors.
  @discardableResult
  func perform(_ action: SwarmAction) async throws -> SwarmResult {
    guard let client = app.store.client else { throw DaemonError(status: 0, code: "offline", message: L("The background service is not running.", "后台服务没有运行。"), retryable: true) }
    let result = try await client.swarm(action, id)
    if let next = result.swarm { take(next) }
    Task { await app.swarms.read(); await read() }
    return result
  }

  func post() {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    act("post", .post(text, channel: channel)) { [self] _ in if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" } }
  }
}

/// Pictures that members put on the board, made small on the way in.
@MainActor
enum SwarmPictures {
  private static var made: [String: NSImage] = [:]
  nonisolated static let heaviest = 15 << 20
  static func load(_ path: String, in folder: String, size: Int) async -> NSImage? {
    let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(fileURLWithPath: folder).appendingPathComponent(path)
    let key = "\(url.path)/\(size)"
    if let image = made[key] { return image }
    let small = await Task.detached { () -> CGImage? in
      guard let about = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey]), about.isRegularFile == true, (about.fileSize ?? .max) <= heaviest, about.contentType?.conforms(to: .image) == true,
        let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
      return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }.value
    guard let small else { return nil }
    let image = NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
    if made.count > 60 { made = [:] }
    made[key] = image
    return image
  }
}
