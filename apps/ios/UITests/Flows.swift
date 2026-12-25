import XCTest

/// Drives the app against an isolated daemon with a fake agent. The pairing
/// code and a folder for pictures come from the environment.
final class Flows: XCTestCase {
  private var app: XCUIApplication!
  nonisolated(unsafe) private static var used = 0
  private let shots = ProcessInfo.processInfo.environment["SHOTS"] ?? NSTemporaryDirectory()

  @MainActor override func setUp() async throws {
    continueAfterFailure = false
    app = XCUIApplication()
    // A pairing code works once, and every test starts as a new phone.
    let codes = (ProcessInfo.processInfo.environment["PAIR"] ?? "").split(separator: " ")
    let code = codes.isEmpty ? "" : String(codes[Self.used % codes.count])
    Self.used += 1
    app.launchArguments = ["--fresh", "--pair=\(code)"] + (ProcessInfo.processInfo.environment["THEME"].map { ["--theme=\($0)"] } ?? [])
    app.launch()
  }

  @MainActor private func shot(_ name: String) {
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: shots).appendingPathComponent(name + ".png"))
  }
  @MainActor private func sees(_ text: String, _ seconds: Double = 15, file: StaticString = #filePath, line: UInt = #line) {
    let found = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    if !found.waitForExistence(timeout: seconds) { shot("failed-\(line)"); XCTFail("did not see \(text)", file: file, line: line) }
  }
  @MainActor private func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
    let found = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ",")).firstMatch
    if !found.waitForExistence(timeout: 10) { shot("failed-\(line)"); XCTFail("no button \(label)", file: file, line: line); return }
    found.tap()
  }
  @MainActor private func tapHolding(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
    let found = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    if !found.waitForExistence(timeout: 10) { shot("failed-\(line)"); XCTFail("no button with \(text)", file: file, line: line); return }
    found.tap()
  }
  @MainActor private func fill(_ placeholder: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
    let found = app.descendants(matching: .any).matching(NSPredicate(format: "(elementType == 49 OR elementType == 52) AND (placeholderValue == %@ OR label == %@)", placeholder, placeholder)).firstMatch
    if !found.waitForExistence(timeout: 10) { shot("failed-\(line)"); XCTFail("no field \(placeholder)", file: file, line: line); return }
    found.tap(); found.typeText(text)
  }
  @MainActor private func say(_ text: String) {
    let field = app.textFields["消息"].exists ? app.textFields["消息"] : app.textViews["消息"]
    XCTAssert(field.waitForExistence(timeout: 10))
    field.tap(); field.typeText(text)
    tap(app.buttons["排队发送"].exists ? "排队发送" : "发送")
  }

  /// A new session in the example project.
  @MainActor private func begin(pictures: Bool = false) {
    sees("Studio"); if pictures { shot("01-home") }
    tap("新建会话")
    let workspace = app.descendants(matching: .any).matching(identifier: "workspace").firstMatch; XCTAssert(workspace.waitForExistence(timeout: 10)); workspace.tap(); tap("浏览电脑上的文件夹…")
    tap("projects"); tap("webshop"); if pictures { shot("02-folders") }; tap("选择此文件夹")
    sees("webshop"); if pictures { shot("03-new-session") }
    tap("创建")
    sees("说点什么开始吧", 30)
  }
  @MainActor private func back() { app.navigationBars.buttons.firstMatch.tap() }

  @MainActor func testConversation() {
    begin(pictures: true); shot("04-session-empty")
    say("guide")
    sees("登录跳转已修复", 30); sees("旧链接仍然可用", 20); shot("05-answer")
    say("approve")
    sees("需要你的许可", 20); shot("06-permission")
    tap("允许一次")
    sees("已允许", 20)
    say("question")
    sees("提交", 20); shot("07-question")
    tap("更多"); shot("08-menu")
  }

  @MainActor func testTerminal() {
    sees("Studio")
    app.tabBars.buttons["终端"].tap()
    tap("新建终端"); tap("主目录")
    let screen = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Ctrl")).firstMatch
    XCTAssert(screen.waitForExistence(timeout: 20))
    sleep(2)
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
    sleep(1)
    app.typeText("echo a$((40+2))b; ls projects\n")
    sleep(2); shot("10-terminal")
    tap("更多"); tap("复制全部")
    app.navigationBars.buttons.firstMatch.tap()
    sees("运行中"); shot("11-terminals")
  }

  @MainActor func testFilesAndChanges() {
    begin()
    tap("更多"); tap("文件")
    sees("README.md"); shot("20-files")
    tap("README.md"); sees("Webshop", 15); shot("21-preview")
    tap("更多"); tap("看源码"); shot("22-source")
    tap("更多"); tap("编辑")
    let text = app.textViews.firstMatch; XCTAssert(text.waitForExistence(timeout: 5)); text.tap(); text.typeText("edited ")
    shot("23-editing"); tap("保存"); sleep(2)
    back(); back()
    tap("更多"); tap("改动")
    sees("未暂存"); shot("24-changes")
    tap("全部暂存"); sees("已暂存")
    let message = app.textFields["提交说明"].exists ? app.textFields["提交说明"] : app.textViews["提交说明"]
    XCTAssert(message.waitForExistence(timeout: 5)); message.tap(); message.typeText("try it")
    shot("25-staged"); tap("提交"); sees("工作区是干净的", 20); shot("26-clean")
  }

  @MainActor func testComputerAndSettings() {
    sees("Studio")
    tap("更多"); tap("这台电脑"); sees("连接方式"); shot("30-computer")
    back()
    tap("更多"); tap("设置"); sees("主题"); shot("31-settings")
    tap("运行中"); sees("恢复默认"); shot("32-replies")
  }

  @MainActor func testOtherAreas() {
    sees("Studio")
    tap("更多"); tap("账号与模型源"); sleep(4); shot("40-accounts")
    back()
    app.tabBars.buttons["助理"].tap(); sleep(4); shot("41-bots")
    app.tabBars.buttons["编排"].tap(); sleep(4); shot("42-runs")
  }

  @MainActor func testBot() {
    sees("Studio")
    app.tabBars.buttons["助理"].tap()
    tapHolding("Prospero Bot"); sleep(6); shot("50-bot-chat")
    say("guide"); sleep(8); shot("51-bot-answer")
  }
  @MainActor func testOrchestration() {
    sees("Studio")
    app.tabBars.buttons["编排"].tap()
    (app.buttons["新建编排"].firstMatch.exists ? app.buttons["新建编排"].firstMatch : app.navigationBars.buttons.matching(NSPredicate(format: "label CONTAINS %@", "新建")).firstMatch).tap(); sleep(1)
    fill("这次编排要达成什么", "ship the cart"); fill("任务标题", "tests"); fill("交付要求与验收条件", "guide")
    shot("60-run-editor"); tap("创建"); sleep(5); shot("61-run")
  }

  @MainActor func testFullScreenProgram() {
    sees("Studio")
    app.tabBars.buttons["终端"].tap()
    tap("新建终端"); tap("主目录")
    XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Ctrl")).firstMatch.waitForExistence(timeout: 20))
    sleep(2)
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap(); sleep(1)
    app.typeText("vi projects/webshop/README.md\n"); sleep(3); shot("70-vi")
    back(); sees("运行中"); tapHolding("home"); sleep(4); shot("71-vi-reopened")
  }
  @MainActor func testNewSessionLook() {
    sees("Studio"); tap("新建会话"); sleep(3); shot("80-new-session")
    app.swipeUp(); sleep(1); shot("81-new-session-more")
  }
}
