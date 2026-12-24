import AppKit
import CryptoKit
import Observation
import ProsperoKit
import WebKit

/// Every page of the built-in browser, and what agents may do with them.
@MainActor @Observable
final class Browser {
  enum Choice { case once, site, deny, timeout, cancelled }
  struct Approval: Identifiable { let id = UUID(); var action: String, url: URL?, detail: String, session: String?; let created = Date() }
  struct Handoff: Identifiable { let id = UUID(); var page: String, reason: String; let created = Date() }
  struct Activity { var action: String, detail: String?, session: String?; let started = Date() }

  @ObservationIgnored unowned let app: AppModel
  private(set) var pages: [String: BrowserPage] = [:]
  private(set) var approval: Approval?
  private(set) var handoff: Handoff?
  var activity: Activity?
  /// Lets agents run scripts on pages served by this Mac without asking.
  var developer = false
  var trusted: Set<String> = []
  /// The page an agent means when it does not name one.
  @ObservationIgnored var active: String?
  @ObservationIgnored private var order: [String] = []
  @ObservationIgnored private var answers: [UUID: CheckedContinuation<Choice, Never>] = [:]
  @ObservationIgnored var last: Task<Void, Never>?
  @ObservationIgnored private var bridge: BrowserBridge?
  @ObservationIgnored private let store: UUID
  /// Made with the first page: it starts WebKit's own processes.
  @ObservationIgnored private(set) lazy var data = WKWebsiteDataStore(forIdentifier: store)

  /// WebKit leaves this part out for embedded views, and some sites then
  /// refuse to work.
  static let safari: String = {
    let version = Bundle(path: "/Applications/Safari.app")?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "18.0"
    return "Version/\(version) Safari/605.1.15"
  }()

  init(app: AppModel, home: URL) {
    self.app = app
    // Cookies and logins belong to this data folder, apart from other copies.
    let hash = Array(SHA256.hash(data: Data(("prospero-browser:" + home.standardizedFileURL.path).utf8)))
    store = NSUUID(uuidBytes: hash) as UUID
  }

