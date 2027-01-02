import CryptoKit
import Foundation

public struct ProjectFile: Decodable, Equatable, Sendable {
  /// "file", "dir" or "symlink".
  public var name, kind: String
  public init(name: String, kind: String) { self.name = name; self.kind = kind }
}

public struct FileContent: Sendable {
  public var data: Data
  public var size: Int
  public var truncated, binary: Bool
  public init(data: Data, size: Int, truncated: Bool, binary: Bool) { self.data = data; self.size = size; self.truncated = truncated; self.binary = binary }
  /// Saving sends it back, so a file changed by someone else is not overwritten.
  public var version: String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

public struct GitFile: Decodable, Equatable, Sendable {
  public var path: String
  public var originalPath: String?
  public var index, worktree: String
  public var untracked: Bool
  public init(path: String, originalPath: String? = nil, index: String, worktree: String, untracked: Bool = false) {
    self.path = path; self.originalPath = originalPath; self.index = index; self.worktree = worktree; self.untracked = untracked
  }
  /// A renamed file is two paths to git.
  public var paths: [String] { [path] + (originalPath.map { [$0] } ?? []) }
}
public struct GitStatus: Decodable, Equatable, Sendable {
  public var branch: String?
  public var ahead, behind: Int
  public var files: [GitFile]
  public init(branch: String?, ahead: Int = 0, behind: Int = 0, files: [GitFile]) { self.branch = branch; self.ahead = ahead; self.behind = behind; self.files = files }
  /// A partly staged file is in both.
  public var staged: [GitFile] { files.filter { !$0.untracked && $0.index != " " } }
  public var changes: [GitFile] { files.filter { $0.untracked || $0.worktree != " " } }
  /// The daemon takes 500 paths at a time; both names of a file stay together.
  public static func batches(_ files: [GitFile], limit: Int = 500) -> [[String]] {
    var out: [[String]] = []
    for file in files { if let last = out.last, last.count + file.paths.count <= limit { out[out.count - 1] += file.paths } else { out.append(file.paths) } }
    return out
  }
}
public struct GitCommit: Decodable, Equatable, Sendable { public var hash, subject, author, date: String }
public struct GitBranches: Decodable, Equatable, Sendable {
  public struct Branch: Decodable, Equatable, Sendable { public var name: String; public var upstream: String? }
  /// nil when no branch is checked out.
  public var current: String?
  public var branches: [Branch]
  /// The page of the repository, when it is on GitHub.
  public var web: String?
  /// The branch that this one left.
  public var base: String?
}
public struct GitReview: Equatable, Sendable {
  public var files: [FilePatch]
  public var truncated: Bool
  public var base: String?
  public init(files: [FilePatch] = [], truncated: Bool = false, base: String? = nil) { self.files = files; self.truncated = truncated; self.base = base }
}

/// The changes of one file in a patch of many, with each part as git wrote it,
/// so that a part can be given back to git alone.
public struct FilePatch: Equatable, Sendable {
  public var path: String
  /// The name before, when it was renamed.
  public var from: String?
  /// The lines before the first hunk.
  public var head: String
  /// Each hunk, from its title to its last line.
  public var parts: [String]
  public var patch: Patch
  public var isNew = false, isDeleted = false

  /// One hunk as a patch of its own.
  public func only(_ index: Int) -> String { head + parts[index] }
  public var whole: String { head + parts.joined() }

