import XCTest
@testable import ProsperoKit

final class ChatTests: XCTestCase {
  private var next: Int64 = 0
  private func record(_ id: String, _ body: TimelineRecord.Body, _ text: String = "") -> TimelineRecord { next += 1; return .init(id: id, position: next, body: body, preview: text) }
  private func user(_ id: String) -> TimelineRecord { record(id, .message(user: true, final: false, attachments: []), id) }
  private func said(_ id: String, final: Bool = false) -> TimelineRecord { record(id, .message(user: false, final: final, attachments: []), id) }
  private func end(_ finish: String = "end", _ diffs: [FileDiff]? = nil) -> TimelineRecord { record("end\(next)", .turnEnd(finish: finish, diffs: diffs)) }

  func testTurnKeepsItsNameAndFoldsWhatIsDone() {
    let items = [user("first"), said("progress"), record("r", .reasoning), user("also"), said("answer", final: true)]
    let running = Turn.group(items)
    XCTAssertEqual(running.count, 1)
    XCTAssertEqual(running[0].users.map(\.id), ["first", "also"])
    XCTAssertFalse(running[0].completed)
    let turns = Turn.group(items + [end(), user("next")])
    XCTAssertEqual(turns.map(\.id), ["first", "next"])
    XCTAssertEqual(turns[0].final?.id, "answer")
    XCTAssertEqual(turns[0].activity.map(\.id), ["progress", "r"])
    XCTAssertEqual(turns[0].outcomes.map(\.id), ["answer"])
  }

  func testOpenRequestsAndFailuresStayVisible() {
    let turn = Turn.group([record("done", .permission(request: "a", tool: "Bash", resolved: true)), record("open", .permission(request: "b", tool: "Bash", resolved: false)),
      record("q", .question(request: "c", questions: [], resolved: false)), record("bad", .tool(name: "Bash", state: .failed, summary: "", diff: nil)), record("e", .error, "boom"), end("failed")])[0]
    XCTAssertEqual(turn.activity.map(\.id), ["done"])
    XCTAssertEqual(turn.outcomes.map(\.id), ["open", "q", "bad", "e"])
    XCTAssertEqual(turn.finish, "failed")
    XCTAssertNil(turn.final)
  }

  func testChangesOfATurn() {
    let ok = FileDiff(path: "a", patch: "+a", additions: 1, deletions: 0), bad = FileDiff(path: "b", patch: "+b", additions: 1, deletions: 0)
    let tools = [record("1", .tool(name: "Edit", state: .success, summary: "", diff: ok)), record("2", .tool(name: "Edit", state: .failed, summary: "", diff: bad))]
    XCTAssertEqual(Turn.group(tools)[0].diffs, [ok])
    XCTAssertEqual(Turn.group(tools + [end()])[0].diffs, [ok])
    XCTAssertEqual(Turn.group(tools + [end("end", [])])[0].diffs, [], "none is an answer")
  }

  func testUnmarkedAnswerIsTheLastTextOnceDone() {
    let items = [user("u"), said("a"), said("b")]
    XCTAssertNil(Turn.group(items)[0].final)
    XCTAssertEqual(Turn.group(items + [end()])[0].final?.id, "b")
  }

  func testDecodesRecordsAndUnknownKinds() throws {
    let json = #"{"items":[{"id":"a","turnId":"t","position":1,"revision":2,"body":{"kind":"tool","name":"Bash","state":"success","summary":"ls","diff":null},"preview":"x","bytes":1,"generation":1,"truncated":false},{"id":"b","turnId":"t","position":2,"revision":1,"body":{"kind":"later"},"preview":"","bytes":0,"generation":1,"truncated":false}],"older":null,"newer":null,"latestPosition":2,"revision":9}"#
    let page = try JSONDecoder().decode(TimelinePage.self, from: Data(json.utf8))
    XCTAssertEqual(page.items[0].body, .tool(name: "Bash", state: .success, summary: "ls", diff: nil))
    XCTAssertEqual(page.items[1].body, .unknown("later"))
  }

