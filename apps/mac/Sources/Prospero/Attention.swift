import AppKit
import ProsperoKit
@preconcurrency import UserNotifications

/// Tells the user about waiting sessions outside the windows: a notification,
/// the Dock badge and the menu bar item.
@MainActor
final class Attention: NSObject, NSMenuDelegate, UNUserNotificationCenterDelegate {
  private unowned let app: AppModel
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private var tracker = AttentionTracker()
  private var watcher: Watcher?
  /// Tests must not ask this Mac's user for permission.
  private let quiet = ProcessInfo.processInfo.environment["PROSPERO_QUIET"] != nil

  init(_ app: AppModel) {
    self.app = app
    super.init()
    item.button?.image = Icon.image("square-terminal", 17)
    item.button?.setAccessibilityLabel("Prospero")
    item.button?.imagePosition = .imageLeading
    let menu = NSMenu()
    menu.delegate = self
    menu.autoenablesItems = false
    item.menu = menu
    if !quiet { UNUserNotificationCenter.current().delegate = self }
    watcher = Watcher { [weak self] in self?.update() }
  }

  /// A dot on the Dock icon while an agent works.
  private var working = false
  private func showWork() {
    let tile = NSApp.dockTile
    if working {
      let icon = NSApp.applicationIconImage ?? NSImage(), view = NSImageView(image: NSImage(size: NSSize(width: 128, height: 128), flipped: false) { box in
        icon.draw(in: box)
        NSColor.white.setFill(); NSBezierPath(ovalIn: NSRect(x: 92, y: 12, width: 24, height: 24)).fill()
        NSColor.systemGreen.setFill(); NSBezierPath(ovalIn: NSRect(x: 95, y: 15, width: 18, height: 18)).fill()
        return true
      })
      tile.contentView = view
    } else { tile.contentView = nil }
    tile.display()
  }

  private func update() {
    let sessions = app.store.sessions, count = sessions.values.count { $0.needsAttention && !$0.isArchived }
    item.button?.title = count > 0 ? " \(count)" : ""
    NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
    let busy = sessions.values.contains { !$0.isArchived && ($0.status == .starting || $0.status == .running && $0.busySince != nil) }
    if busy != working { working = busy; showWork() }
    guard app.store.loaded else { return }
    let change = tracker.update(sessions.values)
    let news = (change.began + tracker.failures(sessions.values)).filter { !app.isVisible($0.id) }
    if !news.isEmpty, !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    guard !quiet else { return }
    if !change.ended.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: change.ended) }
    if !news.isEmpty { post(news) }
  }

  /// What a Bot has to say on its own.
  func post(_ notices: [(bot: Bot, notice: BotNotice)]) {
    if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    guard !quiet else { return }
    let requests = notices.map { bot, notice in
      let content = UNMutableNotificationContent()
      content.title = bot.name
      content.subtitle = BotText.taskLabel(notice.title)
      content.body = String(BotText.plain(notice.summary).prefix(300))
      content.sound = .default
      return UNNotificationRequest(identifier: bot.pane, content: content, trigger: nil)
    }
    Task {
      let center = UNUserNotificationCenter.current()
      guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
      for request in requests { try? await center.add(request) }
    }
  }

  private func post(_ sessions: [Session]) {
    let requests = sessions.map { session in
      let content = UNMutableNotificationContent()
      let member = app.inner(session)
      content.title = member?.name ?? session.label
      content.subtitle = member?.group ?? app.projectName(session.workspace)
      content.body = session.status == .failed ? L("The agent ran into an error", "Agent 运行出错") : session.status == .waitingPermission ? L("Needs your approval", "需要你批准一项操作") : L("Has a question for you", "有问题等你回答")
      content.sound = .default
      return UNNotificationRequest(identifier: session.id, content: content, trigger: nil)
    }
    Task {
      let center = UNUserNotificationCenter.current()
      guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
      // It may have been answered while macOS asked.
      for request in requests where app.store.sessions[request.identifier].map({ $0.needsAttention || $0.status == .failed }) == true { try? await center.add(request) }
    }
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let id = response.notification.request.identifier
    await MainActor.run { NSApp.activate(ignoringOtherApps: true); app.reveal(id) }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let waiting = app.sorted(app.store.sessions.values.filter { $0.needsAttention && !$0.isArchived })
    for session in waiting.prefix(10) {
      menu.addItem(ActionItem(app.inner(session).map { "\($0.name) — \($0.group)" } ?? "\(session.label) — \(app.projectName(session.workspace))") { [app] in NSApp.activate(ignoringOtherApps: true); app.reveal(session.id) })
    }
    if !waiting.isEmpty { menu.addItem(.separator()) }
    menu.addItem(ActionItem(L("Open Prospero", "打开 Prospero")) { [app] in app.showWindow() })
    menu.addItem(ActionItem(L("New Terminal", "新建终端")) { [app] in app.showWindow().model.newTerminal() })
    menu.addItem(.separator())
    let online = app.store.link == .online
    let status = NSMenuItem(title: app.daemonStatus, action: nil, keyEquivalent: "")
    status.isEnabled = false
    menu.addItem(status)
    if online { menu.addItem(ActionItem(L("Restart Background Service", "重启后台服务")) { [app] in app.restartDaemon() }) }
    else { menu.addItem(ActionItem(L("Start Background Service", "启动后台服务")) { [app] in app.startDaemon() }) }
    menu.addItem(.separator())
    menu.addItem(ActionItem(L("Quit Prospero", "退出 Prospero")) { NSApp.terminate(nil) })
  }
}