  public static func split(_ text: String) -> [FilePatch] {
    var files: [FilePatch] = [], head: [String] = [], parts: [[String]] = [], old = 0, new = 0
    func close() {
      guard let first = head.first, first.hasPrefix("diff --git ") else { head = []; parts = []; return }
      let lines = head.map { $0 + "\n" }.joined(), hunks = parts.map { $0.map { $0 + "\n" }.joined() }
      var file = FilePatch(path: "", head: lines, parts: hunks, patch: Patch(lines + hunks.joined()))
      var before: String?, after: String?
      for line in head.dropFirst() {
        if line.hasPrefix("--- ") { before = name(String(line.dropFirst(4)), "a/") }
        else if line.hasPrefix("+++ ") { after = name(String(line.dropFirst(4)), "b/") }
        else if line.hasPrefix("rename from ") { file.from = unquoted(String(line.dropFirst(12))) }
        else if line.hasPrefix("rename to ") { after = unquoted(String(line.dropFirst(10))) }
        else if line.hasPrefix("new file mode ") { file.isNew = true }
        else if line.hasPrefix("deleted file mode ") { file.isDeleted = true }
      }
      file.path = after ?? before ?? named(String(first.dropFirst(11)))
      head = []; parts = []
      if !file.path.isEmpty { files.append(file) }
    }
    // Git ends a line with "\n" alone; a "\r" before it belongs to the line.
    var lines = text.components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    for line in lines {
      if old > 0 || new > 0 {
        parts[parts.count - 1].append(line)
        switch line.first { case "+": new -= 1; case "-": old -= 1; case "\\": break; default: old -= 1; new -= 1 }
      } else if line.hasPrefix("diff --git ") { close(); head = [line] }
      else if line.hasPrefix("@@ "), let match = line.wholeMatch(of: /@@ -\d+(?:,(\d+))? \+\d+(?:,(\d+))? @@.*/.dotMatchesNewlines()) {
        old = match.1.flatMap { Int($0) } ?? 1; new = match.2.flatMap { Int($0) } ?? 1
        parts.append([line])
      } else if line.hasPrefix("\\"), !parts.isEmpty { parts[parts.count - 1].append(line) }
      else if parts.isEmpty { head.append(line) }
    }
    close()
    return files
  }
  /// The name after "--- " or "+++ ": nil for /dev/null.
  private static func name(_ text: String, _ side: String) -> String? {
    // Git puts a tab after a name with spaces in it.
    let text = unquoted(text.hasSuffix("\t") ? String(text.dropLast()) : text)
    return text == "/dev/null" ? nil : text.hasPrefix(side) ? String(text.dropFirst(2)) : text
  }
  /// The name in "a/x b/x", which is said twice where nothing else says it.
  private static func named(_ text: String) -> String {
    if text.hasPrefix("\"") { return text.components(separatedBy: "\" \"").last.map { unquoted("\"" + $0) }.map { $0.hasPrefix("b/") ? String($0.dropFirst(2)) : $0 } ?? "" }
    let units = Array(text.utf8), half = (units.count - 1) / 2
    if units.count % 2 == 1, units.count > 5, units[half] == 32, text.hasPrefix("a/") { return String(decoding: units[(half + 3)...], as: UTF8.self) }
    return text.range(of: " b/").map { String(text[$0.upperBound...]) } ?? ""
  }
  /// A name that git put in quotes, with its escapes undone.
  private static func unquoted(_ text: String) -> String {
    guard text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") else { return text }
    var bytes: [UInt8] = [], units = Array(text.utf8.dropFirst().dropLast())[...]
    while let unit = units.popFirst() {
      guard unit == 92, let next = units.popFirst() else { bytes.append(unit); continue }
      switch next {
      case 110: bytes.append(10); case 116: bytes.append(9); case 114: bytes.append(13)
      case 48...55:
        var value = Int(next - 48)
        for _ in 0..<2 { if let digit = units.first, (48...55).contains(digit) { value = value * 8 + Int(digit - 48); units.removeFirst() } }
        bytes.append(UInt8(truncatingIfNeeded: value))
      default: bytes.append(next)
      }
    }
    return String(decoding: bytes, as: UTF8.self)
  }
}

public struct SearchMatch: Decodable, Equatable, Sendable { public var path: String; public var line, column: Int; public var text: String }
public struct SearchResult: Decodable, Equatable, Sendable { public var matches: [SearchMatch]; public var scanned, skipped: Int; public var truncated: Bool }

/// The files of one project, with or without sessions.
public struct ProjectAccess: Sendable {
  private let client: DaemonClient
  private let base: String
  public init(_ client: DaemonClient, session: String) { self.client = client; base = "/v1/sessions/\(session)" }
  public init(_ client: DaemonClient, folder: String) {
    let name = Data(folder.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    self.init(client, session: "folder:" + name)
  }
  private struct Ignored: Decodable {}

  public func list(_ path: String) async throws -> [ProjectFile] {
    struct Listing: Decodable { var entries: [ProjectFile] }
    let listing: Listing = try await client.get(base + "/fs/list", ["path": path], timeout: 20)
    return listing.entries.filter { $0.name.lowercased() != ".git" }
  }
  /// At most the first megabyte.
  public func read(_ path: String) async throws -> FileContent {
    struct Content: Decodable { var contentB64: String; var size: Int; var truncated, binary: Bool }
    let content: Content = try await client.get(base + "/fs/read", ["path": path], timeout: 20)
    return FileContent(data: Data(base64Encoded: content.contentB64) ?? Data(), size: content.size, truncated: content.truncated, binary: content.binary)
  }
  public func files() async throws -> (paths: [String], truncated: Bool) {
    struct Names: Decodable { var items: [String]; var truncated: Bool }
    let names: Names = try await client.get(base + "/fs/files", timeout: 35)
    return (names.items, names.truncated)
  }
  private struct Write: Encodable { var path, contentB64: String; var createNew: Bool?; var expectedVersion: String? }
  public func create(_ path: String) async throws {
    let _: Ignored = try await client.post(base + "/fs/write", Write(path: path, contentB64: "", createNew: true))
  }
  public func save(_ path: String, _ data: Data, over version: String) async throws {
    let _: Ignored = try await client.post(base + "/fs/write", Write(path: path, contentB64: data.base64EncodedString(), expectedVersion: version), timeout: 20)
  }
  public func makeFolder(_ path: String) async throws { let _: Ignored = try await client.post(base + "/fs/mkdir", ["path": path]) }
  public func rename(_ path: String, to: String) async throws { let _: Ignored = try await client.post(base + "/fs/rename", ["path": path, "to": to]) }

  /// The daemon gives up after 12 seconds, not counting git's list of files.
  public func search(_ text: String, matchCase: Bool, wholeWord: Bool, in filter: String) async throws -> SearchResult {
    struct Request: Encodable { var query: String; var caseSensitive, wholeWord: Bool; var pathFilter: String }
    return try await client.post(base + "/search", Request(query: text, caseSensitive: matchCase, wholeWord: wholeWord, pathFilter: filter), timeout: 45)
  }

  // Git gets 30 seconds for each of its steps, and hooks may use them.
  public func status() async throws -> GitStatus { try await client.get(base + "/git/status", timeout: 60) }
  public func history() async throws -> [GitCommit] {
    struct History: Decodable { var entries: [GitCommit] }
    let history: History = try await client.get(base + "/git/history", timeout: 60)
    return history.entries
  }
  public func patch(_ path: String, staged: Bool) async throws -> Patch {
    struct Raw: Decodable { var patch: String; var truncated: Bool }
    let raw: Raw = try await client.get(base + "/git/patch", ["path": path, "staged": String(staged)], timeout: 60)
    return Patch(raw.patch, truncated: raw.truncated)
  }
  public func stage(_ files: [GitFile], undo: Bool) async throws {
    struct Request: Encodable { var paths: [String]; var unstage: Bool }
    for paths in GitStatus.batches(files) { let _: Ignored = try await client.post(base + "/git/stage", Request(paths: paths, unstage: undo), timeout: 60) }
  }
  public func commit(_ message: String) async throws { let _: Ignored = try await client.post(base + "/git/commit", ["message": message], timeout: 60) }
  /// Every change of one kind: "worktree", "staged" or "branch".
  public func review(_ scope: String) async throws -> GitReview {
    struct Raw: Decodable { var patch: String; var truncated: Bool; var base: String? }
    let raw: Raw = try await client.get(base + "/git/review", ["scope": scope], timeout: 60)
    return GitReview(files: FilePatch.split(raw.patch), truncated: raw.truncated, base: raw.base)
  }
  /// Takes part of a change into the index ("stage"), out of it ("unstage") or out of the folder ("discard").
  public func apply(_ patch: String, to target: String) async throws { let _: Ignored = try await client.post(base + "/git/apply", ["patch": patch, "target": target], timeout: 60) }
  /// Undoes what is not staged of a file that git knows.
  public func discard(_ path: String) async throws { let _: Ignored = try await client.post(base + "/git/discard", ["path": path], timeout: 60) }
  /// "push", "pull" or "fetch"; gives what git said.
  public func sync(_ op: String) async throws -> String {
    struct Done: Decodable { var detail: String? }
    let done: Done = try await client.post(base + "/git/sync", ["op": op], timeout: 200)
    return done.detail ?? ""
  }
  public func branches() async throws -> GitBranches { try await client.get(base + "/git/branches", timeout: 60) }
  public func switchTo(_ branch: String, create: Bool) async throws {
    struct Request: Encodable { var branch: String; var create: Bool }
    let _: Ignored = try await client.post(base + "/git/switch", Request(branch: branch, create: create), timeout: 60)
  }
}

/// Text that comes back out byte for byte. A file in another encoding is not text here.
public struct TextCoding: Equatable, Sendable {
  private static let mark: [UInt8] = [0xEF, 0xBB, 0xBF]
  public var marked = false
  /// What Return inserts.
  public var lineEnd = "\n"
  public init() {}

