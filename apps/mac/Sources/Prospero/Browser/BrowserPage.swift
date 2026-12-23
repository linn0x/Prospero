import AppKit
import Observation
import ProsperoKit
import WebKit

/// A web view that agents can use without taking the keyboard from the user.
final class BrowserWebView: WKWebView {
  /// Above zero while an agent acts. `MainWindow` then refuses to give this
  /// view, or anything it hands on to, the keyboard.
  private(set) var agents = 0
  var onFocus: (() -> Void)?

  func beginAgent() { agents += 1 }
  /// The page reacts to input a little later, so the guard stays for a moment.
  func endAgent() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in agents -= 1 } }

  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder()
    if accepted { onFocus?() }
    return accepted
  }
}

struct ConsoleEntry { var id: Int, level: String, text: String, time: Date, url: String?, line: Int? }
struct RequestEntry {
  var id: Int, url: String, method: String, type: String, time: Date
  var status: Int?, statusText: String?, error: String?, milliseconds: Double?
  var bad: Bool { error != nil || status ?? 0 >= 400 }
}

/// One page of the built-in browser. It outlives the pane that shows it, so
/// hiding a tab does not reload it.
@MainActor @Observable
final class BrowserPage: NSObject {
  let id: String
  private(set) var url: URL?
  private(set) var title = ""
  private(set) var loading = false
  private(set) var progress = 0.0
  private(set) var canGoBack = false
  private(set) var canGoForward = false
  var lastError: String?

  @ObservationIgnored private(set) unowned var browser: Browser
  @ObservationIgnored let web: BrowserWebView
  @ObservationIgnored private(set) var console: [ConsoleEntry] = []
  @ObservationIgnored private(set) var requests: [RequestEntry] = []
  /// A restored address that has not been loaded yet.
  @ObservationIgnored private var pending: URL?
  @ObservationIgnored private var observers: [NSKeyValueObservation] = []
  @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
  @ObservationIgnored private var started = Date()
  @ObservationIgnored private var counter = 0
  private static let entries = 200
  static let world = WKContentWorld.world(name: "prospero")

