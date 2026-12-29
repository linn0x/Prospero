import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
  override func didReceive(_ request: UNNotificationRequest, withContentHandler handler: @escaping (UNNotificationContent) -> Void) {
    // Synchronous local work only. If iOS times us out the original alert is
    // generic and has no approval category.
    let content = UNMutableNotificationContent()
    content.title = "Prospero"
    content.body = "有新的会话动态"
    content.sound = .default
    let info = request.content.userInfo
    if let (_, notice) = PushKeys.open(info) {
      content.title = notice.title
      content.body = notice.body
      content.userInfo = ["kid": info["kid"]!, "box": info["box"]!]
      if notice.actionable(now: Int64(Date().timeIntervalSince1970 * 1000)) {
        content.categoryIdentifier = PushNotice.category
      }
    }
    handler(content)
  }
}