  public static func decode(_ data: Data) -> (text: String, coding: TextCoding)? {
    var coding = TextCoding(), rest = data
    if data.starts(with: mark) { coding.marked = true; rest = data.dropFirst(3) }
    let text = String(decoding: rest, as: UTF8.self)
    guard text.utf8.elementsEqual(rest) else { return nil }
    if let first = rest.firstIndex(of: 10), first > rest.startIndex, rest[first - 1] == 13 { coding.lineEnd = "\r\n" }
    return (text, coding)
  }
  public func encode(_ text: String) -> Data { Data((marked ? Self.mark : []) + Array(text.utf8)) }

  /// How the file indents: a tab, or this many spaces.
  public static func indent(of text: String) -> String {
    var tabs = 0, spaces: [Int: Int] = [:], before = 0
    text.prefix(40_000).enumerateLines { line, _ in
      if line.hasPrefix("\t") { tabs += 1; return }
      let depth = line.prefix { $0 == " " }.count
      if depth < line.count { if depth > before, depth - before <= 8 { spaces[depth - before, default: 0] += 1 }; before = depth }
    }
    let common = spaces.filter { [2, 4, 8].contains($0.key) }.max { ($0.value, $1.key) < ($1.value, $0.key) }
    if tabs > (common?.value ?? 0) { return "\t" }
    return String(repeating: " ", count: common?.key ?? 2)
  }
}

public enum ProjectPath {
  public static func name(_ path: String) -> String { String(path.split(separator: "/").last ?? "") }
  public static func parent(_ path: String) -> String { path.split(separator: "/").dropLast().joined(separator: "/") }
  public static func join(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }
  public static func holds(_ folder: String, _ path: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }
  /// A name for one new file or folder.
  public static func accepts(name: String) -> Bool {
    !name.trimmingCharacters(in: .whitespaces).isEmpty && name.utf8.count <= 255 && !name.contains { "/\\:\0".contains($0) } && ![".", "..", ".git"].contains(name.lowercased())
  }

