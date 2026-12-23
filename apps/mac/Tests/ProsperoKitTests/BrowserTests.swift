import XCTest
@testable import ProsperoKit

final class BrowserTests: XCTestCase {
  func testAddresses() throws {
    for (text, url) in [("localhost:3000", "http://localhost:3000/"), ("127.0.0.1:5173/app", "http://127.0.0.1:5173/app"),
      ("[::1]:80/x?y#z", "http://[::1]:80/x?y#z"), ("example.com/docs", "https://example.com/docs"), ("HTTPS://Example.com", "https://example.com/"),
      ("example.com:8443/a", "https://example.com:8443/a"), ("app.localhost:9", "http://app.localhost:9/")] {
      XCTAssertEqual(try BrowserRules.normalize(text).absoluteString, url)
    }
    for text in ["", "file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi", "about:blank", "https://", "a\nb", "mailto:x@y.z"] {
      XCTAssertThrowsError(try BrowserRules.normalize(text), text)
    }
  }

  func testLoopback() {
    for text in ["http://localhost:3000/", "http://127.0.0.1", "http://[::1]:5", "http://a.localhost"] { XCTAssertTrue(BrowserRules.isLoopback(URL(string: text)), text) }
    for text in ["https://github.com", "http://localhost@evil.com/", "http://localhost.evil.com", "http://127.0.0.1.evil.com"] { XCTAssertFalse(BrowserRules.isLoopback(URL(string: text)), text) }
  }

  func testApproval() {
    func asks(_ action: String, _ url: String, dev: Bool = false) -> Bool {
      BrowserRules.needsApproval(action, URL(string: url), developer: dev, trusted: ["docs.example.com"])
    }
    XCTAssertFalse(asks("navigate", "http://localhost:3000/"))
    XCTAssertFalse(asks("press", "http://127.0.0.1:5173/app"))
    XCTAssertTrue(asks("eval", "http://localhost:3000/"))
    XCTAssertFalse(asks("eval", "http://localhost:3000/", dev: true))
    XCTAssertTrue(asks("eval", "https://docs.example.com/guide", dev: true), "trust never covers scripts")
    XCTAssertFalse(asks("click", "https://docs.example.com/guide"))
    XCTAssertTrue(asks("click", "https://docs.example.com:8443/guide"), "another port is another site")
    XCTAssertTrue(asks("press", "https://other.example.com/", dev: true))
  }

  func testKeys() throws {
    XCTAssertEqual(try BrowserKey("Enter").characters, "\r")
    XCTAssertEqual(try BrowserKey("a").code, 0)
    XCTAssertEqual(try BrowserKey("A").modifiers, .shift)
    XCTAssertEqual(try BrowserKey("Shift+a").characters, "A")
    XCTAssertEqual(try BrowserKey("!").code, 18)
    XCTAssertEqual(try BrowserKey("Control+c").characters, "\u{3}")
    XCTAssertEqual(try BrowserKey("Meta+Shift+z").modifiers, [.command, .shift])
    XCTAssertEqual(try BrowserKey("Meta++").code, 24)
    XCTAssertEqual(try BrowserKey("+").characters, "+")
    for name in ["", "Hyper+a", "Nope", "é"] { XCTAssertThrowsError(try BrowserKey(name), name) }
  }

  func testBridgeAuthenticatesAndCancels() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let cancelled = expectation(description: "cancelled")
    let bridge = try BrowserBridge(folder: folder) { method, path, body in
      if path == "/slow" { try? await Task.sleep(for: .seconds(20)); if Task.isCancelled { cancelled.fulfill() } }
      return .init(status: 200, body: Data("\(method) \(path) \(body.count)".utf8))
    }
    bridge.start()
    let file = folder.appendingPathComponent("browser-bridge.json")
    for _ in 0..<200 where !FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    let info = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    XCTAssertEqual(info["pid"] as? Int, Int(getpid()))
    let base = try XCTUnwrap(URL(string: XCTUnwrap(info["baseUrl"] as? String)))
    let configuration = URLSessionConfiguration.ephemeral
    configuration.connectionProxyDictionary = [:]
    let session = URLSession(configuration: configuration)
    func send(_ path: String, token: String?, body: Int = 0) async throws -> (Int, String) {
      var request = URLRequest(url: base.appendingPathComponent(path))
      if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "authorization") }
      if body > 0 { request.httpMethod = "POST"; request.httpBody = Data(count: body) }
      let (data, response) = try await session.data(for: request)
      return ((response as! HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))
    }
    let token = try XCTUnwrap(info["token"] as? String)
    let none = try await send("v1/health", token: nil).0, wrong = try await send("v1/health", token: String(token.reversed())).0
    XCTAssertEqual([none, wrong], [401, 401])
    let large = try await send("v1/action", token: token, body: 200_000).1
    XCTAssertEqual(large, "POST /v1/action 200000", "a body that arrives in pieces")
    let slow = Task { try await send("slow", token: token) }
    try await Task.sleep(for: .milliseconds(200))
    slow.cancel()
    await fulfillment(of: [cancelled], timeout: 3)
    bridge.stop()
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
  }
}
