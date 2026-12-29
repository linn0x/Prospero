import ActivityKit
import ProsperoKit
import SwiftUI

/// One explicitly chosen turn. The system runs the clock, so the phone needs
/// no background socket or ActivityKit push token.
@MainActor @Observable private final class LiveSession {
  typealias Card = Activity<SessionAttributes>
  struct Selection: Codable {
    let token: UUID
    let host, sid: String
    let terminal: Bool
    let stamp: Int64
    let expires: Date
  }

  static let shared = LiveSession()
  private static let key = "prospero.liveSession.v1"
  private(set) var selection: Selection? {
    didSet { UserDefaults.standard.set(selection.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key) }
  }

  private init() {
    selection = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Selection.self, from: $0) }
  }

  func start(_ computer: Computer, _ sid: String, _ model: AppModel) {
    guard computer.isOnline, let session = computer.sessions[sid], session.attention().working else {
      model.say("会话已暂停或连接已断开。")
      return
    }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      model.say("请在系统设置中允许 Prospero 显示实时活动。")
      return
    }
    let now = Date(), stamp = session.attention().stamp
    let began = stamp > 0 ? min(now, Date(timeIntervalSince1970: Double(stamp) / 1000)) : now
    let next = Selection(token: UUID(), host: computer.id, sid: sid, terminal: session.kind == .pty,
                         stamp: stamp, expires: now.addingTimeInterval(30 * 60))
    let attributes = SessionAttributes(agent: .init(kind: session.agent.rawValue), token: next.token)
    do {
      let previous = Card.activities
      _ = try Card.request(attributes: attributes, content: .init(state: .init(began: began), staleDate: next.expires), pushType: nil)
      selection = next
      remove(previous)
    } catch { model.say("无法显示实时活动。\(Words.error(error))") }
  }

  func stop(_ token: UUID) {
    guard selection?.token == token else { return }
    selection = nil
    remove(Card.activities.filter { $0.attributes.token == token })
  }

  private func remove(_ cards: [Card]) {
    // An activity cannot cross to another task, so the task finds them again by id.
    let ids = Set(cards.map(\.id))
    guard !ids.isEmpty else { return }
    Task.detached { for card in Card.activities where ids.contains(card.id) { await card.end(nil, dismissalPolicy: .immediate) } }
  }

  /// After suspension, discard expired, dismissed or orphaned activities.
  func recover() {
    let cards = Card.activities
    if let chosen = selection, chosen.expires <= Date() || !cards.contains(where: { $0.attributes.token == chosen.token }) {
      selection = nil
    }
    remove(cards.filter { $0.attributes.token != selection?.token })
  }
}

/// Present only in the existing more sheet, and only for a working turn.
struct LiveSessionAction: View {
  let computer: Computer
  let session: WireSession
  let close: () -> Void
  @Environment(AppModel.self) private var model
  @Environment(\.scenePhase) private var phase
  private let live = LiveSession.shared

  var body: some View {
    if let selected = live.selection, selected.host == computer.id, selected.sid == session.id {
      ActionRow(label: "关闭实时活动", detail: "会话继续在电脑上运行", symbol: "clock") {
        live.stop(selected.token)
        close()
      }
    } else if session.attention().working {
      ActionRow(label: live.selection == nil ? "在锁屏显示进度" : "将实时活动切换到此会话",
                detail: "只显示 Agent 名称和用时，最多 30 分钟", symbol: "clock",
                disabled: !computer.isOnline || phase != .active) {
        close()
        live.start(computer, session.id, model)
      }
    }
  }
}

/// Watch the selected computer even after navigating away from the session.
/// A reconnect has no authoritative list until the first hello arrives.
struct LiveSessionUpdates: ViewModifier {
  @Environment(AppModel.self) private var model
  @Environment(\.scenePhase) private var phase
  private let live = LiveSession.shared

  private var ended: UUID? {
    guard let selected = live.selection else { return nil }
    guard let computer = model.links[selected.host] else { return model.computers.loadError == nil ? selected.token : nil }
    guard computer.isOnline, computer.listVersion > 0 else { return nil }
    guard let state = computer.sessions[selected.sid]?.attention(), state.working, state.stamp == selected.stamp else { return selected.token }
    return nil
  }

  func body(content: Content) -> some View {
    content
      .onOpenURL { url in
        guard let selected = live.selection, url.scheme == "prospero", url.host == "live",
              url.path == "/" + selected.token.uuidString, model.links[selected.host] != nil else { return }
        model.sheet = nil
        model.current = selected.host
        model.tab = .sessions
        model.open(selected.terminal ? .terminal(host: selected.host, sid: selected.sid) : .session(host: selected.host, sid: selected.sid))
      }
      .onChange(of: phase, initial: true) { _, phase in if phase == .active { live.recover() } }
      .onChange(of: ended, initial: true) { _, token in if let token { live.stop(token) } }
      .task(id: live.selection?.token) {
        guard let selected = live.selection else { return }
        do { try await Task.sleep(for: .seconds(max(0, selected.expires.timeIntervalSinceNow))) } catch { return }
        live.stop(selected.token)
      }
      .task(id: live.selection?.token) {
        guard let token = live.selection?.token,
              let card = LiveSession.Card.activities.first(where: { $0.attributes.token == token }) else { return }
        for await state in card.activityStateUpdates {
          if Task.isCancelled { return }
          if state == .stale || state == .ended || state == .dismissed { live.stop(token); return }
        }
      }
  }
}