  public struct Refused: LocalizedError { public var errorDescription: String? { "This file cannot be moved to the Trash." } }
  /// Moves an item of the project to the Trash, or to a folder a test gave.
  public static func trash(_ path: String, in root: String, to folder: URL? = nil) throws {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard !parts.isEmpty, parts.allSatisfy(accepts) else { throw Refused() }
    let top = URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath(), file = top.appendingPathComponent(path)
    // Neither a link nor something behind one.
    guard file.resolvingSymlinksInPath().path == file.path, (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else { throw Refused() }
    if let folder { try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent)) } else { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
  }

  /// The name of the language of a file, as `CodeColor` knows it.
  public static func language(_ path: String) -> String {
    let base = name(path).lowercased()
    if ["dockerfile", "makefile"].contains(base) { return base }
    let end = base.contains(".") ? String(base.split(separator: ".").last ?? "") : ""
    return ["ts": "typescript", "tsx": "typescript", "mts": "typescript", "cts": "typescript", "js": "javascript", "jsx": "javascript", "mjs": "javascript", "cjs": "javascript", "py": "python", "rs": "rust", "rb": "ruby",
      "sh": "shell", "bash": "shell", "zsh": "shell", "md": "markdown", "mdx": "markdown", "yml": "yaml", "h": "c", "htm": "html", "svg": "xml", "jsonc": "json", "": "plaintext"][end] ?? end
  }
  /// What the icon of a file shows.
  public enum Look: Sendable { case git, image, text, json, config, shell, style, code, file }
  public static func look(_ path: String) -> Look {
    let base = name(path).lowercased(), end = String(base.split(separator: ".").last ?? "")
    if base.hasPrefix(".git") { return .git }
    switch end {
    case "png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "avif": return .image
    case "md", "mdx", "txt", "log": return .text
    case "json", "jsonc": return .json
    case "toml", "yaml", "yml", "ini", "env", "conf": return .config
    case "sh", "bash", "zsh", "ps1", "bat", "cmd": return .shell
    case "css", "scss", "sass", "less": return .style
    case "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "rs", "go", "java", "c", "cpp", "h", "swift", "rb", "html": return base.hasPrefix(".") ? .config : .code
    default: return base.hasPrefix(".") ? .config : .file
    }
  }
}

/// Folders that were opened, as one list of rows.
public struct FileTree: Sendable {
  public enum Folder: Equatable, Sendable { case loading, loaded([ProjectFile]), failed(String) }
  public enum Row: Equatable, Sendable {
    case entry(path: String, file: ProjectFile, depth: Int, open: Bool)
    case loading(depth: Int), empty(depth: Int), more(depth: Int), failed(path: String, String, depth: Int)
    public var path: String? { if case .entry(let path, _, _, _) = self { path } else { nil } }
  }
  public var folders: [String: Folder] = [:]
  public private(set) var open: Set<String> = []
  public init() {}

