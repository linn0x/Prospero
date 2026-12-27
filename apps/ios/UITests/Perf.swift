import XCTest

/// Measures instead of checking: how long the first pages take, and how late frames come while a long
/// answer streams, a conversation scrolls and a terminal floods. The app writes when each frame came
/// (`--meter`); this writes when each part began and ended. Run alone, never with the flows.
final class Perf: XCTestCase {
  private var app: XCUIApplication!
  private let folder = ProcessInfo.processInfo.environment["SHOTS"] ?? NSTemporaryDirectory()
  private var marks = "", launches = 0
  private var kind: String { name.contains("Terminal") ? "terminal" : name.contains("Chat") ? "chat" : name.contains("Home") ? "home" : "start" }

  @MainActor private func launch(_ arguments: [String]) {
    app = XCUIApplication()
    app.launchArguments = arguments + ["--meter=\(folder)/frames-\(kind)\(launches).txt"]; launches += 1
    app.launch()
  }
  private func mark(_ name: String, _ from: Date) {
    marks += "\(name) \(from.timeIntervalSince1970) \(Date().timeIntervalSince1970)\n"
    try? marks.write(toFile: folder + "/marks-\(kind).txt", atomically: true, encoding: .utf8)
  }
  @MainActor private func sees(_ text: String, _ seconds: Double = 30, file: StaticString = #filePath, line: UInt = #line) {
    let found = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    if !found.waitForExistence(timeout: seconds) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("failed-\(line).png")); XCTFail("did not see \(text)", file: file, line: line) }
  }
  @MainActor private func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
    let found = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ",")).firstMatch
    if !found.waitForExistence(timeout: 10) { XCTFail("no button \(label)", file: file, line: line); return }
    found.tap()
  }
  @MainActor private func at(_ x: Double, _ y: Double) { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap() }
  @MainActor private func say(_ text: String) {
    at(0.3, 0.88); sleep(1)
    app.typeText(text)
    tap(app.buttons["加入消息队列"].exists ? "加入消息队列" : "发送消息")
  }
  @MainActor private func begin() {
    sees("搜索会话")
    tap("新建会话"); tap("更换工作区"); tap("projects"); tap("webshop"); tap("选择当前文件夹")
    sees("webshop"); tap("新建会话"); sees("准备好了")
  }
  private var code: String { String((ProcessInfo.processInfo.environment["PAIR"] ?? "").split(separator: " ").first ?? "") }
  @MainActor private func drag(_ from: Double, _ to: Double) {
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)), withVelocity: 2500, thenHoldForDuration: 0)
  }

  /// A first start that pairs, then starts of a phone that is paired already and has a conversation.
  @MainActor func testStart() {
    var from = Date(); launch(["--fresh", "--pair=\(code)"]); sees("搜索会话"); mark("first-start", from)
    begin(); say("turns"); sees("第 4 节"); sleep(2)
    for round in 1...3 {
      app.terminate(); sleep(1)
      from = Date(); launch(["--keep"]); sees("搜索会话"); mark("start-\(round)", from)
      let field = app.descendants(matching: .any).matching(NSPredicate(format: "(elementType == 49 OR elementType == 45) AND (placeholderValue CONTAINS %@ OR label CONTAINS %@)", "搜索会话", "搜索会话")).firstMatch
      field.tap(); field.typeText("turns"); sleep(1)
      let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "turns")).firstMatch
      XCTAssert(row.waitForExistence(timeout: 10))
      from = Date(); row.tap(); sleep(3); mark("open-\(round)", from)
      try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("opened-\(round).png"))
    }
  }

  /// The list of sessions under the finger, and the way to the terminals and back.
  @MainActor func testHome() {
    launch(["--fresh", "--pair=\(code)"]); sees("搜索会话"); sleep(2)
    var from = Date(); for _ in 1...6 { drag(0.75, 0.3) }; for _ in 1...6 { drag(0.3, 0.75) }; mark("scroll", from)
    // By place and with pauses: looking for a button asks the app for everything on screen, which is work of its own.
    let terminals = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "终端", "终端,")).firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    from = Date(); for _ in 1...3 { terminals.tap(); sleep(2); at(0.07, 0.095); sleep(2) }; mark("tabs", from)
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("home-after-tabs.png"))
  }

  /// A long answer as it comes, then the conversation under the finger.
  @MainActor func testChat() {
    launch(["--fresh", "--pair=\(code)"]); begin()
    say("flood"); sleep(1)
    var from = Date(); sleep(18); mark("stream-fast", from)
    sees("发送消息", 40); sleep(1)
    from = Date(); for _ in 1...6 { drag(0.3, 0.75) }; for _ in 1...6 { drag(0.75, 0.3) }; mark("scroll", from)
    say("stream"); sleep(1)
    from = Date(); sleep(12); mark("stream-slow", from)
    from = Date(); for _ in 1...4 { drag(0.3, 0.75) }; mark("scroll-while-streaming", from)
  }

  /// A terminal under a flood of lines, then under the finger.
  @MainActor func testTerminal() {
    launch(["--fresh", "--pair=\(code)"]); sees("搜索会话")
    tap("终端"); tap("新建终端"); sleep(5); at(0.5, 0.3); sees("Control 组合键")
    if app.buttons["打开命令输入栏"].waitForExistence(timeout: 3) { tap("打开命令输入栏") }
    let field = app.descendants(matching: .any).matching(NSPredicate(format: "(elementType == 49 OR elementType == 52) AND (placeholderValue CONTAINS %@ OR label CONTAINS %@)", "终端命令", "终端命令")).firstMatch
    XCTAssert(field.waitForExistence(timeout: 10)); field.tap()
    field.typeText("time seq 1 400000"); tap("发送到终端并执行")
    var from = Date(); sleep(8); mark("flood", from)
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("terminal-after-flood.png"))
    if app.buttons["收起命令输入栏"].exists { tap("收起命令输入栏"); sleep(1) }
    from = Date(); for _ in 1...5 { drag(0.3, 0.7) }; for _ in 1...5 { drag(0.7, 0.3) }; mark("scroll", from)
  }
}
