#if BENCH
import AppKit
import ProsperoKit

/// Drives the tools from inside and draws them to files, for a Mac whose screen
/// is locked. PROSPERO_TOOLS_BENCH is a folder for the pictures.
@MainActor enum ToolsBench {
  static func run(_ app: AppModel, _ out: String) async {
    func until(_ what: String, _ test: () -> Bool) async { for _ in 0..<200 { if test() { return }; try? await Task.sleep(for: .milliseconds(50)) }; print("FAIL", what); exit(1) }
    let window = app.windows[0], model = window.model
    await until("sessions") { !app.store.sessions.isEmpty }
    model.open(app.store.sessions.values.min { $0.title < $1.title }!.id)
    func all<T: NSView>(_ kind: T.Type, in view: NSView? = nil) -> [T] { let view = view ?? window.window!.contentView!; return (view as? T).map { [$0] } ?? [] + view.subviews.filter { !$0.isHidden }.flatMap { all(kind, in: $0) } }
    func shot(_ name: String) async {
      try? await Task.sleep(for: .milliseconds(350))
      let view = window.window!.contentView!
      view.layoutSubtreeIfNeeded()
      let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
      view.cacheDisplay(in: view.bounds, to: image)
      try? image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/\(name).png"))
    }
    func rows() -> [String] { all(RowView.self).compactMap { $0.accessibilityLabel() } }
    func ok(_ name: String) { print("ok  ", name) }
    let tools = model.tools!, root = URL(fileURLWithPath: tools.root), login = root.appendingPathComponent("src/auth/login.ts"), before = try! Data(contentsOf: login)
    model.toggleTools()
    await until("tree") { rows().contains("README.md") }
    tools.setFolder("src", open: true); tools.setFolder("src/auth", open: true)
    await until("folder") { rows().contains("login.ts") }
    await shot("files")
    tools.open("src/auth/login.ts")
    await until("editor") { all(CodeView.self).first?.text.string.contains("findUser") == true }
    await shot("editor")
    let doc = tools.selected!, code = all(CodeView.self)[0]
    code.text.setSelectedRange(NSRange(location: 0, length: 0)); code.text.insertText("// 1\n", replacementRange: NSRange(location: 0, length: 0))
    await until("dirty") { doc.dirty }
    guard await doc.save(), try! Data(contentsOf: login) == Data("// 1\n".utf8) + before, !doc.dirty else { print("FAIL save"); exit(1) }
    doc.undo.undo(); await until("undo") { doc.dirty }
    try! (Data("// disk\n".utf8) + before).write(to: login)
    let saved = await doc.save(); if saved || !doc.changedOnDisk { print("FAIL conflict"); exit(1) }
    await shot("conflict")
    doc.keepMine(); await until("kept") { !doc.changedOnDisk }
    guard await doc.save(), try! Data(contentsOf: login) == before else { print("FAIL keep mine"); exit(1) }
    ok("edit, save, undo, conflict")
    try! (Data("// two\n".utf8) + before).write(to: login); tools.refresh(); await until("follows the disk") { doc.text.hasPrefix("// two") }
    try! before.write(to: login); tools.refresh(); await until("and back") { !doc.text.hasPrefix("// two") }
    code.text.undoManager?.undo(); if doc.text.data(using: .utf8) != before { print("FAIL undo after reading again"); exit(1) }
    ok("clean files follow the disk")
    // Typing, and reading the file again, while it is being saved.
    for turn in 0..<20 {
      code.text.insertText("a", replacementRange: NSRange(location: 0, length: 0))
      let sent = doc.text, read = Task { await doc.load() }
      if turn % 2 == 0 { await Task.yield() }
      let write = Task { await doc.save() }
      while !doc.saving, doc.dirty { await Task.yield() }
      code.text.insertText("b", replacementRange: NSRange(location: 0, length: 0))
      _ = await write.value; await read.value
      guard doc.text == "b" + sent, doc.dirty, !doc.changedOnDisk, try! String(contentsOf: login, encoding: .utf8) == sent else { print("FAIL typing while saving", turn, doc.dirty, doc.changedOnDisk, doc.text.prefix(30)); exit(1) }
      let again = Task { await doc.load() }; let all = doc.text
      guard await doc.save() else { print("FAIL second save", turn); exit(1) }
      await again.value
      guard doc.text == all, !doc.dirty, !doc.changedOnDisk else { print("FAIL an old reading replaced the text", turn); exit(1) }
    }
    try! before.write(to: login); tools.refresh(); await until("restored") { doc.text.data(using: .utf8) == before }
    ok("typing and reading while saving")
    tools.open("crlf.txt"); await until("crlf") { tools.selected?.isText == true && all(CodeView.self).first?.text.string.hasPrefix("a") == true }
    let ends = all(CodeView.self)[0].text; ends.setSelectedRange(NSRange(location: 1, length: 0)); ends.insertNewline(nil)
    guard await tools.selected!.save(), try! Data(contentsOf: root.appendingPathComponent("crlf.txt")) == Data("a\r\n\r\nb\r\n".utf8) else { print("FAIL crlf"); exit(1) }
    ends.selectAll(nil); ends.insertTab(nil); ends.insertBacktab(nil); await until("indent and back") { ends.string == "a\r\n\r\nb\r\n" }
    ok("line ends and indenting")
    for (name, kind) in [("gbk.txt", "foreign"), ("data.bin", "binary"), ("dot.png", "image")] { tools.open(name); await until(name) { "\(tools.selected!.body)".hasPrefix(kind) } }
    tools.open("README.md"); await until("markdown") { !all(MarkdownPage.self).isEmpty }; await shot("markdown")
    model.showTool(.search); tools.query.text = "value777"; await until("search") { tools.found?.matches.count == 1 && !tools.searching }; await shot("search")
    tools.open("src/long.ts", line: 777); await until("line") { tools.selected?.cursor.line == 777 }; await shot("result")
    let seen = all(CodeView.self)[0], place = seen.scroll.contentView.bounds; if !(place.minY...place.maxY).contains(776.0 * 20 + 10) { print("FAIL line 777 is not on screen", place); exit(1) }
    ok("kinds of files, search, lines")
    model.showTool(.git); await until("git") { rows().contains("login.ts, src/auth, M") }
    tools.open("src/auth/login.ts", staged: false); await until("one column when narrow") { all(CodeView.self).count == 1 && all(CodeView.self)[0].text.string.contains("find(name)") }; await shot("diff-unified")
    window.window!.setContentSize(NSSize(width: 1800, height: 800)); model.widened(true); await until("two columns") { all(CodeView.self).count == 2 }; await shot("diff")
    tools.open("src/session.ts"); await shot("wide"); model.widened(false); window.window!.setContentSize(NSSize(width: 1380, height: 800))
    tools.open("new-name.ts", staged: true); await shot("diff-rename")
    tools.stage(tools.status!.changes, undo: false); await until("stage all") { tools.status?.changes.isEmpty == true && !tools.gitBusy }
    tools.stage(tools.status!.staged, undo: true); await until("unstage all") { tools.status?.staged.isEmpty == true && !tools.gitBusy }
    tools.stage(tools.status!.changes, undo: false); await until("stage again") { tools.status?.changes.isEmpty == true && !tools.gitBusy }
    tools.message = "Save the session first"; tools.commit(); await until("commit") { tools.history.first?.subject == "Save the session first" && tools.message.isEmpty }; await shot("git")
    ok("git")
    do {
      try await tools.create("docs", folder: true); try await tools.create("docs/a.md", folder: false); await until("new file") { tools.selected?.path == "docs/a.md" }
      try await tools.rename("docs", to: "notes"); if tools.documents.contains(where: { $0.path == "docs/a.md" }) { print("FAIL rename keeps the tab"); exit(1) }
      try await tools.trash("notes")
      do { try await tools.create("README.md", folder: false); print("FAIL overwrote"); exit(1) } catch {}
    } catch { print("FAIL files", error); exit(1) }
    model.showTool(.files); await shot("after")
    ok("create, rename, trash")
    window.window!.setContentSize(NSSize(width: 700, height: 500)); tools.open("README.md"); await shot("narrow")
    print("passed"); exit(0)
  }
}
#endif