  /// The folders whose content is on screen.
  public var shown: [String] { [""] + open.filter { path in !path.isEmpty && isVisible(path) }.sorted() }
  private func isVisible(_ path: String) -> Bool { let up = ProjectPath.parent(path); return up.isEmpty || open.contains(up) && isVisible(up) }
  public mutating func set(_ path: String, open yes: Bool) { if yes { open.insert(path) } else { open.remove(path) } }
  public mutating func reveal(_ path: String) { var up = ProjectPath.parent(path); while !up.isEmpty { open.insert(up); up = ProjectPath.parent(up) } }
  /// After something was moved away.
  public mutating func forget(_ path: String) {
    open = open.filter { !ProjectPath.holds(path, $0) }
    folders = folders.filter { !ProjectPath.holds(path, $0.key) }
  }

  /// Folders stay visible whatever the filter, so they can be opened.
  public func rows(filter: String = "") -> [Row] {
    var out: [Row] = []
    func add(_ folder: String, _ depth: Int) {
      switch folders[folder] ?? .loading {
      case .loading: out.append(.loading(depth: depth))
      case .failed(let reason): out.append(.failed(path: folder, reason, depth: depth))
      case .loaded(let files):
        for file in files {
          let path = ProjectPath.join(folder, file.name), directory = file.kind == "dir"
          if !directory, !filter.isEmpty, path.range(of: filter, options: .caseInsensitive) == nil { continue }
          let isOpen = directory && open.contains(path)
          out.append(.entry(path: path, file: file, depth: depth, open: isOpen))
          if isOpen { add(path, depth + 1) }
        }
        if files.isEmpty { out.append(.empty(depth: depth)) }
        if files.count >= 2000 { out.append(.more(depth: depth)) }
      }
    }
    add("", 0)
    return out
  }

