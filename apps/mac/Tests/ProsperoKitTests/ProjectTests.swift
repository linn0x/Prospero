import Foundation
import Testing
@testable import ProsperoKit

private func file(_ name: String, _ kind: String = "file") -> ProjectFile { ProjectFile(name: name, kind: kind) }

@Test func treeShowsOpenFoldersAndFiltersFilesOnly() {
  var tree = FileTree()
  #expect(tree.rows() == [.loading(depth: 0)])
  tree.folders[""] = .loaded([file("src", "dir"), file("a.txt")])
  tree.set("src", open: true)
  tree.folders["src"] = .loaded([file("lib", "dir"), file("Main.swift")])
  #expect(tree.rows().compactMap(\.path) == ["src", "src/lib", "src/Main.swift", "a.txt"])
  #expect(tree.rows(filter: "main").compactMap(\.path) == ["src", "src/lib", "src/Main.swift"])
  tree.set("src/lib", open: true)
  #expect(tree.shown == ["", "src", "src/lib"])
  // Closing a folder keeps what was open inside, without reading it again.
  tree.set("src", open: false)
  #expect(tree.shown == [""])
  tree.forget("src")
  #expect(tree.open.isEmpty && tree.folders.keys.sorted() == [""])
  tree.reveal("x/y/z.txt")
  #expect(tree.open == ["x", "x/y"])
  tree.folders[""] = .loaded([])
  #expect(tree.rows() == [.empty(depth: 0)])
}

@Test func quickOpenRanksNamesFirst() {
  let files = ["docs/main/readme.md", "src/domain.ts", "src/main.ts", "z/main.ts"]
  #expect(FileTree.find("main", in: files) == ["z/main.ts", "src/main.ts", "src/domain.ts", "docs/main/readme.md"])
  #expect(FileTree.find("src main", in: files) == ["src/main.ts", "src/domain.ts"])
  #expect(FileTree.find(" ", in: files, limit: 2).count == 2)
}

@Test func gitGroupsAndBatches() {
  let both = GitFile(path: "a", index: "M", worktree: "M"), new = GitFile(path: "b", index: "?", worktree: "?", untracked: true)
  let moved = GitFile(path: "d", originalPath: "c", index: "R", worktree: " ")
  let status = GitStatus(branch: "main", files: [both, new, moved])
  #expect(status.staged.map(\.path) == ["a", "d"])
  #expect(status.changes.map(\.path) == ["a", "b"])
  #expect(GitStatus.batches([both, moved, new], limit: 2) == [["a"], ["d", "c"], ["b"]])
  #expect(GitStatus.batches([]).isEmpty)
}

@Test func phoneHasSeparateGitActionsForEachSide() throws {
  let status = try JSONDecoder().decode(GitState.self, from: Data("""
    {"branch":"main","ahead":0,"behind":0,"files":[
      {"path":"both","index":"M","worktree":"M","untracked":false},
      {"path":"staged","index":"M","worktree":" ","untracked":false},
      {"path":"fresh","index":"?","worktree":"?","untracked":true},
      {"path":"moved","originalPath":"old","index":"R","worktree":"M","untracked":false},
      {"path":"conflict","index":"U","worktree":"U","untracked":false}
    ]}
    """.utf8))
  let changes = status.changes
  #expect(Set(changes.map(\.id)).count == changes.count)
  #expect(changes.filter(\.staged).map(\.id.path) == ["both", "staged", "moved", "conflict"])
  #expect(changes.filter { !$0.staged }.map(\.id.path) == ["both", "fresh", "moved", "conflict"])
  #expect(changes.filter(\.canDiscard).map(\.id.path) == ["both", "moved"])
  #expect(changes.filter { $0.id.path == "moved" }.map(\.paths) == [["moved", "old"], ["moved"]])
}