  @MainActor func testMergeTakesOnlyNewerVersions() {
    let store = TimelineStore("s") { nil }
    var a = user("a")
    store.merge([a, said("b")])
    a.revision = 3; a.preview = "new"
    store.merge([a])
    a.revision = 2; a.preview = "old"
    store.merge([a])
    XCTAssertEqual(store.records.map(\.preview), ["new", "b"])
  }

  @MainActor func testTextAheadOfTheStoreIsShownAndNeverGetsShorter() {
    let store = TimelineStore("s") { nil }
    func stored(_ text: String, revision: Int64, generation: Int64 = 1) -> TimelineRecord {
      TimelineRecord(id: "a", position: 2, revision: revision, body: .message(user: false, final: true, attachments: []), preview: text, generation: generation)
    }
    func live(_ offset: Int, _ text: String) { store.arrived(.init(id: "a", offset: offset, text: text)) }
    var changes = 0
    store.onChange = { changes += 1 }
    // Text for an entry that is not there yet waits for it.
    live(6, "，世界")
    XCTAssertEqual(changes, 0)
    store.merge([user("u"), stored("你好", revision: 1)])
    XCTAssertEqual(store.text(store.records[1]), "你好，世界")
    // More joins it; what is already there is not added twice.
    let before = store.turns
    live(15, "！")
    // The entry is another one for it, so that whoever shows it draws it again.
    XCTAssertNotEqual(store.turns, before)
    live(12, "界！?")
    XCTAssertEqual(store.text(store.records[1]), "你好，世界！?")
    XCTAssertEqual(changes, 3)
    // The store catches up to the middle of it: nothing is lost and nothing doubled.
    store.merge([stored("你好，世", revision: 2)])
    XCTAssertEqual(store.text(store.records[1]), "你好，世界！?")
    // Some is missing before what comes next. The text stays until the store has it.
    live(42, "later")
    XCTAssertEqual(store.text(store.records[1]), "你好，世界！?")
    store.merge([stored("你好，世界！? and more, up to here: ", revision: 3)])
    XCTAssertEqual(store.text(store.records[1]), "你好，世界！? and more, up to here: ")
    live(42, "later")
    XCTAssertEqual(store.text(store.records[1]), "你好，世界！? and more, up to here: later")
    // A rewritten text starts over.
    store.merge([stored("Other", revision: 4, generation: 2)])
    XCTAssertEqual(store.text(store.records[1]), "Other")
    // What the store never got is gone when the turn is over.
    live(5, ", never kept")
    XCTAssertEqual(store.text(store.records[1]), "Other, never kept")
    store.merge([TimelineRecord(id: "end", position: 3, body: .turnEnd(finish: "failed", diffs: nil))])
    XCTAssertEqual(store.text(store.records[1]), "Other")
    XCTAssertEqual(store.records[1].ahead, 0)
  }

  /// The store has a short text without the white space at its end, and counts its bytes with it.
  @MainActor func testTextAheadOfAShortTextKeepsItsWhiteSpace() {
    let store = TimelineStore("s") { nil }
    func stored(_ text: String, bytes: Int64, revision: Int64) -> TimelineRecord {
      TimelineRecord(id: "a", position: 2, revision: revision, body: .message(user: false, final: true, attachments: []), preview: text, bytes: bytes)
    }
    func live(_ offset: Int, _ text: String) { store.arrived(.init(id: "a", offset: offset, text: text)) }
    var shown = ""
    func grows(to expected: String, line: UInt = #line) {
      let text = store.text(store.records[1])
      XCTAssertEqual(text, expected, line: line)
      XCTAssert(text.hasPrefix(shown), "it got shorter", line: line)
      shown = text
    }
    store.merge([user("u"), stored("One.", bytes: 4, revision: 1)])
    // White space at the end is not shown before something follows it.
    live(4, "\n")
    grows(to: "One.")
    live(4, "\n\nTwo.\n")
    grows(to: "One.\n\nTwo.")
    // The store catches up to where the text ends in white space, and has it without.
    store.merge([stored("One.\n\nTwo.", bytes: 11, revision: 2)])
    grows(to: "One.\n\nTwo.")
    // What follows brings that white space along, so it is not lost in between.
    live(10, "\n\nThree")
    grows(to: "One.\n\nTwo.\n\nThree")
    store.merge([stored("One.\n\nTwo.", bytes: 12, revision: 3)])
    grows(to: "One.\n\nTwo.\n\nThree")
    live(17, " and four ")
    grows(to: "One.\n\nTwo.\n\nThree and four")
    store.merge([stored("One.\n\nTwo.\n\nThree and four", bytes: 27, revision: 4)])
    grows(to: "One.\n\nTwo.\n\nThree and four")
  }

