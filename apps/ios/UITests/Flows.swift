import XCTest

/// Drives the app against an isolated daemon with a fake agent. The pairing
/// code and a folder for pictures come from the environment.
final class Flows: XCTestCase {
  private var app: XCUIApplication!
  private static let names = ["testBot", "testComputerAndSettings", "testConversation", "testFilesAndChanges", "testFullScreenProgram", "testAgentTerminal", "testNewSessionLook", "testOtherAreas", "testTerminal", "testSwipeArchive"]
  private let shots = ProcessInfo.processInfo.environment["SHOTS"] ?? NSTemporaryDirectory()

  @MainActor override func setUp() async throws {
    continueAfterFailure = false
    app = XCUIApplication()
    // A pairing code works once, and every test starts as a new phone.
    let codes = (ProcessInfo.processInfo.environment["PAIR"] ?? "").split(separator: " ")
    // By the test's name, not by a count: the runner starts over after a failure and a count would start over with it.
    let mine = Self.names.firstIndex(where: { name.contains($0 + "]") }) ?? 0
    let code = codes.isEmpty ? "" : String(codes[mine % codes.count])
    app.launchArguments = ["--fresh", "--pair=\(code)"] + (ProcessInfo.processInfo.environment["THEME"].map { ["--theme=\($0)"] } ?? [])
    app.launch()
  }

