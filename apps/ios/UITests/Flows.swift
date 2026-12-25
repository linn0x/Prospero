import XCTest

/// Drives the app against an isolated daemon with a fake agent. The pairing
/// code and a folder for pictures come from the environment.
final class Flows: XCTestCase {
  private var app: XCUIApplication!
  private static let names = ["testBot", "testComputerAndSettings", "testConversation", "testFilesAndChanges", "testFullScreenProgram", "testNewSessionLook", "testOtherAreas", "testTerminal", "testOrchestration"]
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
    sees("Studio"); if pictures { shot("01-home") }
    tap("新建会话")
    tap("更换工作区"); if pictures { shot("02-folders") }
    tap("projects"); tap("webshop"); tap("选择当前文件夹")
    sees("webshop"); if pictures { shot("03-new-session") }
    tap("新建会话")
    sees("准备好了", 30)
  }
  @MainActor private func back() { at(0.07, 0.095) }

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

  @MainActor private func terminal() {
    sees("Studio")
    tap("终端"); tap("新建终端")
    sees("Ctrl 修饰键", 20)
    sleep(2)
  }
  @MainActor private func run(_ command: String) {
    fill("输入 Shell 命令", command); tap(app.buttons["发送到终端并执行"].exists ? "发送到终端并执行" : "发送回车"); sleep(2)
  }

  @MainActor func testTerminal() {
    terminal()
    run("echo a$((40+2))b; ls projects")
    shot("10-terminal")
    back()
    sees("运行中"); shot("11-terminals")
  }

  @MainActor func testFullScreenProgram() {
    terminal()
    run("vi projects/webshop/README.md"); sleep(2); shot("70-vi")
    back(); sees("运行中"); tapHolding("运行中"); sleep(4); shot("71-vi-reopened")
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
    back(); back()
    tap("查看项目改动")
    sees("未暂存"); shot("24-changes")
    // Staging is a swipe on the row, as it was.
    app.buttons["README.md，未暂存"].swipeLeft(); tap("暂存"); sees("已暂存")
    fill("提交信息", "try it")
    shot("25-staged"); tap("提交"); sleep(4); shot("26-committed")
    XCTAssertFalse(app.buttons["README.md，已暂存"].exists || app.buttons["README.md，未暂存"].exists)
  }

  @MainActor func testComputerAndSettings() {
    sees("Studio")
    tap("更多功能"); shot("29-more"); tap("应用设置"); sees("外观"); shot("31-settings")
  }

  @MainActor func testOtherAreas() {
    sees("Studio")
    tap("更多功能"); tap("账号与模型源"); sees("订阅管理", 20); shot("40-accounts")
    back()
    tap("助理模式"); sees("Prospero Bot", 20); shot("41-bots")
    tap("编码模式"); tap("编排"); sees("任务编排", 20); shot("42-runs")
  }

  @MainActor func testBot() {
    sees("Studio")
    tap("助理模式")
    tapHolding("Prospero Bot"); sleep(6); shot("50-bot-chat")
  }

  @MainActor func testNewSessionLook() {
    sees("Studio"); tap("新建会话"); sleep(3); shot("80-new-session")
    app.swipeUp(); sleep(1); shot("81-new-session-more")
  }
}