  init(_ id: String, browser: Browser, restoring address: URL?) {
    self.id = id
    self.browser = browser
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = browser.data
    configuration.applicationNameForUserAgent = Browser.safari
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.preferences.isElementFullscreenEnabled = true
    // As in iTerm2: the only way to have "Inspect Element" inside the app.
    configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
    let content = configuration.userContentController
    content.addUserScript(WKUserScript(source: BrowserScripts.tools, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Self.world))
    content.addUserScript(WKUserScript(source: BrowserScripts.telemetry, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
    // A page that has never been on screen still gets a real size.
    web = BrowserWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
    super.init()
    content.add(WeakHandler(self), contentWorld: .page, name: "prosperoTelemetry")
    web.isInspectable = true
    web.allowsBackForwardNavigationGestures = true
    web.allowsMagnification = true
    web.navigationDelegate = self
    web.uiDelegate = self
    url = address
    pending = address
    title = address?.host() ?? ""
    observers = [
      web.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
      web.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
      web.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
      web.observe(\.estimatedProgress) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
      web.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
      web.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
    ]
  }

  var name: String { title.isEmpty ? url?.host() ?? L("New Page", "新网页") : title }
  /// On screen now. WebKit pauses animation frames of pages that are not.
  var visible: Bool { web.window?.isVisible == true && !web.isHiddenOrHasHiddenAncestor }
  var agentActive: Bool { web.agents > 0 }

  private func refresh() {
    if pending == nil {
      if let current = web.url, current.absoluteString != "about:blank", current != url { url = current; browser.remember(self) }
      let next = web.title ?? ""
      if next != title { title = next }
    }
    if loading != web.isLoading { loading = web.isLoading }
    if abs(progress - web.estimatedProgress) > 0.01 { progress = web.estimatedProgress }
    if canGoBack != web.canGoBack { canGoBack = web.canGoBack }
    if canGoForward != web.canGoForward { canGoForward = web.canGoForward }
  }

  // MARK: Navigation

  func go(_ address: URL) {
    pending = nil
    lastError = nil
    url = address
    browser.remember(self)
    web.load(URLRequest(url: address))
  }

  /// Loads a restored page when it is first shown or used.
  func wake() { if let pending { go(pending) } }

  func reload() {
    if pending != nil { return wake() }
    lastError = nil
    if web.url == nil, let url { go(url) } else { web.reload() }
  }

  /// Returns when loading has finished or failed, or after `seconds`.
  func settle(_ seconds: Double = 30) async {
    guard web.isLoading, !Task.isCancelled else { return }
    let limit = Task { try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { settled() } }
    await withTaskCancellationHandler {
      await withCheckedContinuation { waiting.append($0) }
    } onCancel: { Task { @MainActor in self.settled() } }
    limit.cancel()
  }
  private func settled() {
    refresh()
    let all = waiting
    waiting = []
    all.forEach { $0.resume() }
  }

  func close() {
    observers = []
    web.stopLoading()
    web.navigationDelegate = nil
    web.uiDelegate = nil
    web.configuration.userContentController.removeAllUserScripts()
    web.configuration.userContentController.removeAllScriptMessageHandlers()
    web.removeFromSuperview()
    settled()
  }

  private func failed(_ error: Error) {
    let error = error as NSError
    // Cancelled by a newer load, or turned into a download.
    if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
      DispatchQueue.main.async { [self] in if !web.isLoading { settled() } }
      return
    }
    if error.domain != "WebKitErrorDomain" || error.code != 102 {
      lastError = "\(error.localizedDescription) (\(error.code))"
      if let url { record(url: url.absoluteString, method: "GET", type: "document", error: error.localizedDescription) }
    }
    settled()
  }

  // MARK: Telemetry

  func note(_ level: String, _ text: String, url: String? = nil, line: Int? = nil) {
    counter += 1
    console.append(ConsoleEntry(id: counter, level: level, text: String(text.prefix(2000)), time: Date(), url: url, line: line))
    if console.count > Self.entries { console.removeFirst(console.count - Self.entries) }
  }

  private func record(url: String, method: String, type: String, status: Int? = nil, statusText: String? = nil, error: String? = nil, ms: Double? = nil) {
    guard !url.hasPrefix("data:") else { return }
    let url = String(url.prefix(1000))
    // A failed image is reported by its element and by the resource timing.
    if let index = requests.lastIndex(where: { $0.url == url && $0.time > started }), type != "fetch", type != "xhr", type != "document",
      requests[index].type != "fetch", requests[index].type != "xhr" {
      requests[index].status = requests[index].status ?? status
      requests[index].error = requests[index].error ?? error
      requests[index].milliseconds = requests[index].milliseconds ?? ms
      return
    }
    counter += 1
    requests.append(RequestEntry(id: counter, url: url, method: method, type: type, time: Date(), status: status, statusText: statusText, error: error, milliseconds: ms))
    if requests.count > Self.entries { requests.removeFirst(requests.count - Self.entries) }
  }

  fileprivate func receive(_ body: Any) {
    guard let message = body as? [String: Any], let kind = message["kind"] as? String else { return }
    if kind == "console", let level = message["level"] as? String, ["log", "info", "warn", "error", "debug"].contains(level), let text = message["text"] as? String {
      note(level, text, url: message["url"] as? String, line: message["line"] as? Int)
    } else if kind == "request", let url = message["url"] as? String {
      record(url: url, method: String((message["method"] as? String ?? "GET").prefix(16)), type: String((message["type"] as? String ?? "other").prefix(32)),
        status: message["status"] as? Int, statusText: (message["statusText"] as? String).map { String($0.prefix(100)) },
        error: message["failed"] as? Bool == true ? String((message["error"] as? String ?? "Failed").prefix(300)) : nil, ms: message["ms"] as? Double)
    }
  }

  func showInspector() {
    // Private, like the setting above; nothing happens if WebKit drops it.
    let get = NSSelectorFromString("_inspector"), show = NSSelectorFromString("show")
    guard web.responds(to: get), let inspector = web.perform(get)?.takeUnretainedValue() as? NSObject, inspector.responds(to: show) else { return }
    inspector.perform(show)
  }
}

/// The content controller keeps its handlers; this keeps the page out of that.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
  weak var page: BrowserPage?
  init(_ page: BrowserPage) { self.page = page }
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { page?.receive(message.body) }
}