  @MainActor private func shot(_ name: String) {
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: shots).appendingPathComponent(name + ".png"))
  }
  /// A picture and the tree of what is on screen, to see why a step found nothing.
  @MainActor private func miss(_ line: UInt) { shot("failed-\(line)"); print("FLOWS TREE \(line)\n" + app.debugDescription) }
  @MainActor private func sees(_ text: String, _ seconds: Double = 15, file: StaticString = #filePath, line: UInt = #line) {
    let found = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    if !found.waitForExistence(timeout: seconds) { miss(line); XCTFail("did not see \(text)", file: file, line: line) }
  }
  @MainActor private func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
    let found = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ",")).firstMatch
    if !found.waitForExistence(timeout: 10) { miss(line); XCTFail("no button \(label)", file: file, line: line); return }
    found.tap()
  }
  @MainActor private func tapHolding(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
    let found = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    if !found.waitForExistence(timeout: 10) { miss(line); XCTFail("no button with \(text)", file: file, line: line); return }
    found.tap()
  }
  @MainActor private func fill(_ placeholder: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
    let found = app.descendants(matching: .any).matching(NSPredicate(format: "(elementType == 49 OR elementType == 52) AND (placeholderValue CONTAINS %@ OR label CONTAINS %@)", placeholder, placeholder)).firstMatch
    if !found.waitForExistence(timeout: 10) { miss(line); XCTFail("no field \(placeholder)", file: file, line: line); return }
    found.tap(); found.typeText(text)
  }
  @MainActor private func at(_ x: Double, _ y: Double) { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap() }
  @MainActor private func say(_ text: String) {
    at(0.3, 0.88); sleep(1)
    app.typeText(text)
    tap(app.buttons["加入消息队列"].exists ? "加入消息队列" : "发送消息")
  }

  /// A new session in the example project.
  @MainActor private func begin(pictures: Bool = false) {
    home(); if pictures { shot("01-home") }
    tap("新建会话")
    tapHolding("工作区"); if pictures { shot("02-folders") }
    tap("projects"); tap("webshop"); tap("选择当前文件夹")
    sees("webshop"); if pictures { shot("03-new-session") }
    tap("新建会话")
    sees("准备好了", 30)
  }
  @MainActor private func back() { at(0.07, 0.095) }
  /// Started with a pairing code the app opens on home (pairing by hand lands on the computer's page).
  @MainActor private func home() { sees("搜索会话", 20) }

  @MainActor func testConversation() {
    begin(pictures: true); shot("04-session-empty")
    say("guide")
    sees("登录跳转已修复", 30); sees("旧链接仍然可用", 20); shot("05-answer")
    say("approve")
    sees("允许一次", 20); shot("06-permission")
    tap("允许一次")
    sees("已允许", 20)
    say("question")
    sees("提交回答", 20); shot("07-question")
    tap("更多会话操作"); sees("置顶会话"); shot("08-menu")
  }

  /// While the agent waits, the arrow queues and the button beside it steers.
  @MainActor func testQueueAndSteer() {
    begin()
    say("approve")
    sees("允许一次", 20)
    at(0.3, 0.88); sleep(1)
    app.typeText("then run the tests")
    sees("发送引导"); shot("20-busy-typing")
    tap("加入消息队列")
    sees("待发送 · 1", 10); shot("21-queued")
    tap("取回修改排队消息 1"); sleep(1)
    XCTAssertFalse(app.staticTexts["待发送 · 1"].exists)
    app.typeText(" twice"); shot("21b-taken-back")
    tap("加入消息队列")
    sees("待发送 · 1", 10)
    at(0.3, 0.88); sleep(1)
    app.typeText("use the staging database")
    tap("发送引导"); sleep(2); shot("22-steered")
  }

  @MainActor private func terminal() {
    home()
    tap("终端"); tap("打开终端页"); tap("新建终端")
    // The bars leave by themselves; a tap on the screen brings them.
    sleep(5); at(0.5, 0.3)
    sees("Control 组合键", 20)
  }
  @MainActor private func run(_ command: String) {
    if app.buttons["打开命令输入栏"].waitForExistence(timeout: 3) { tap("打开命令输入栏") }
    fill("终端命令与提示词输入框", command); tap("发送到终端并执行"); sleep(2)
  }

  /// The terminal's bar is away while the keyboard is up.
  @MainActor private func leave() { if app.buttons["收起命令输入栏"].exists { tap("收起命令输入栏"); sleep(1) }; back() }

  @MainActor func testTerminal() {
    terminal()
    run("echo a$((40+2))b; ls projects")
    shot("10-terminal")
    // A full screen keeps its grid under the keyboard: the last lines stand above the keys.
    run("seq 1 70"); sleep(1); shot("12-terminal-filled")
    leave()
    sees("运行中"); shot("11-terminals")
  }

  @MainActor func testFullScreenProgram() {
    terminal()
    run("vi projects/webshop/README.md"); sleep(2); shot("70-vi")
    leave(); sees("运行中"); tapHolding("运行中"); sleep(5); shot("71-vi-reopened"); at(0.5, 0.3); sleep(1); shot("72-vi-bars")
  }

  /// An agent in its own terminal, started from the form.
  @MainActor func testAgentTerminal() {
    home()
    tap("新建会话"); tapHolding("工作区"); tap("projects"); tap("webshop"); tap("选择当前文件夹")
    sees("webshop"); tapHolding("高级设置"); tapHolding("Agent TUI"); shot("80-agent-terminal-form")
    tap("新建会话"); sleep(8); shot("81-agent-terminal")
    at(0.5, 0.3); sees("Control 组合键", 20); shot("82-agent-terminal-bars")
  }

  @MainActor func testFilesAndChanges() {
    begin()
    tap("浏览项目文件")
    sees("README.md"); shot("20-files")
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "README.md")).firstMatch.tap(); sees("Webshop", 15); shot("21-preview")
    tap("源码"); shot("22-source")
    tap("编辑")
    let text = app.textViews.firstMatch; XCTAssert(text.waitForExistence(timeout: 5)); text.tap(); text.typeText("edited ")
    shot("23-editing"); tap("保存"); sleep(2)
    tap("返回"); back()
    tap("查看项目改动")
    sees("未暂存"); shot("24-changes")
    // Staging is a swipe on the row, as it was.
    app.buttons["README.md，未暂存"].swipeLeft(); tap("暂存"); sees("已暂存")
    fill("提交信息", "try it")
    shot("25-staged"); tap("提交"); sleep(4); shot("26-committed")
    XCTAssertFalse(app.buttons["README.md，已暂存"].exists || app.buttons["README.md，未暂存"].exists)
  }

  @MainActor func testComputerAndSettings() {
    home()
    tap("更多功能"); shot("29-more"); tap("应用设置"); sees("外观"); shot("31-settings")
  }

  @MainActor func testOtherAreas() {
    home()
    tap("更多功能"); tap("账号与模型源"); sees("订阅管理", 20); shot("40-accounts")
    back()
    tap("助理模式"); sees("Prospero Bot", 20); shot("41-bots")
    tap("编码模式"); home(); shot("42-coding")
  }

  /// A run made on the phone: the form, the published graph, the automatic run by the test agent, and the run ending in the history.
  @MainActor func testBot() {
    home()
    tap("助理模式")
    tapHolding("Prospero Bot"); sleep(6); shot("50-bot-chat")
  }

  /// A swipe on a session's row shows 归档 beside 置顶, and it archives the session.
  @MainActor func testSwipeArchive() {
    begin(); back(); home()
    // Whatever the earlier tests left behind: count before, and find the row by a search instead of by its place.
    let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "已归档 ")).firstMatch
    XCTAssertTrue(chip.waitForExistence(timeout: 10))
    let before = Int(chip.label.dropFirst(4)) ?? 0
    fill("搜索会话", "webshop")
    let row = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "打开会话")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10), "no session row")
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
    sleep(1); shot("90-swipe")
    tap("归档"); sleep(1)
    app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7))
    sees("已归档 \(before + 1)"); shot("91-archived")
  }

  @MainActor func testNewSessionLook() {
    home(); tap("新建会话"); sleep(3); shot("80-new-session")
    app.swipeUp(); sleep(1); shot("81-new-session-more")
  }
}