  /// Names that hold every word, best first.
  public static func find(_ text: String, in files: [String], limit: Int = 80) -> [String] {
    let query = text.trimmingCharacters(in: .whitespaces).lowercased(), words = query.split(separator: " ")
    if words.isEmpty { return Array(files.prefix(limit)) }
    var found: [(score: Int, path: String)] = []
    for path in files {
      let low = path.lowercased()
      guard words.allSatisfy({ low.contains($0) }) else { continue }
      let name = ProjectPath.name(low)
      found.append((name.hasPrefix(query) ? 0 : name.contains(query) ? 1 : 2, path))
    }
    return found.sorted { ($0.score, $0.path.count, $0.path) < ($1.score, $1.path.count, $1.path) }.prefix(limit).map(\.path)
  }
}

/// What `git diff` says about one file.
public struct Patch: Equatable, Sendable {
  public enum Kind: Sendable { case same, added, removed }
  public struct Line: Equatable, Sendable { public var kind: Kind; public var text: String; public var old, new: Int?; public var unended = false }
  public struct Hunk: Equatable, Sendable { public var title: String; public var lines: [Line] }
  /// A line of each side, next to each other.
  public struct Pair: Equatable, Sendable { public var old, new: Line? }

  public var hunks: [Hunk] = []
  public var binary = false
  public var truncated = false
  /// Shown as it is when it is not a plain two-sided diff, as in a conflict.
  public var raw: String?
  public var added: Int { count(.added) }
  public var removed: Int { count(.removed) }
  private func count(_ kind: Kind) -> Int { hunks.reduce(0) { $0 + $1.lines.reduce(0) { $0 + ($1.kind == kind ? 1 : 0) } } }

  public init(_ text: String, truncated: Bool = false) {
    self.truncated = truncated
    var old = 0, new = 0, oldLeft = 0, newLeft = 0
    for part in text.split(separator: "\n", omittingEmptySubsequences: false) {
      // The counts say what a line is: a removed "-- note" looks like a header.
      if oldLeft > 0 || newLeft > 0 {
        let body = String(part.dropFirst())
        switch part.first {
        case "+": hunks[hunks.count - 1].lines.append(Line(kind: .added, text: body, new: new)); new += 1; newLeft -= 1
        case "-": hunks[hunks.count - 1].lines.append(Line(kind: .removed, text: body, old: old)); old += 1; oldLeft -= 1
        case "\\": markUnended()
        default:
          if part.isEmpty, truncated { continue }
          hunks[hunks.count - 1].lines.append(Line(kind: .same, text: body, old: old, new: new)); old += 1; new += 1; oldLeft -= 1; newLeft -= 1
        }
      } else if part.hasPrefix("@@@") { hunks = []; raw = text; return }
      else if part.hasPrefix("@@ "), let match = part.wholeMatch(of: /@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(.*)/.dotMatchesNewlines()) {
        old = Int(match.1) ?? 0; oldLeft = match.2.flatMap { Int($0) } ?? 1; new = Int(match.3) ?? 0; newLeft = match.4.flatMap { Int($0) } ?? 1
        hunks.append(Hunk(title: String(part), lines: []))
      } else if part.hasPrefix("\\") { markUnended() }
      else if part.hasPrefix("Binary files ") { binary = true }
    }
    // A pure rename or a change of mode has no lines, only this.
    if hunks.isEmpty, !binary, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { raw = text }
  }
  private mutating func markUnended() { if let last = hunks.indices.last, let line = hunks[last].lines.indices.last { hunks[last].lines[line].unended = true } }