extension BrowserPage: WKNavigationDelegate {
  func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
    guard let target = action.request.url, action.targetFrame?.isMainFrame != false else { return decisionHandler(.allow) }
    if action.shouldPerformDownload { return decisionHandler(.download) }
    if BrowserRules.allowed(target) || target.absoluteString == "about:blank" { return decisionHandler(.allow) }
    lastError = L("Blocked a link that is not a web page: ", "已阻止非网页链接：") + String(target.absoluteString.prefix(200))
    decisionHandler(.cancel)
  }

  func webView(_ web: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
    if response.isForMainFrame, let http = response.response as? HTTPURLResponse, let url = http.url {
      record(url: url.absoluteString, method: "GET", type: "document", status: http.statusCode, ms: Date().timeIntervalSince(started) * 1000)
    }
    decisionHandler(response.canShowMIMEType ? .allow : .download)
  }

  func webView(_ web: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { started = Date(); lastError = nil; refresh() }
  func webView(_ web: WKWebView, didCommit navigation: WKNavigation!) { refresh() }
  func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) { settled() }
  func webView(_ web: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
  func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
  func webViewWebContentProcessDidTerminate(_ web: WKWebView) {
    lastError = L("The page stopped working. Reload to try again.", "网页已停止响应，请重新载入。")
    settled()
  }
  func webView(_ web: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
  func webView(_ web: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }
}

extension BrowserPage: WKDownloadDelegate {
  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename name: String, completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
    guard visible, !agentActive, let window = web.window, window.attachedSheet == nil else {
      note("warn", "Download not saved: only the user can start one (\(name))")
      return completionHandler(nil)
    }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = name
    panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    panel.beginSheetModal(for: window) { answer in
      guard answer == .OK, let url = panel.url else { return completionHandler(nil) }
      // WebKit does not overwrite; the panel has already asked.
      try? FileManager.default.removeItem(at: url)
      completionHandler(url)
    }
  }
  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
    if (error as NSError).code != NSURLErrorCancelled { lastError = error.localizedDescription }
  }
}

extension BrowserPage: WKUIDelegate {
  func webView(_ web: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = action.request.url, BrowserRules.allowed(url) { browser.open(url, from: self, focus: !agentActive) }
    return nil
  }

  /// Page dialogs block the page. Without a user in front of it they would
  /// block the agent too, so they are answered at once and noted.
  private func ask(_ text: String, cancel: Bool, field: NSTextField? = nil, _ done: @escaping (Bool) -> Void) {
    guard visible, !agentActive, let window = web.window, window.attachedSheet == nil else {
      note("warn", "Page dialog answered \(cancel ? "Cancel" : "OK") automatically: \(text)")
      return done(false)
    }
    let alert = NSAlert()
    alert.messageText = BrowserRules.site(url)
    alert.informativeText = String(text.prefix(2000))
    alert.accessoryView = field
    alert.addButton(withTitle: L("OK", "好"))
    if cancel { alert.addButton(withTitle: L("Cancel", "取消")) }
    if let field { alert.window.initialFirstResponder = field }
    alert.beginSheetModal(for: window) { done($0 == .alertFirstButtonReturn) }
  }
  func webView(_ web: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
    ask(message, cancel: false) { _ in completionHandler() }
  }
  func webView(_ web: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
    ask(message, cancel: true) { completionHandler($0) }
  }
  func webView(_ web: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
    let field = NSTextField(string: defaultText ?? "")
    field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
    ask(prompt, cancel: true, field: field) { completionHandler($0 ? field.stringValue : nil) }
  }
  func webView(_ web: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
    guard visible, !agentActive, let window = web.window, window.attachedSheet == nil else {
      note("warn", "File picker not shown: only the user can choose files")
      return completionHandler(nil)
    }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    panel.canChooseDirectories = parameters.allowsDirectories
    panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
  }
  func webView(_ web: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
  func webViewDidClose(_ web: WKWebView) {}
}