  func testBlocks() {
    let text = """
    # Title ##
    One line
    next line

    ```swift title
    let a = 1

    }
    ```
    1. first
    2. second
       more
       - inner
    - [x] done

    | A | B |
    |:--|--:|
    | `a|b` | 2 |
    | only |

    > quoted
    still
    ***
    end
    """
    XCTAssertEqual(Markdown(text).blocks, [
      .heading(1, "Title"), .paragraph("One line\nnext line"), .code(language: "swift", text: "let a = 1\n\n}", closed: true),
      .list([.init(depth: 0, marker: "1.", checked: nil, text: "first"), .init(depth: 0, marker: "2.", checked: nil, text: "second\nmore"),
        .init(depth: 1, marker: "•", checked: nil, text: "inner"), .init(depth: 0, marker: "•", checked: true, text: "done")]),
      .table(header: ["A", "B"], align: [.left, .right], rows: [["`a|b`", "2"], ["only", ""]]),
      .quote([.paragraph("quoted\nstill")]), .rule, .paragraph("end"),
    ])
  }

  /// Text that arrives in pieces ends as the same blocks as text read at once.
  func testStreamedTextEqualsWholeText() {
    let text = "## 标题\n\n段落 one\ntwo\n\n- a\n\n- b\n  ```sh\n  ls\n  ```\n- c\n\n\n1. x\n\ntext\n---\n| a | b |\n|---|---|\n| 1 | 2 |\n\n> q\n\n~~~\ncode\n~~~\n\nend 😀 done"
    for size in [1, 2, 3, 7, 20] {
      var streamed = Markdown(), at = text.startIndex
      while at < text.endIndex { at = text.index(at, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex; streamed.update(String(text[..<at])) }
      XCTAssertEqual(streamed.blocks, Markdown(text).blocks, "in steps of \(size)")
    }
    var changed = Markdown("one\n\ntwo")
    changed.update("other")
    XCTAssertEqual(changed.blocks, [.paragraph("other")])
  }

  func testFormulas() {
    func found(_ text: String) -> [String] { MarkdownText.formulas(text).formulas.map(\.latex) }
    XCTAssertEqual(found("a $x^2$ b \\(y\\) c $$z$$ d \\[ w \\]"), ["x^2", "y", "z", "w"])
    XCTAssertEqual(MarkdownText.formulas("a $x$ b").text, "a \(MarkdownText.mark) b")
    for none in ["it is $5 or $6", "from $5 to $10 each", "`$x$` and ``a ` $y$``", "$HOME/bin:$PATH", "\\$x\\$", "$ x $", "one $", "$$", "`open $x"] { XCTAssertEqual(found(none), [], none); XCTAssertEqual(MarkdownText.formulas(none).text, none) }
    XCTAssertEqual(found("$2x + 1 = 3$"), ["2x + 1 = 3"])
    XCTAssertEqual(found("an open ` tick, $x$"), ["x"])
  }

  func testMathAndNotesAndTags() {
    XCTAssertEqual(Markdown("a\n$$\nx\n\ny\n$$\nb").blocks, [.paragraph("a"), .math("x\n\ny"), .paragraph("b")])
    XCTAssertEqual(Markdown("\\[ x \\]").blocks, [.math("x")])
    XCTAssertEqual(Markdown("$$x$$ is it").blocks, [.paragraph("$$x$$ is it")])
    XCTAssertEqual(Markdown("see[^1]\n\n[^1]: note\nmore\n[^b]: two").blocks, [.paragraph("see[^1]"), .footnote("1", "note\nmore"), .footnote("b", "two")])
    XCTAssertEqual(Markdown("<!-- hidden -->\n\n<div>\n\ntext\n\n</div>").blocks, [.paragraph("text")])
    XCTAssertEqual(Markdown("<T>").blocks, [.paragraph("<T>")])
    let text = "a $x$\n\n$$\nx\n\ny\n$$\n\n[^1]: note\n\n<p>\n\nend"
    for size in [1, 2, 3, 7] {
      var streamed = Markdown(), at = text.startIndex
      while at < text.endIndex { at = text.index(at, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex; streamed.update(String(text[..<at])) }
      XCTAssertEqual(streamed.blocks, Markdown(text).blocks, "in steps of \(size)")
    }
  }

  func testEmojiNames() {
    XCTAssertEqual(MarkdownText.emoji(":rocket: :+1: :snake: 10:30:45 :no_such_name: a::b"), "🚀 👍 🐍 10:30:45 :no_such_name: a::b")
  }

  func testFilesOfAnAnswer() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["a.ts", "b.png", "src/c d.md"] { try Data().write(to: root.appendingPathComponent(name)) }
    XCTAssertEqual(MarkdownText.files("[a](a.ts:3) ![b](b.png) [again](./a.ts) [c][r] [no](gone.ts) [out](../../etc/hosts) [dir](src) [web](https://a.b/a.ts) `[x](b.png)`\n\n[r]: src/c%20d.md", in: root.path), ["a.ts", "b.png", "src/c d.md"])
  }

  func testFailuresAreNewsOnce() throws {
    func session(_ status: String) throws -> Session { try JSONDecoder().decode(Session.self, from: Data(#"{"id":"a","title":"t","status":"\#(status)","agent":"claude","workspace":"/","kind":"structured","lifecycle":"active","createdAt":1,"updatedAt":1,"revision":1}"#.utf8)) }
    var tracker = AttentionTracker()
    XCTAssertEqual(tracker.update([try session("failed")]).began.count, 0, "failed before the app started")
    XCTAssertEqual(tracker.update([try session("idle")]).began.count, 0)
    XCTAssertEqual(tracker.update([try session("failed")]).began.count, 1)
    XCTAssertEqual(tracker.update([try session("failed")]).began.count, 0)
  }

  func testLinks() throws {
    XCTAssertNotNil(ChatLink.url("https://example.com/a"))
    for bad in ["javascript:alert(1)", "file:///etc/passwd", "x-apple.systempreferences:", "src/a.ts"] { XCTAssertNil(ChatLink.url(bad), bad) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data().write(to: root.appendingPathComponent("a.ts"))
    XCTAssertEqual(ChatLink.file("a.ts:12", in: root.path)?.lastPathComponent, "a.ts")
    XCTAssertNil(ChatLink.file("../../etc/passwd", in: root.path))
    XCTAssertNil(ChatLink.file("%2e%2e/%2e%2e/%2e%2e/%2e%2e/etc/hosts", in: root.path))
  }

  func testCodeColours() {
    let code = #"let a = f("x") // b"#
    let kinds = CodeColor.scan(code, language: "swift").map { ((code as NSString).substring(with: $0.0), $0.1) }
    XCTAssertEqual(kinds.map(\.0), ["let", "f", "\"x\"", "// b"])
    XCTAssertTrue(CodeColor.scan("it's fine", language: "text").isEmpty)
  }
}