  func start(folder: URL) {
    bridge = try? BrowserBridge(folder: folder) { [weak self] method, path, body in
      await self?.serve(method, path, body) ?? .init(status: 503, body: Data(#"{"ok":false,"error":"closing"}"#.utf8))
    }
    bridge?.start()
  }

  func stop() {
    bridge?.stop()
    for id in answers.keys { answer(id, .cancelled) }
  }

  // MARK: Pages

  var ordered: [BrowserPage] { order.compactMap { pages[$0] } }

  /// Matches the pages to the window layouts, which own them.
  func sync(_ layouts: [WindowLayout]) {
    let wanted = Set(layouts.flatMap(\.sessions).filter(WindowLayout.isPage))
    for id in pages.keys where !wanted.contains(id) { pages.removeValue(forKey: id)?.close() }
    for id in wanted.sorted() where pages[id] == nil {
      pages[id] = BrowserPage(id, browser: self, restoring: app.preferences.values.pages[id].flatMap { try? BrowserRules.normalize($0) })
      order.append(id)
    }
    order.removeAll { !wanted.contains($0) }
    if let active, pages[active] == nil { self.active = order.last }
    let saved = app.preferences.values.pages.filter { wanted.contains($0.key) }
    if saved != app.preferences.values.pages { app.preferences.values.pages = saved }
  }

  func remember(_ page: BrowserPage) {
    guard let text = page.url?.absoluteString, text.utf8.count <= 8192, app.preferences.values.pages[page.id] != text else { return }
    app.preferences.values.pages[page.id] = text
  }

  /// A page opened by the user or by another page.
  @discardableResult
  func open(_ url: URL?, from source: BrowserPage? = nil, focus: Bool) -> BrowserPage? {
    let window = source.flatMap { page in app.windows.first { $0.model.layout.sessions.contains(page.id) } } ?? app.front
    guard let model = window?.model, let workspace = source.flatMap({ model.workspace(of: $0.id) }) ?? model.workspace else { return nil }
    return place(focus: focus, beside: source?.id, model, workspace, url)
  }

  /// A page opened by an agent: in the tab of its session, if that is open.
  func open(_ url: URL?, session: String?) throws -> BrowserPage {
    guard pages.count < 24 else { throw BrowserError("网页过多，请先用 close_tab 关闭一些 / Too many pages; close some first") }
    let known = session.flatMap { app.store.sessions[$0] }
    let window = known.flatMap { s in app.windows.first { $0.model.layout.sessions.contains(s.id) } } ?? app.front ?? app.openWindow(app.preferences.values.windows.first ?? WindowLayout())
    let workspace = known?.workspace ?? window.model.workspace ?? NSHomeDirectory()
    guard let page = place(focus: false, beside: known?.id, window.model, workspace, url) else { throw BrowserError("无法打开网页 / Could not open a page") }
    return page
  }

  private func place(focus: Bool, beside: String?, _ model: WindowModel, _ workspace: String, _ url: URL?) -> BrowserPage? {
    let id = WindowLayout.newPage()
    model.place(page: id, beside: beside, in: workspace, focus: focus)
    guard let page = pages[id] else { return nil }
    active = id
    if let url { page.go(url) }
    return page
  }

  func reveal(_ id: String) {
    guard let window = app.windows.first(where: { $0.model.layout.sessions.contains(id) }), let workspace = window.model.workspace(of: id) else { return }
    window.window?.makeKeyAndOrderFront(nil)
    window.model.show(page: id, in: workspace)
  }

  func clearData() {
    Task {
      await data.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
      trusted = []
    }
  }

  // MARK: Asking the user

  /// What the user told the agent after a page was theirs.
  private var note: String?
  func answer(_ id: UUID, _ choice: Choice, note: String? = nil) {
    guard let waiting = answers.removeValue(forKey: id) else { return }
    self.note = note?.trimmingCharacters(in: .whitespacesAndNewlines)
    if approval?.id == id {
      if choice == .site, let request = approval, request.action != "eval" { trusted.insert(BrowserRules.site(request.url)) }
      approval = nil
    }
    if handoff?.id == id { handoff = nil }
    waiting.resume(returning: choice)
  }

  private func wait(_ id: UUID, seconds: Double) async -> Choice {
    if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    let limit = Task { try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { answer(id, .timeout) } }
    defer { limit.cancel() }
    return await withTaskCancellationHandler {
      await withCheckedContinuation { answers[id] = $0; if Task.isCancelled { answer(id, .cancelled) } }
    } onCancel: { Task { @MainActor in self.answer(id, .cancelled) } }
  }

  /// As below, for the document in `page` that the action would reach. The
  /// page's own address is no guide: during a load it is already the next one.
  /// The document must still be of that site afterwards.
  func approve(_ action: String, on page: BrowserPage, _ detail: String, session: String?) async throws {
    let url = try await page.document()
    try await approve(action, url, detail, session: session)
    if BrowserRules.site(try await page.document()) != BrowserRules.site(url) { throw BrowserError("网页已跳转到其他站点，操作未执行") }
  }

  /// Returns when the action is allowed, or throws.
  func approve(_ action: String, _ url: URL?, _ detail: String, session: String?) async throws {
    guard BrowserRules.needsApproval(action, url, developer: developer, trusted: trusted) else { return }
    guard approval == nil else { throw BrowserError("当前已有待确认的浏览器授权请求，请先在桌面端处理") }
    let request = Approval(action: action, url: url, detail: detail, session: session)
    approval = request
    let site = BrowserRules.site(url)
    switch await wait(request.id, seconds: 60) {
    case .once, .site: break
    case .cancelled: throw BrowserError("浏览器操作已取消")
    case .deny: throw BrowserError("用户拒绝了 Agent 在 \(site) 执行 \(action)")
    case .timeout: throw BrowserError("用户未在 60 秒内允许 Agent 在 \(site) 执行 \(action)")
    }
  }

  func handOff(_ page: BrowserPage, _ reason: String) async throws -> String? {
    guard handoff == nil else { throw BrowserError("当前已存在等待人工接管的浏览器操作") }
    let request = Handoff(page: page.id, reason: reason)
    handoff = request
    switch await wait(request.id, seconds: 300) {
    case .once, .site: return note.flatMap { $0.isEmpty ? nil : String($0.prefix(2000)) }
    case .timeout: throw BrowserError("等待用户人工接管超时")
    case .deny: throw BrowserError("用户取消了人工接管")
    case .cancelled: throw BrowserError("浏览器人工接管已取消")
    }
  }
}
