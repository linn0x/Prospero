import Foundation
import OSLog
import ProsperoKit

/// Apple receives only the device token, delivery headers and a sealed notice.
@MainActor
final class APNs {
  private let provider: PushProvider?
  private enum Problem: String, Sendable {
    case settings, signing, daemon, registration, delivery
  }
  private var problem: Problem?

  init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
    guard environment.keys.contains(where: { $0.hasPrefix("PROSPERO_APNS_") }) else { return nil }
    provider = PushProvider(environment: environment)
    if provider == nil { report(.settings) }
  }

  /// One unobtrusive status in the menu. The log only receives a fixed code,
  /// never an error description, payload, URL, path, credential or device id.
  var failure: String? {
    switch problem {
    case nil: nil
    case .settings: L("iPhone alerts · Check APNs settings", "iPhone 通知 · 请检查 APNs 配置")
    case .signing: L("iPhone alerts · Check the APNs key and file permissions", "iPhone 通知 · 请检查 APNs 密钥和文件权限")
    case .daemon: L("iPhone alerts · Check the background service", "iPhone 通知 · 请检查后台服务")
    case .registration: L("iPhone alerts · Check notification settings on iPhone", "iPhone 通知 · 请在手机上检查通知设置")
    case .delivery: L("iPhone alerts · Delivery failed", "iPhone 通知 · 发送失败")
    }
  }
  private func report(_ failure: Problem?) {
    guard problem != failure else { return }
    problem = failure
    if let failure { Logger(subsystem: "com.linn0x.prospero", category: "APNs").error("Provider issue: \(failure.rawValue, privacy: .public)") }
  }

  private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
  }

  /// URLSession negotiates HTTP/2 over TLS with APNs.
  private let transport: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.httpShouldSetCookies = false
    return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
  }()

  func post(_ session: Session, title: String, body: String, app: AppModel) {
    guard let provider else { return }
    guard let client = app.store.client else { return report(.daemon) }
    let stamp = session.attention().stamp
    Task { [weak app] in
      let targets: PushTargets
      do { targets = try await client.pushTargets(for: session.id) }
      catch { return report(.daemon) }
      guard targets.stamp == stamp, targets.count > 0 else { return }
      let requests: [URLRequest]
      do { requests = try await provider.requests(for: session, title: title, body: body, targets: targets) }
      catch { return report(.signing) }
      guard let app, let latest = app.store.sessions[session.id] else { return }
      let state = app.attention(for: latest)
      guard state.notify, state.stamp == stamp else { return }
      let issue = await withTaskGroup(of: Problem?.self) { group in
        for request in requests {
          group.addTask { [transport] in
            guard let (_, response) = try? await transport.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .delivery }
            switch status {
            case 200: return nil
            case 403: return .settings
            case 410: return .registration
            default: return .delivery
            }
          }
        }
        var failure: Problem? = requests.count == targets.count ? nil : .registration
        for await outcome in group { if let outcome { failure = outcome } }
        return failure
      }
      report(issue)
    }
  }
}
