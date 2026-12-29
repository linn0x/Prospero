import ProsperoKit
import SwiftUI
import UserNotifications

/// Permission and registration are opt-in for each paired Mac. Only the
/// opaque key selector and pending removal survive in ordinary preferences.
@MainActor @Observable final class SessionAlerts {
  static let shared = SessionAlerts()
  weak var model: AppModel?
  private var token: String?
  private var failures: [String: String] = [:]
  fileprivate var ids = UserDefaults.standard.dictionary(forKey: "prospero.alertKeys") as? [String: String] ?? [:] {
    didSet { UserDefaults.standard.set(ids, forKey: "prospero.alertKeys") }
  }
  private var removed = Set(UserDefaults.standard.stringArray(forKey: "prospero.stopAlerts") ?? []) {
    didSet { UserDefaults.standard.set(Array(removed), forKey: "prospero.stopAlerts") }
  }
  private var sent = [String: Int]()
  private var sending = Set<String>()
  private var startupFailure: String?

  func enabled(_ host: String) -> Bool { ids[host] != nil }
  func registered(_ host: String) -> Bool { enabled(host) || removed.contains(host) }

  func status(_ computer: Computer) -> String {
    if let error = failures[computer.id] { return error }
    if removed.contains(computer.id) { return "已在手机关闭，等待电脑确认。" }
    guard enabled(computer.id) else { return "允许在锁定屏幕查看加密通知，解锁验证后可批准一次或拒绝。" }
    if let startupFailure { return startupFailure }
    if !computer.isOnline { return "等待电脑连接" }
    if !computer.has("push.v1") { return "请更新电脑端 Prospero。" }
    return sent[computer.id] == computer.listVersion ? "已登记。发送通知时，电脑端需已配置推送并保持运行。" : "正在登记…"
  }

  func start() {
    let allow = UNNotificationAction(identifier: PushNotice.allow, title: "允许一次", options: [.authenticationRequired])
    let deny = UNNotificationAction(identifier: PushNotice.deny, title: "拒绝", options: [.authenticationRequired, .destructive])
    UNUserNotificationCenter.current().setNotificationCategories([
      UNNotificationCategory(identifier: PushNotice.category, actions: [allow, deny], intentIdentifiers: [])
    ])
    if !ids.isEmpty { UIApplication.shared.registerForRemoteNotifications() }
  }