  public static func pairs(_ hunk: Hunk) -> [Pair] {
    var out: [Pair] = [], old: [Line] = [], new: [Line] = []
    func flush() {
      for i in 0..<max(old.count, new.count) { out.append(Pair(old: i < old.count ? old[i] : nil, new: i < new.count ? new[i] : nil)) }
      old = []; new = []
    }
    for line in hunk.lines {
      switch line.kind {
      case .removed: if !new.isEmpty { flush() }; old.append(line)
      case .added: new.append(line)
      case .same: flush(); out.append(Pair(old: line, new: line))
      }
    }
    flush()
    return out
  }

  /// Lines that belong to neither side.
  public static func plain(_ text: String) -> Patch {
    var patch = Patch("")
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    patch.hunks = [Hunk(title: lines.first ?? "", lines: lines.dropFirst().map { Line(kind: .same, text: $0) })]
    return patch
  }

  /// The part of two lines that differs, in UTF-16; nil when little is shared.
  public static func difference(_ a: String, _ b: String) -> (old: NSRange, new: NSRange)? {
    let x = Array(a.utf16), y = Array(b.utf16), most = min(x.count, y.count)
    guard x.count < 2000, y.count < 2000, x != y else { return nil }
    var head = 0, tail = 0
    while head < most, x[head] == y[head] { head += 1 }
    while tail < most - head, x[x.count - 1 - tail] == y[y.count - 1 - tail] { tail += 1 }
    // Not through the middle of a character.
    if head > 0, UTF16.isLeadSurrogate(x[head - 1]) { head -= 1 }
    if tail > 0, UTF16.isTrailSurrogate(x[x.count - tail]) { tail -= 1 }
    let shared = x[..<head].contains { $0 > 32 } || x[(x.count - tail)...].contains { $0 > 32 }
    guard shared, (head + tail) * 3 >= most else { return nil }
    return (NSRange(location: head, length: x.count - head - tail), NSRange(location: head, length: y.count - head - tail))
  }
}

/// The panel beside a session: which tools it has and whether it is open.
public struct ToolsDock: Codable, Equatable, Sendable {
  public enum Tool: String, Codable, CaseIterable, Sendable { case files, search, git, terminal, details
    /// Works on the files of the project.
    public var isProject: Bool { self == .files || self == .search || self == .git }
  }
  public var tools: [Tool] = [.files, .search, .git]
  public var active: Tool? = .files
  public var visible = false
  public init() {}
  public mutating func show(_ tool: Tool) { if !tools.contains(tool) { tools.append(tool) }; active = tool; visible = true }
  public mutating func move(_ tool: Tool, to index: Int) {
    guard let from = tools.firstIndex(of: tool), tools.indices.contains(index) else { return }
    tools.insert(tools.remove(at: from), at: index)
  }
  /// Its left neighbour is next.
  public mutating func close(_ tool: Tool) {
    guard let index = tools.firstIndex(of: tool) else { return }
    tools.remove(at: index)
    if active == tool { active = tools.isEmpty ? nil : tools[max(0, index - 1)] }
  }

  public static let least = 320.0, most = 1200.0, room = 420.0, gap = 8.0
  /// The width beside a session, and whether the panel must lie over it instead.
  public static func width(_ wanted: Double, in space: Double) -> (width: Double, over: Bool) {
    let wish = min(max(least, wanted > 0 ? wanted : 560), most)
    if space < room + least + gap { return (min(680, max(least, space - 40)), true) }
    return (min(wish, space - room - gap).rounded(), false)
  }
}