@Test func patchFollowsTheCountsAndPairsLines() {
  let patch = Patch("""
    diff --git a/q.sql b/q.sql
    index 1..2 100644
    --- a/q.sql
    +++ b/q.sql
    @@ -1,4 +1,4 @@ create
     one
    --- two
    -three
    +++ 2
    +3
     four
    @@ -9 +9 @@
    -old
    \\ No newline at end of file
    +new
    \\ No newline at end of file

    """)
  #expect(patch.hunks.count == 2 && patch.raw == nil)
  #expect(patch.hunks[0].lines.map(\.text) == ["one", "-- two", "three", "++ 2", "3", "four"])
  #expect(patch.hunks[0].lines.last?.old == 4 && patch.hunks[0].lines.last?.new == 4)
  #expect(patch.added == 3 && patch.removed == 3)
  #expect(!patch.hunks[1].lines.contains { !$0.unended })
  let pairs = Patch.pairs(patch.hunks[0])
  #expect(pairs.count == 4 && pairs[1].old?.text == "-- two" && pairs[1].new?.text == "++ 2")
  let uneven = Patch("@@ -1,2 +1,1 @@\n-a\n-b\n+c")
  #expect(Patch.pairs(uneven.hunks[0]).map { $0.new?.text } == ["c", nil])
}

@Test func patchesWithoutTwoSides() {
  #expect(Patch("diff --git a/x b/x\nBinary files a/x and b/x differ\n").binary)
  #expect(Patch("diff --cc x\n@@@ -1,1 -1,1 +1,2 @@@\n++a").raw != nil)
  #expect(Patch("similarity index 100%\nrename from a\nrename to b\n").raw?.contains("rename to b") == true)
  let none = Patch("")
  #expect(none.hunks.isEmpty && none.raw == nil && !none.binary)
  let cut = Patch("@@ -1,3 +1,3 @@\n a\n-b\n", truncated: true)
  #expect(cut.hunks[0].lines.count == 2)
}

@Test func differenceWithinALine() throws {
  let part = try #require(Patch.difference("let a = 1", "let abc = 1"))
  #expect(part.old == NSRange(location: 5, length: 0) && part.new == NSRange(location: 5, length: 2))
  #expect(Patch.difference("alpha", "zzz") == nil)
  let face = try #require(Patch.difference("say 😀 now", "say 😁 now"))
  #expect(face.old == NSRange(location: 4, length: 2))
}

@Test func textComesBackByteForByte() throws {
  for bytes in ["a\r\nb\r\n", "a\nb", "", "\u{FEFF}hello\n", "é e\u{301} 你好 😀\r\n"] {
    let data = Data(bytes.utf8), (text, coding) = try #require(TextCoding.decode(data))
    #expect(coding.encode(text) == data)
    // As it is after a visit to AppKit's storage.
    #expect(coding.encode(NSMutableString(string: text) as String) == data)
  }
  #expect(TextCoding.decode(Data("a\r\nb".utf8))?.coding.lineEnd == "\r\n")
  #expect(TextCoding.decode(Data([0xC4, 0xE3, 0xBA, 0xC3])) == nil)
  #expect(TextCoding.indent(of: "a\n    b\n    c\n        d\n") == "    ")
  #expect(TextCoding.indent(of: "a\n\tb\n") == "\t")
  #expect(TextCoding.indent(of: "a\nb") == "  ")
}

@Test func trashStaysInsideTheProject() throws {
  let base = FileManager.default.temporaryDirectory.appendingPathComponent("prospero-\(UUID())").resolvingSymlinksInPath()
  let root = base.appendingPathComponent("p"), bin = base.appendingPathComponent("bin"), out = base.appendingPathComponent("out.txt")
  defer { try? FileManager.default.removeItem(at: base) }
  for folder in [root.appendingPathComponent("d"), root.appendingPathComponent(".git"), bin] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
  try Data("x".utf8).write(to: out)
  try Data("x".utf8).write(to: root.appendingPathComponent("d/a.txt"))
  try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: out)
  try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("up"), withDestinationURL: base)
  for path in ["", "..", "../out.txt", ".git", "d/../../out.txt", "link", "up/out.txt", "none.txt"] { #expect(throws: (any Error).self, "\(path)") { try ProjectPath.trash(path, in: root.path, to: bin) } }
  try ProjectPath.trash("d/a.txt", in: root.path, to: bin)
  #expect(FileManager.default.fileExists(atPath: bin.appendingPathComponent("a.txt").path) && FileManager.default.fileExists(atPath: out.path))
}