  func set(_ value: Bool, computer: Computer) async {
    let host = computer.id
    failures[host] = nil
    do {
      if value {
        guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
          failures[host] = "请在系统设置中允许 Prospero 发送通知。"
          return
        }
        guard model?.links[host] === computer else { return }
        if ids[host].flatMap({ try? PushKeys.load($0) })?.host != host {
          ids[host] = try PushKeys.make(host: host).id
        }
        removed.remove(host)
        sent[host] = nil
        UIApplication.shared.registerForRemoteNotifications()
      } else {
        try clear(host)
        removed.insert(host)
      }
      await sync(computer)
    } catch { failures[host] = "无法更新通知设置，请检查 App Group 和通知权限。" }
  }

  private func clear(_ host: String) throws {
    if let id = ids[host] { try PushKeys.remove(id) }
    ids[host] = nil
    sent[host] = nil
    failures[host] = nil
  }

  func forget(_ host: String) {
    do { try clear(host) } catch { model?.say("无法清除通知密钥，请在电脑端撤销配对。") }
    removed.remove(host)
  }

  func received(_ data: Data?) {
    guard let data else { startupFailure = "无法登记推送，请检查网络和签名。"; return }
    startupFailure = nil
    let next = data.map { String(format: "%02x", $0) }.joined()
    if token != next { sent.removeAll(); token = next }
    syncAll()
  }

  func syncAll() {
    guard let model else { return }
    for link in model.links.values where registered(link.id) {
      Task { await sync(link) }
    }
  }

  private func sync(_ computer: Computer) async {
    let host = computer.id, version = computer.listVersion
    guard computer.isOnline, computer.has("push.v1"), sent[host] != version, sending.insert(host).inserted else { return }
    let id = ids[host], currentToken = token
    defer {
      sending.remove(host)
      if id != ids[host] || currentToken != token || version != computer.listVersion {
        sent[host] = nil
        syncAll()
      }
    }
    do {
      if removed.contains(host) {
        try await computer.stopAlerts()
        removed.remove(host)
      } else if let id, let currentToken {
        let keys = try PushKeys.load(id)
        guard keys.host == host else { throw PushNotice.Failure.invalid }
        let sandbox = Bundle.main.object(forInfoDictionaryKey: "ProsperoAPNsEnvironment") as? String == "development"
        try await computer.registerAlerts(token: currentToken, key: keys.key, id: id, sandbox: sandbox)
        sent[host] = version
      }
      failures[host] = nil
    } catch { failures[host] = "电脑未确认通知设置，重连后重试。" }
  }

  func respond(id: String, host: String, notice: PushNotice, action: String) async {
    guard ids[host] == id, let model, let computer = model.links[host] else { return }
    let open = action == UNNotificationDefaultActionIdentifier
    guard open || action == PushNotice.allow || action == PushNotice.deny else { return }
    if !computer.isOnline { computer.wake(); computer.connect() }
    for _ in 0..<40 {
      if computer.isOnline, computer.has("push.v1") { break }
      try? await Task.sleep(for: .milliseconds(125))
    }
    guard ids[host] == id, model.links[host] === computer else { return }
    if open {
      model.current = host
      model.tab = .sessions
      guard let session = computer.sessions[notice.sid] else { model.say("会话已结束或暂时无法连接。"); return }
      model.open(session.kind == .pty ? .terminal(host: host, sid: notice.sid) : .session(host: host, sid: notice.sid))
      return
    }
    do {
      guard computer.isOnline, computer.has("push.v1") else { throw PushNotice.Failure.invalid }
      try await computer.decide(notice, allow: action == PushNotice.allow)
    } catch {
      // A lost acknowledgement does not tell us if the agent proceeded.
      let content = UNMutableNotificationContent()
      content.title = "Prospero"
      content.body = "未能确认审批结果，请打开会话核实。"
      try? await UNUserNotificationCenter.current().add(.init(identifier: UUID().uuidString, content: content, trigger: nil))
    }
  }
}

final class AlertDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    if !ProcessInfo.processInfo.arguments.contains(where: { ["--fresh", "--keep"].contains($0) }) {
      SessionAlerts.shared.start()
    }
    return true
  }
  func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    SessionAlerts.shared.received(deviceToken)
  }
  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    SessionAlerts.shared.received(nil)
  }
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    guard let (keys, notice) = PushKeys.open(response.notification.request.content.userInfo) else { return }
    await SessionAlerts.shared.respond(id: keys.id, host: keys.host, notice: notice, action: response.actionIdentifier)
  }
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
    guard let (keys, notice) = PushKeys.open(notification.request.content.userInfo) else { return [.banner] }
    return await MainActor.run {
      guard SessionAlerts.shared.ids[keys.host] == keys.id else { return [] }
      guard let model = SessionAlerts.shared.model, let computer = model.links[keys.host] else { return [] }
      let visible = model.path.last == .terminal(host: keys.host, sid: notice.sid)
        || model.path.last == .session(host: keys.host, sid: notice.sid)
      let receipt = model.prefs(keys.host).readTurns?[notice.sid]
      let session = computer.sessions[notice.sid]
      let state: SessionAttention
      if let session, session.attention().stamp >= notice.stamp {
        state = session.attention(readAt: receipt, visible: visible)
      } else {
        // Delivery can precede the list update. Use the same receipt and
        // visibility policy for the incoming turn in that interval.
        state = .decide(status: notice.requestId == nil ? .completed : .waitingPermission,
                        kind: session?.kind ?? .structured, archived: session?.isArchived == true,
                        pending: 0, phase: nil, at: notice.stamp, busySince: nil, fallback: notice.stamp,
                        readAt: receipt, visible: visible)
      }
      return state.stamp == notice.stamp && state.notify ? [.banner, .sound] : []
    }
  }
}
