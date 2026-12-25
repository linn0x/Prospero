import XCTest

/// Drives the app against an isolated daemon with a fake agent. The pairing
/// code and a folder for pictures come from the environment.
final class Flows: XCTestCase {
  private var app: XCUIApplication!
  private let shots = ProcessInfo.processInfo.environment["SHOTS"] ?? NSTemporaryDirectory()

  @MainActor override func setUp() async throws {
    continueAfterFailure = false
    app = XCUIApplication()
    let code = ProcessInfo.processInfo.environment["PAIR"] ?? ""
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
    let found = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    if !found.waitForExistence(timeout: 10) { shot("failed-\(line)"); XCTFail("no button \(label)", file: file, line: line); return }
    found.tap()
  }
  @MainActor private func say(_ text: String) {
    let field = app.textFields["消息"].exists ? app.textFields["消息"] : app.textViews["消息"]
    XCTAssert(field.waitForExistence(timeout: 10))
    field.tap(); field.typeText(text)
    tap(app.buttons["排队发送"].exists ? "排队发送" : "发送")
  }

  @MainActor func testConversation() {
    sees("Studio"); shot("01-home")
    tap("新建会话")
    let workspace = app.descendants(matching: .any)["workspace"]; XCTAssert(workspace.waitForExistence(timeout: 10)); workspace.tap(); tap("浏览电脑上的文件夹…")
    tap("projects"); tap("webshop"); shot("02-folders"); tap("选择此文件夹")
    sees("webshop"); shot("03-new-session")
    tap("创建")
    sees("说点什么开始吧", 30); shot("04-session-empty")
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
}