@Test func dockRules() {
  var dock = ToolsDock()
  dock.show(.search); dock.close(.search)
  #expect(dock.active == .files && dock.tools == [.files, .git])
  dock.close(.files); dock.close(.git)
  #expect(dock.active == nil && dock.tools.isEmpty)
  dock.show(.git)
  #expect(dock.active == .git && dock.visible)
  dock.show(.files); dock.move(.files, to: 0)
  #expect(dock.tools == [.files, .git] && dock.active == .files)
  dock.move(.files, to: 2); dock.move(.search, to: 0)
  #expect(dock.tools == [.files, .git])
  #expect(ToolsDock.width(0, in: 1200) == (560, false))
  #expect(ToolsDock.width(900, in: 1000) == (572, false))
  #expect(ToolsDock.width(0, in: 700) == (660, true))
}

@Test func linksNameLines() {
  #expect(ChatLink.line("src/a.swift:12") == 12 && ChatLink.line("src/a.swift:12:4") == 12 && ChatLink.line("a.swift#L7") == 7 && ChatLink.line("a.swift") == nil)
}

@Test func aPatchOfManyFilesIsSplitIntoPartsThatGitTakesBack() {
  let text = """
    diff --git a/src/login.ts b/src/login.ts
    index 1111111..2222222 100644
    --- a/src/login.ts
    +++ b/src/login.ts
    @@ -1,3 +1,3 @@
    -one
    +1
     two
     three
    @@ -18,3 +18,3 @@ function login() {
     eighteen
     nineteen
    -twenty
    +20
    \\ No newline at end of file
    diff --git a/my notes.txt b/my notes.txt
    new file mode 100644
    index 0000000..3333333
    --- /dev/null
    +++ b/my notes.txt\t
    @@ -0,0 +1 @@
    +diff --git a/x b/x
    diff --git a/old name.ts b/new name.ts
    similarity index 100%
    rename from old name.ts
    rename to new name.ts
    diff --git a/dot.png b/dot.png
    index 4444444..5555555 100644
    Binary files a/dot.png and b/dot.png differ
    diff --git a/gone.txt b/gone.txt
    deleted file mode 100644
    index 6666666..0000000
    --- a/gone.txt
    +++ /dev/null
    @@ -1 +0,0 @@
    -bye
    diff --git "a/we\\"ird\\344\\270\\255.txt" "b/we\\"ird\\344\\270\\255.txt"
    index 7777777..8888888 100644
    --- "a/we\\"ird\\344\\270\\255.txt"
    +++ "b/we\\"ird\\344\\270\\255.txt"
    @@ -1 +1 @@
    -a\r
    +b\r

    """
  let files = FilePatch.split(text)
  #expect(files.map(\.path) == ["src/login.ts", "my notes.txt", "new name.ts", "dot.png", "gone.txt", "we\"ird中.txt"])
  #expect(files.map(\.parts.count) == [2, 1, 0, 0, 1, 1])
  #expect(files[0].patch.added == 2 && files[0].patch.removed == 2 && files[0].patch.hunks[1].lines.last?.unended == true)
  #expect(files[0].only(1) == """
    diff --git a/src/login.ts b/src/login.ts
    index 1111111..2222222 100644
    --- a/src/login.ts
    +++ b/src/login.ts
    @@ -18,3 +18,3 @@ function login() {
     eighteen
     nineteen
    -twenty
    +20
    \\ No newline at end of file

    """)
  // Every byte comes back: git is given what it wrote.
  #expect(files.map(\.whole).joined() == text)
  #expect(files[1].isNew && files[1].patch.hunks[0].lines.map(\.text) == ["diff --git a/x b/x"])
  #expect(files[2].from == "old name.ts" && files[2].patch.raw != nil)
  #expect(files[3].patch.binary && files[4].isDeleted && !files[4].isNew)
  #expect(files[5].parts[0] == "@@ -1 +1 @@\n-a\r\n+b\r\n")
  #expect(FilePatch.split("").isEmpty && FilePatch.split("warning: something\n").isEmpty)
}
