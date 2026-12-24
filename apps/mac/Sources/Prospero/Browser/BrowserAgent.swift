import AppKit
import JavaScriptCore
import ProsperoKit
import WebKit

/// The actions of `prospero browser` and the browser MCP server. Names,
/// parameters and results are a contract with `browser_bridge.rs`.
extension Browser {
  func serve(_ method: String, _ path: String, _ body: Data) async -> BrowserBridge.Reply {
    func reply(_ status: Int, _ object: [String: Any]) -> BrowserBridge.Reply {
      .init(status: status, body: (try? JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes)) ?? Data(#"{"ok":false,"error":"result"}"#.utf8))
    }
    switch (method, path) {
    case ("GET", "/v1/health"): return reply(200, ["ok": true, "pid": Int(getpid())])
    case ("GET", "/v1/state"): return reply(200, ["ok": true, "state": state])
    case ("POST", "/v1/action"):
      do {
        guard let request = try JSONSerialization.jsonObject(with: body) as? [String: Any], let action = request["action"] as? String else { throw BrowserError("Expected JSON object body") }
        return reply(200, try await perform(action, Parameters(request["params"] as? [String: Any] ?? [:]), request["sessionId"] as? String))
      } catch { return reply(400, ["ok": false, "error": error.localizedDescription]) }
    default: return reply(404, ["ok": false, "error": "Not found"])
    }
  }

  struct Parameters {
    let values: [String: Any]
    init(_ values: [String: Any]) { self.values = values }
    func text(_ key: String) -> String? { (values[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    func number(_ key: String) -> Double? { (values[key] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() || !$0.doubleValue.isFinite ? nil : $0.doubleValue } }
    func flag(_ key: String) -> Bool { values[key] as? Bool == true }
    func limit() -> Int { Int(min(200, max(1, number("limit") ?? 50))) }
    var target: [String: Any] { ["ref": text("ref") ?? "", "selector": text("selector") ?? ""] }
    var targetName: String { text("ref") ?? text("selector") ?? "" }
  }

  // MARK: State

  private func info(_ page: BrowserPage) -> [String: Any] {
    var out: [String: Any] = ["id": page.id, "url": page.url?.absoluteString ?? "about:blank", "title": page.name, "loading": page.web.isLoading,
      "canGoBack": page.web.canGoBack, "canGoForward": page.web.canGoForward, "visible": page.visible]
    if let error = page.lastError { out["lastError"] = error }
    return out
  }
  private static func stamp(_ date: Date) -> Int { Int(date.timeIntervalSince1970 * 1000) }

  var state: [String: Any] {
    let page = active.flatMap { pages[$0] } ?? ordered.last
    var out: [String: Any] = ["tabs": ordered.map(info), "devMode": developer, "trustedHosts": trusted.sorted(), "devToolsOpen": false,
      "consoleCount": page?.console.count ?? 0, "consoleErrorCount": page?.console.count { $0.level == "error" } ?? 0,
      "networkCount": page?.requests.count ?? 0, "networkErrorCount": page?.requests.count { $0.bad } ?? 0]
    if let page { out["activeTabId"] = page.id }
    if let activity {
      var value: [String: Any] = ["action": activity.action, "startedAt": Self.stamp(activity.started)]
      if let detail = activity.detail { value["detail"] = detail }
      if let session = activity.session { value["sessionId"] = session }
      out["agentActivity"] = value
    }
    if let approval {
      out["pendingApproval"] = ["id": approval.id.uuidString, "action": approval.action, "url": approval.url?.absoluteString ?? "", "host": BrowserRules.site(approval.url),
        "detail": approval.detail, "createdAt": Self.stamp(approval.created)]
    }
    if let handoff {
      out["humanTakeover"] = ["id": handoff.id.uuidString, "tabId": handoff.page, "url": pages[handoff.page]?.url?.absoluteString ?? "", "reason": handoff.reason, "createdAt": Self.stamp(handoff.created)]
    }
    return out
  }

  private func find(_ id: String?) throws -> BrowserPage {
    if let id {
      guard let page = pages[id] else { throw BrowserError("未找到标签页: \(id)") }
      return page
    }
    guard let page = active.flatMap({ pages[$0] }) ?? ordered.last else { throw BrowserError("没有打开的网页，请先执行 browser open / No page is open; run browser open first") }
    return page
  }

  // MARK: Actions

  /// One action at a time; reading lists does not wait for the others.
  func perform(_ action: String, _ params: Parameters, _ session: String?) async throws -> [String: Any] {
    switch action {
    case "tabs": return ["ok": true, "state": state]
    case "console":
      let page = try find(params.text("tabId")), level = params.text("level")
      return ["ok": true, "tab": info(page), "entries": page.console.filter { level == nil || $0.level == level }.suffix(params.limit()).map { entry in
        var out: [String: Any] = ["id": entry.id, "tabId": page.id, "level": entry.level, "text": entry.text, "timestamp": Self.stamp(entry.time)]
        if let url = entry.url { out["url"] = url }
        if let line = entry.line { out["line"] = line }
        return out
      }]
    case "network":
      let page = try find(params.text("tabId"))
      return ["ok": true, "tab": info(page), "partial": true,
        "note": "WebKit reports page loads, fetch, XHR and page resources. Requests by workers, preflights and some cross-site statuses are missing, so a request not listed here may still have happened. Web Inspector shows them all.",
        "entries": page.requests.filter { !params.flag("errorsOnly") || $0.bad }.suffix(params.limit()).map { entry in
          var out: [String: Any] = ["id": entry.id, "tabId": page.id, "requestId": String(entry.id), "url": entry.url, "method": entry.method, "resourceType": entry.type, "timestamp": Self.stamp(entry.time)]
          if let status = entry.status { out["status"] = status }
          if let text = entry.statusText { out["statusText"] = text }
          if let error = entry.error { out["failed"] = true; out["errorText"] = error }
          if let ms = entry.milliseconds { out["durationMs"] = Int(ms) }
          return out
        }]
    default: break
    }
    let previous = last
    let (gate, open) = AsyncStream<Void>.makeStream()
    last = Task { for await _ in gate {} }
    defer { open.finish() }
    await previous?.value
    if Task.isCancelled { throw BrowserError("浏览器操作已取消") }
    activity = Activity(action: action, detail: params.text("url") ?? params.text("ref") ?? params.text("selector") ?? params.text("key") ?? params.text("reason"), session: session)
    defer { activity = nil }
    return try await run(action, params, session)
  }

  private func run(_ action: String, _ params: Parameters, _ session: String?) async throws -> [String: Any] {
    let began = Date()
    func loaded(_ page: BrowserPage) async throws -> [String: Any] {
      // The command gives up after 75 seconds, time spent on approval included.
      await page.settle(min(30, max(3, 70 - Date().timeIntervalSince(began))))
      if Task.isCancelled { throw BrowserError("浏览器操作已取消") }
      guard pages[page.id] != nil else { throw BrowserError("标签页在导航完成前已关闭") }
      if let error = page.lastError { return ["ok": false, "error": "页面加载失败: \(error)", "loadError": error, "tab": info(page), "state": state] }
      return ["ok": true, "tab": info(page), "state": state]
    }
    if action == "open" || action == "navigate" || action == "new_tab" {
      let raw = params.text("url")
      if raw == nil, action != "new_tab" { throw BrowserError("缺少 url 参数") }
      let url = try raw.map(BrowserRules.normalize)
      let existing = action == "new_tab" || params.flag("newTab") ? nil : try params.text("tabId").map { try find($0) } ?? (try? find(nil))
      if let url { try await approve("navigate", url, L("Open \(url.absoluteString)", "打开页面 \(url.absoluteString)"), session: session) }
      if let existing, pages[existing.id] != nil, let url {
        existing.web.beginAgent()
        defer { existing.web.endAgent() }
        active = existing.id
        existing.go(url)
        return try await loaded(existing)
      }
      let page = try self.open(nil, session: session)
      page.web.beginAgent()
      defer { page.web.endAgent() }
      if let url { page.go(url) }
      return try await loaded(page)
    }
    if action == "close_tab" {
      if let page = try params.text("tabId").map({ try find($0) }) ?? (try? find(nil)) {
        for window in app.windows where window.model.layout.sessions.contains(page.id) { window.model.close(page.id) }
      }
      return ["ok": true, "state": state]
    }

    let page = try find(params.text("tabId")), web = page.web
    active = page.id
    if action == "select_tab" { return ["ok": true, "state": state] }
    page.wake()
    // Counted while the agent acts, so nothing the page does in return takes
    // the keyboard. While it only waits, for the user or the page, the page is
    // the user's: they may have to sign in.
    var acting = false
    func act() { if !acting { acting = true; web.beginAgent() } }
    defer { if acting { web.endAgent() } }
    if ["back", "forward", "reload", "scroll"].contains(action) { act() }
    func call(_ function: String, _ arguments: [String: Any]) async throws -> Any? { try await page.call(function, arguments) }
    func ask(_ name: String, _ detail: String) async throws { try await approve(name, on: page, detail, session: session); act() }

    switch action {
    case "back", "forward", "reload":
      if action == "back" { web.goBack() } else if action == "forward" { web.goForward() } else { page.reload() }
      try? await Task.sleep(for: .milliseconds(30))
      await page.settle()
      return ["ok": true, "state": state]
    case "stop":
      web.stopLoading()
      return ["ok": true, "state": state]
    case "snapshot":
      await page.settle(10)
      let most = Int(min(5000, max(1, params.number("maxNodes") ?? 400)))
      let result = try await call("return prospero.snapshot(only, most)", ["only": params.flag("interactiveOnly"), "most": most]) as? [String: Any]
      return ["ok": true, "tab": info(page), "nodeCount": result?["count"] ?? 0, "snapshot": result?["text"] ?? ""]
    case "click":
      try await ask("click", L("Click \(params.targetName)", "点击元素 \(params.targetName)"))
      let (x, y, cover) = try await page.point(params.target)
      page.click(x, y)
      await page.flush()
      var out: [String: Any] = ["ok": true, "x": Int(x.rounded()), "y": Int(y.rounded())]
      if !cover.isEmpty { out["coveredBy"] = cover }
      out["tab"] = info(page)
      return out
    case "type":
      guard let text = params.values["text"] as? String else { throw BrowserError("缺少 text 参数") }
      try await ask("type", L("Type into \(params.targetName)", "向元素输入内容 \(params.targetName)"))
      let arguments = params.target.merging(["clear": params.flag("clear")]) { $1 }
      if try await call("return prospero.focus(ref, selector, clear)", arguments) as? Bool != true {
        let (x, y, _) = try await page.point(params.target)
        page.click(x, y)
        await page.flush()
      }
      // As text, not keys: the user's input method must not see it.
      if !text.isEmpty { web.insertText(text) }
      if params.flag("submit") { page.press(try BrowserKey("Enter")) }
      await page.flush()
      return ["ok": true, "tab": info(page)]
    case "press":
      guard let name = params.text("key") else { throw BrowserError("缺少 key 参数") }
      let key = try BrowserKey(name)
      try await ask("press", L("Press \(name)", "发送按键 \(name)"))
      page.press(key)
      await page.flush()
      return ["ok": true, "key": name]
    case "scroll":
      page.scroll(x: params.number("x"), y: params.number("y"), dx: params.number("deltaX") ?? 0, dy: params.number("deltaY") ?? 480)
      await page.flush()
      return ["ok": true]
    case "select":
      guard let value = params.text("value") else { throw BrowserError("缺少 value 参数") }
      try await ask("select", L("Choose \(value)", "选择下拉选项 \(value)"))
      return ["ok": true, "selected": try await call("return prospero.select(ref, selector, value)", params.target.merging(["value": value]) { $1 }) ?? value]
    case "wait": return try await wait(page, params)
    case "screenshot":
      await page.settle(10)
      return ["ok": true, "tab": info(page), "mimeType": "image/png", "dataBase64": try await page.screenshot().base64EncodedString()]
    case "eval":
      guard let expression = params.text("expression") else { throw BrowserError("缺少 expression 参数") }
      try await ask("eval", L("Run a script on this page: ", "在页面执行脚本：") + expression.prefix(300))
      return ["ok": true, "value": try await page.evaluate(expression)]
    case "handoff":
      let note = try await handOff(page, params.text("reason") ?? L("Finish signing in or verifying on this page, then continue.", "请在网页中完成登录或验证，然后点击继续。"))
      return ["ok": true, "resumed": true, "tab": pages[page.id].map(info) ?? [:]].merging(note.map { ["note": $0] } ?? [:]) { $1 }
    default: throw BrowserError("Unsupported browser action: \(action)")
    }
  }

  private func wait(_ page: BrowserPage, _ params: Parameters) async throws -> [String: Any] {
    let text = params.text("text"), selector = params.text("selector"), part = params.text("urlIncludes")
    if text == nil, selector == nil, part == nil {
      try await Task.sleep(for: .milliseconds(min(30_000, max(0, params.number("ms") ?? 0))))
      return ["ok": true, "matched": true, "url": page.url?.absoluteString ?? ""]
    }
    let limit = min(30_000, max(200, params.number("timeoutMs") ?? 10_000)), end = Date().addingTimeInterval(limit / 1000)
    while Date() < end {
      if Task.isCancelled { throw BrowserError("浏览器操作已取消") }
      let there = part.map { page.web.url?.absoluteString.contains($0) == true } ?? true
      // A page that is changing cannot answer; ask again.
      if there, (try? await page.call("return prospero.has(text, selector)", ["text": text ?? "", "selector": selector ?? ""])) as? Bool == true {
        return ["ok": true, "matched": true, "url": page.web.url?.absoluteString ?? ""]
      }
      try? await Task.sleep(for: .milliseconds(150))
    }
    throw BrowserError("等待页面条件超时 (\(Int(limit))ms)")
  }
}

// MARK: Acting on a page

/// Events go straight to the web view, as iTerm2's companion does it, so WebKit
/// treats them as the user's own. This works without a key window and for pages
/// that are not on screen.
extension BrowserPage {
  static func message(_ error: Error) -> BrowserError {
    let info = (error as NSError).userInfo
    let text = info["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
    return BrowserError(text.hasPrefix("Error: ") ? String(text.dropFirst(7)) : text)
  }

  func call(_ function: String, _ arguments: [String: Any]) async throws -> Any? {
    do { return try await web.callAsyncJavaScript(function, arguments: arguments, in: nil, contentWorld: Self.world) } catch { throw Self.message(error) }
  }

  /// The address of the document that is there now.
  func document() async throws -> URL? { (try await call("return location.href", [:]) as? String).flatMap { URL(string: $0) } }

  /// The page answers in order, so it has handled earlier events after this.
  func flush() async { _ = try? await call("return new Promise(done => setTimeout(done, 20))", [:]) }

  func point(_ target: [String: Any]) async throws -> (Double, Double, String) {
    guard let place = try await call("return prospero.point(ref, selector)", target) as? [String: Any], let x = place["x"] as? Double, let y = place["y"] as? Double else { throw BrowserError("无法解析目标元素坐标") }
    return (x, y, place["cover"] as? String ?? "")
  }

  private func inWindow(_ x: Double, _ y: Double) -> NSPoint {
    let scale = web.pageZoom * web.magnification
    let point = NSPoint(x: x * scale, y: web.isFlipped ? y * scale : web.bounds.height - y * scale)
    return web.convert(point, to: nil)
  }

  func click(_ x: Double, _ y: Double) {
    for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
      guard let event = NSEvent.mouseEvent(with: type, location: inWindow(x, y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: web.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0) else { continue }
      switch type {
      case .mouseMoved: web.mouseMoved(with: event)
      case .leftMouseDown: web.mouseDown(with: event)
      default: web.mouseUp(with: event)
      }
    }
  }

  func press(_ key: BrowserKey) {
    var flags: NSEvent.ModifierFlags = []
    if key.modifiers.contains(.shift) { flags.insert(.shift) }
    if key.modifiers.contains(.control) { flags.insert(.control) }
    if key.modifiers.contains(.option) { flags.insert(.option) }
    if key.modifiers.contains(.command) { flags.insert(.command) }
    if (123...126).contains(key.code) { flags.formUnion([.numericPad, .function]) }
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: web.window?.windowNumber ?? 0, context: nil, characters: key.characters, charactersIgnoringModifiers: key.plain, isARepeat: false, keyCode: key.code) else { continue }
      if type == .keyDown { web.keyDown(with: event) } else { web.keyUp(with: event) }
    }
    // The menu does this one for a real key press.
    if key.modifiers == .command, key.plain == "a" { web.selectAll(nil) }
  }

  func scroll(x: Double?, y: Double?, dx: Double, dy: Double) {
    let place = inWindow(x ?? web.bounds.width / 2, y ?? web.bounds.height / 2)
    guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(clamping: Int(-dy)), wheel2: Int32(clamping: Int(-dx)), wheel3: 0) else { return }
    let screen = web.window?.convertPoint(toScreen: place) ?? place
    event.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
    if let wheel = NSEvent(cgEvent: event) { web.scrollWheel(with: wheel) }
  }

  /// One pixel per point, so places in the picture are places on the page.
  func screenshot() async throws -> Data {
    let configuration = WKSnapshotConfiguration()
    configuration.afterScreenUpdates = false
    let image = try await web.takeSnapshot(configuration: configuration), size = web.bounds.size
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw BrowserError("截图失败 / Could not take a screenshot") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    image.draw(in: NSRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw BrowserError("截图失败 / Could not take a screenshot") }
    return png
  }

  /// Runs an expression and waits for it if it is a promise. Statements run as
  /// a script whose last value counts. The kind is settled by a syntax check,
  /// so nothing ever runs twice.
  func evaluate(_ source: String) async throws -> Any {
    func valid(_ text: String) -> Bool {
      let context = JSGlobalContextCreate(nil), script = JSStringCreateWithUTF8CString(text)
      defer { JSStringRelease(script); JSGlobalContextRelease(context) }
      return JSCheckScriptSyntax(context, script, nil, 1, nil)
    }
    let show = "(v) => { if (v === undefined) return null; try { const t = JSON.stringify(v); if (t !== undefined && !(v instanceof Node) && v !== window) return t; } catch {} return JSON.stringify(String(v)); }"
    do {
      let trimmed = source.trimmingCharacters(in: CharacterSet(charactersIn: "; \n\t\r"))
      if valid("(async () => { return (\(trimmed)\n); })") {
        let text = try await web.callAsyncJavaScript("return (\(show))(await (\(trimmed)\n));", arguments: [:], in: nil, contentWorld: .page) as? String
        return try text.map { try JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) } ?? NSNull()
      }
      let value = try await web.evaluateJavaScript(source, in: nil, contentWorld: .page)
      guard let value else { return NSNull() }
      return JSONSerialization.isValidJSONObject([value]) ? value : String(describing: value)
    } catch { throw Self.message(error) }
  }
}
