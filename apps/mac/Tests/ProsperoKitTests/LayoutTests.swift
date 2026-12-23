import XCTest
@testable import ProsperoKit

final class LayoutTests: XCTestCase {
  func testTabsAndSplits() {
    var layout = WindowLayout()
    for id in ["a", "b", "c"] { layout.open(id, in: "/w") }
    layout.open("a", in: "/w")
    layout.split("c", at: .right)
    XCTAssertEqual(layout.group.tabs.map(\.tree.sessions), [["a", "c"], ["b"]], "a session moves into the split, it is not copied")
    XCTAssertEqual(layout.tab?.focused, "c")
    layout.focus(.left)
    XCTAssertEqual(layout.tab?.focused, "a")
    layout.close("a")
    XCTAssertEqual(layout.tab?.tree, .leaf("c"))
    XCTAssertEqual(layout.tab?.focused, "c")
    layout.step(-1)
    XCTAssertEqual(layout.tab?.focused, "b")
    layout.close("b")
    XCTAssertEqual(layout.tab?.focused, "c", "closing selects the left neighbour")
    layout.close("c")
    XCTAssertNil(layout.tab)
    layout.step(1)
    layout.split("x", at: .down)
    XCTAssertTrue(layout.sessions.isEmpty)
  }

  func testMergeKeepsLocalSplitsAndArchivedTabs() {
    var layout = WindowLayout()
    layout.open("a", in: "/w")
    layout.split("b", at: .down)
    layout.open("archived", in: "/w")
    layout.merge(workspace: "/w", open: ["b", "a", "phone"], known: ["a", "b"], adding: true)
    XCTAssertEqual(layout.group.tabs.map(\.tree.sessions), [["a", "b"], ["archived"], ["phone"]])
    layout.merge(workspace: "/w", open: ["b"], known: ["b", "a", "phone"], adding: true)
    XCTAssertEqual(layout.group.tabs.map(\.tree.sessions), [["b"], ["archived"]])
    layout.merge(workspace: "/other", open: ["z"], known: [], adding: false)
    XCTAssertFalse(layout.sessions.contains("z"))
    layout.merge(workspace: "/other", open: ["z"], known: [], adding: true)
    XCTAssertEqual(layout.workspace, "/w", "tabs opened elsewhere never change what this window shows")
  }

  func testPagesStayOnThisMacAndDoNotTakeFocus() {
    var layout = WindowLayout()
    layout.open("a", in: "/w")
    layout.open("b", in: "/w")
    let one = WindowLayout.newPage(), two = WindowLayout.newPage()
    layout.add(one, beside: "a", in: "/w")
    layout.add(two, beside: "a", in: "/w")
    XCTAssertEqual(layout.group.tabs.map(\.tree.sessions), [["a", one], [two], ["b"]])
    XCTAssertEqual(layout.tab?.focused, "b")
    layout.merge(workspace: "/w", open: [], known: ["a", "b", one, two], adding: true)
    XCTAssertEqual(layout.group.tabs.map(\.tree.sessions), [[one], [two]])
  }

  func testLabels() throws {
    func label(_ title: String, _ agent: String = "codex") throws -> String {
      let json = #"{"id":"a","agent":"\#(agent)","kind":"pty","title":"\#(title)","workspace":"/x/Site","lifecycle":"active","status":"idle","createdAt":1,"updatedAt":2,"revision":3}"#
      return try JSONDecoder().decode(Session.self, from: Data(json.utf8)).label
    }
    XCTAssertEqual(try label("codex · Site"), "Codex")
    XCTAssertEqual(try label("Site"), "Codex")
    XCTAssertEqual(try label("Claude Code: fix login", "claude"), "fix login")
    XCTAssertEqual(try label("Rebuild the Site"), "Rebuild the Site")
    XCTAssertEqual(try label("pick colours", "pi"), "pick colours")
  }

  @MainActor func testPreferencesSurviveMissingFieldsAndDamage() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let folder = home.appendingPathComponent("desktop"), file = folder.appendingPathComponent("native.json")
    defer { try? FileManager.default.removeItem(at: home) }
    let first = Preferences(home: home)
    first.values.pinnedSessions = ["a"]
    var layout = WindowLayout(); layout.open("a", in: "/w")
    first.values.windows = [layout]
    first.save()
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    XCTAssertEqual(Preferences(home: home).values, first.values)
    try Data(#"{"sortByName":true}"#.utf8).write(to: file)
    XCTAssertTrue(Preferences(home: home).values.sortByName)
    XCTAssertEqual(Preferences(home: home).values.sidebarWidth, 240)
    try Data("oops".utf8).write(to: file)
    XCTAssertEqual(Preferences(home: home).values, .init())
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.contains("damaged") })
  }
}
