import Foundation

/// Splits Markdown into blocks. Text inside a block stays Markdown.
public enum MarkdownBlock: Hashable, Sendable {
  public struct Item: Hashable, Sendable {
    public var depth: Int
    /// "•" or "3."
    public var marker: String
    public var checked: Bool?
    public var text: String
  }
  public enum Align: Sendable { case left, center, right }
  case heading(Int, String)
  case paragraph(String)
  case code(language: String, text: String, closed: Bool)
  case table(header: [String], align: [Align], rows: [[String]])
  case list([Item])
  case quote([MarkdownBlock])
  case rule
  /// A formula on lines of its own.
  case math(String)
  /// What a mark like [^1] stands for.
  case footnote(String, String)
}

public struct Markdown: Sendable {
  public private(set) var blocks: [MarkdownBlock] = []
  private var text = ""
  /// Text added at the end changes only blocks from here on.
  private var stable = (count: 0, offset: 0)

  public init(_ text: String = "") { update(text) }

  /// Parses again from the last block when text was only added. Returns the
  /// first block that may have changed.
  @discardableResult
  public mutating func update(_ next: String) -> Int {
    var next = next
    next.makeContiguousUTF8()
    var from = 0, keep = 0
    if !blocks.isEmpty, next.utf8.count >= text.utf8.count, next.utf8.starts(with: text.utf8) { (keep, from) = stable }
    text = next
    let tail = from == 0 ? next : String(decoding: next.utf8.dropFirst(from), as: UTF8.self)
    let parsed = Self.parse(tail)
    blocks = blocks.prefix(keep) + parsed.map(\.block)
    // A line may still join the block above it, and a list goes on after blank lines.
    var open = max(0, parsed.count - 1)
    let bytes = tail.utf8
    while open > 0 {
      let start = bytes.index(bytes.startIndex, offsetBy: parsed[open].start)
      let blank = bytes[..<start].dropLast().last { $0 != 32 && $0 != 9 && $0 != 13 } == 10
      if blank, parsed[open].start != parsed[open - 1].start, !parsed[open - 1].list { break }
      open -= 1
    }
    stable = (keep + open, from + (parsed.isEmpty ? 0 : parsed[open].start))
    return keep
  }

  private struct Line { var text: Substring; var start: Int
    var indent: Int { var n = 0; for c in text { if c == " " { n += 1 } else if c == "\t" { n += 4 } else { break } }; return n }
    var trimmed: Substring { text.drop { $0 == " " || $0 == "\t" } }
    var blank: Bool { trimmed.isEmpty }
  }

  static func parse(_ text: String) -> [(block: MarkdownBlock, start: Int, list: Bool)] {
    var lines: [Line] = [], offset = 0
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      lines.append(Line(text: line.last == "\r" ? line.dropLast() : line, start: offset))
      offset += line.utf8.count + 1
    }
    return parse(lines)
  }

  private static func parse(_ lines: [Line]) -> [(block: MarkdownBlock, start: Int, list: Bool)] {
    var out: [(block: MarkdownBlock, start: Int, list: Bool)] = [], at = 0
    while at < lines.count {
      let line = lines[at], start = line.start
      if line.blank { at += 1; continue }
      if let fence = fence(line) {
        let (block, next) = code(lines, at, fence)
        out.append((block, start, false)); at = next
      } else if let (text, next) = math(lines, at) {
        out.append((.math(text), start, false)); at = next
      } else if let note = line.trimmed.firstMatch(of: /^\[\^([^\]\s]+)\]:\s?/), line.indent < 4 {
        var body = [String(line.trimmed[note.range.upperBound...])]
        at += 1
        while at < lines.count, !lines[at].blank, lines[at].indent >= 2 || !startsBlock(lines[at]) { body.append(String(lines[at].trimmed)); at += 1 }
        out.append((.footnote(String(note.output.1), body.joined(separator: "\n")), start, false))
      } else if let (level, title) = heading(line) {
        out.append((.heading(level, title), start, false)); at += 1
      } else if isRule(line) {
        out.append((.rule, start, false)); at += 1
      } else if line.trimmed.hasPrefix(">") {
        var inner: [Line] = []
        while at < lines.count, !lines[at].blank, lines[at].trimmed.hasPrefix(">") || inner.last.map({ !$0.blank && fence($0) == nil }) == true && !startsBlock(lines[at]) {
          var rest = lines[at].trimmed
          if rest.hasPrefix(">") { rest = rest.dropFirst(); if rest.first == " " { rest = rest.dropFirst() } }
          inner.append(Line(text: rest, start: lines[at].start)); at += 1
        }
        out.append((.quote(parse(inner).map(\.block)), start, false))
      } else if marker(line) != nil {
        let (blocks, next) = list(lines, at)
        // Kept as one start: a list may still grow after a blank line.
        out += blocks.map { ($0, start, true) }; at = next
      } else if at + 1 < lines.count, line.text.contains("|"), let align = columns(lines[at + 1]), cells(line).count == align.count {
        var rows: [[String]] = []
        let header = cells(line)
        at += 2
        while at < lines.count, !lines[at].blank, lines[at].text.contains("|") {
          let row = cells(lines[at])
          rows.append((0..<align.count).map { $0 < row.count ? row[$0] : "" }); at += 1
        }
        out.append((.table(header: header, align: align, rows: rows), start, false))
      } else {
        var body = [String(line.trimmed)]
        at += 1
        var level: Int?
        while at < lines.count, !lines[at].blank {
          let mark = lines[at].trimmed.trimmingCharacters(in: .whitespaces)
          if !mark.isEmpty, mark.allSatisfy({ $0 == "=" }) { level = 1; at += 1; break }
          if mark.count > 1, mark.allSatisfy({ $0 == "-" }) { level = 2; at += 1; break }
          if startsBlock(lines[at]) { break }
          body.append(String(lines[at].trimmed)); at += 1
        }
        let text = body.joined(separator: "\n")
        if level != nil || !MarkdownText.isOnlyTags(text) { out.append((level.map { .heading($0, text) } ?? .paragraph(text), start, false)) }
      }
    }
    return out
  }

  private static func startsBlock(_ line: Line) -> Bool {
    if fence(line) != nil || line.trimmed.hasPrefix("$$") || line.trimmed.hasPrefix("\\[") || line.trimmed.hasPrefix("[^") && line.trimmed.contains("]:") || heading(line) != nil || isRule(line) || line.trimmed.hasPrefix(">") { return true }
    // Only a list that starts at one may interrupt a paragraph.
    return marker(line).map { $0.marker == "•" || $0.marker == "1." } ?? false
  }

  private static func fence(_ line: Line) -> (mark: Character, count: Int, info: String)? {
    let text = line.trimmed
    guard let mark = text.first, mark == "`" || mark == "~" else { return nil }
    let count = text.prefix { $0 == mark }.count, info = text.dropFirst(count).trimmingCharacters(in: .whitespaces)
    guard count >= 3, mark == "~" || !info.contains("`") else { return nil }
    return (mark, count, info)
  }

  private static func code(_ lines: [Line], _ from: Int, _ open: (mark: Character, count: Int, info: String)) -> (MarkdownBlock, Int) {
    let indent = lines[from].indent
    var body: [Substring] = [], at = from + 1, closed = false
    while at < lines.count {
      if let end = fence(lines[at]), end.mark == open.mark, end.count >= open.count, end.info.isEmpty { closed = true; at += 1; break }
      let text = lines[at].text
      body.append(text.dropFirst(min(indent, text.prefix { $0 == " " }.count))); at += 1
    }
    if !closed, body.last?.isEmpty == true { body.removeLast() }
    return (.code(language: String(open.info.prefix { !$0.isWhitespace && $0 != "{" }), text: body.joined(separator: "\n"), closed: closed), at)
  }

  /// Between `$$` or `\[` and its end, when nothing else is on those lines.
  private static func math(_ lines: [Line], _ from: Int) -> (String, Int)? {
    let first = lines[from].trimmed.trimmingCharacters(in: .whitespaces)
    guard let (open, close) = [("$$", "$$"), ("\\[", "\\]")].first(where: { first.hasPrefix($0.0) }) else { return nil }
    var body: [String] = [], at = from
    while at < lines.count {
      var line = at == from ? String(first.dropFirst(open.count)) : lines[at].text.trimmingCharacters(in: .whitespaces)
      at += 1
      if let end = line.range(of: close) {
        // Words after it make it part of a paragraph.
        guard line[end.upperBound...].allSatisfy({ $0.isWhitespace || ".,;。，；".contains($0) }) else { return nil }
        line = String(line[..<end.lowerBound])
        body.append(line)
        return (body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), at)
      }
      body.append(line)
    }
    return (body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), at)
  }

  private static func heading(_ line: Line) -> (Int, String)? {
    let text = line.trimmed, level = text.prefix { $0 == "#" }.count
    guard (1...6).contains(level), line.indent < 4 else { return nil }
    let rest = text.dropFirst(level)
    guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
    var title = rest.trimmingCharacters(in: .whitespaces)
    if let space = title.lastIndex(of: " "), title[title.index(after: space)...].allSatisfy({ $0 == "#" }) { title = title[..<space].trimmingCharacters(in: .whitespaces) }
    return (level, title)
  }

  private static func isRule(_ line: Line) -> Bool {
    let marks = line.trimmed.filter { $0 != " " && $0 != "\t" }
    guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
    return marks.allSatisfy { $0 == first }
  }

  private static func marker(_ line: Line) -> (marker: String, text: Substring, content: Int)? {
    let text = line.trimmed
    guard let first = text.first else { return nil }
    if "-*+".contains(first) {
      let rest = text.dropFirst()
      guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
      return ("•", rest.drop { $0 == " " }, line.indent + 2)
    }
    let digits = text.prefix { $0.isASCII && $0.isNumber }
    guard (1...9).contains(digits.count) else { return nil }
    let rest = text.dropFirst(digits.count)
    guard let dot = rest.first, dot == "." || dot == ")", rest.count == 1 || rest.dropFirst().first == " " else { return nil }
    return (digits + ".", rest.dropFirst().drop { $0 == " " }, line.indent + digits.count + 2)
  }

  /// Code inside a list becomes a block of its own between two lists.
  private static func list(_ lines: [Line], _ from: Int) -> ([MarkdownBlock], Int) {
    var out: [MarkdownBlock] = [], items: [MarkdownBlock.Item] = [], levels: [Int] = [], at = from
    func flush() { if !items.isEmpty { out.append(.list(items)); items = [] } }
    let base = lines[from].indent
    while at < lines.count {
      let line = lines[at]
      if line.blank {
        // A list goes on after a blank line when more of it follows.
        guard let next = lines[at...].first(where: { !$0.blank }), marker(next) != nil && next.indent >= base && !isRule(next) || next.indent >= max(2, levels.last ?? 2) else { break }
        if marker(next) == nil, fence(next) == nil, !items.isEmpty { items[items.count - 1].text += "\n" }
        at += 1
      } else if fence(line) != nil {
        guard line.indent > base else { break }
        flush()
        let (block, next) = code(lines, at, fence(line)!)
        out.append(block); at = next
      } else if let found = marker(line), !isRule(line) {
        while let level = levels.last, line.indent < level { levels.removeLast() }
        var text = found.text, checked: Bool?
        for (mark, value) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where text.hasPrefix(mark) { text = text.dropFirst(4); checked = value }
        items.append(.init(depth: levels.count, marker: found.marker, checked: checked, text: String(text)))
        levels.append(found.content)
        at += 1
      } else {
        if line.indent <= base, heading(line) != nil || isRule(line) || line.trimmed.hasPrefix(">") { break }
        if line.indent <= base, at > from, lines[at - 1].blank { break }
        if items.isEmpty { items.append(.init(depth: max(0, levels.count - 1), marker: "", checked: nil, text: String(line.trimmed))) }
        else { items[items.count - 1].text += "\n" + line.trimmed }
        at += 1
      }
    }
    flush()
    return (out, at)
  }

  private static func cells(_ line: Line) -> [String] {
    var out: [String] = [], cell = "", escaped = false, code = false
    var text = line.trimmed.trimmingCharacters(in: .whitespaces)[...]
    if text.hasPrefix("|") { text = text.dropFirst() }
    for c in text {
      if escaped { cell += c == "|" ? "|" : "\\\(c)"; escaped = false }
      else if c == "\\" { escaped = true }
      else if c == "|", !code { out.append(cell.trimmingCharacters(in: .whitespaces)); cell = "" }
      else { if c == "`" { code.toggle() }; cell.append(c) }
    }
    if escaped { cell += "\\" }
    if !cell.trimmingCharacters(in: .whitespaces).isEmpty || out.isEmpty || !text.hasSuffix("|") { out.append(cell.trimmingCharacters(in: .whitespaces)) }
    return out
  }

  private static func columns(_ line: Line) -> [MarkdownBlock.Align]? {
    guard line.text.contains("-"), line.text.allSatisfy({ "|-: \t".contains($0) }) else { return nil }
    let parts = cells(line)
    guard parts.allSatisfy({ $0.contains("-") }) else { return nil }
    return parts.map { $0.hasSuffix(":") ? ($0.hasPrefix(":") ? .center : .right) : .left }
  }
}

/// Where a link in a conversation may lead. Models write these, so anything
/// that could run code or start an app is refused.
public enum ChatLink {
  public static func url(_ text: String) -> URL? {
    let text = text.trimmingCharacters(in: .whitespaces)
    guard !text.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) }), let url = URL(string: text),
      let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
    return url
  }
  /// The line a link names, as in "a.swift:12" or "a.swift#L12".
  public static func line(_ text: String) -> Int? {
    (text.firstMatch(of: /#L(\d+)/)?.1 ?? text.firstMatch(of: /:(\d+)(?::\d+)?$/)?.1).flatMap { Int($0) }
  }
  /// A file of the workspace, never one outside it.
  public static func file(_ text: String, in workspace: String) -> URL? {
    guard let path = (text.components(separatedBy: "#")[0]).removingPercentEncoding, !path.isEmpty else { return nil }
    let name = path.replacing(/:\d+(:\d+)?$/, with: "")
    guard URL(string: name)?.scheme == nil else { return nil }
    let root = URL(fileURLWithPath: workspace, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    let file = (name.hasPrefix("/") ? URL(fileURLWithPath: name) : root.appendingPathComponent(name)).standardizedFileURL.resolvingSymlinksInPath()
    return file.path.hasPrefix(root.path + "/") && FileManager.default.fileExists(atPath: file.path) ? file : nil
  }
}

/// What part of a program a piece of text is, by simple rules that suit most languages.
public enum CodeColor: Sendable { case keyword, string, comment, number, name
  private static let words = Set("""
    abstract actor and as async await break case catch class const continue def default defer del do dyn elif else end enum export extends extension extern
    false final finally fn for foreach from func function go guard if impl import in init inline interface internal is lambda let loop match mod module move mut namespace
    new nil none None not null of open operator or override package pass private protocol pub public raise readonly ref return self static struct super switch
    then this throw throws trait true True False try type typealias typeof undefined union unsafe use using val var void where while with yield echo fi done esac local select insert update delete create table
    """.split(whereSeparator: \.isWhitespace).map(String.init))
  private static let hashes: Set = ["py", "python", "rb", "ruby", "sh", "bash", "zsh", "shell", "yaml", "yml", "toml", "ini", "dockerfile", "docker", "make", "makefile", "perl", "r", "conf"]
  private static let plain: Set = ["", "text", "txt", "plain", "plaintext", "output", "log", "markdown", "md"]

  public static func scan(_ code: String, language: String) -> [(NSRange, CodeColor)] {
    let language = language.lowercased()
    if plain.contains(language) { return [] }
    let s = Array(code.utf16), n = s.count, hash = hashes.contains(language), dashes = ["sql", "lua", "haskell", "hs"].contains(language), markup = ["html", "xml", "svg"].contains(language)
    var out: [(NSRange, CodeColor)] = [], i = 0
    func at(_ k: Int) -> UInt16 { k < n ? s[k] : 0 }
    func letter(_ c: UInt16) -> Bool { c >= 97 && c <= 122 || c >= 65 && c <= 90 || c == 95 || c == 36 }
    func digit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    func add(_ from: Int, _ kind: CodeColor) { out.append((NSRange(location: from, length: i - from), kind)) }
    func line() { while i < n, s[i] != 10 { i += 1 } }
    while i < n {
      let c = s[i], from = i
      if c == 47, at(i + 1) == 47, !hash, !markup { line(); add(from, .comment) }
      else if c == 47, at(i + 1) == 42 { i += 2; while i < n, !(s[i] == 42 && at(i + 1) == 47) { i += 1 }; i = min(n, i + 2); add(from, .comment) }
      else if c == 35, hash, i == 0 || s[i - 1] <= 32 { line(); add(from, .comment) }
      else if c == 45, at(i + 1) == 45, dashes { line(); add(from, .comment) }
      else if c == 34 || c == 39 || c == 96 {
        i += 1
        while i < n, s[i] != c, s[i] != 10 || c == 96 { i += s[i] == 92 ? 2 : 1 }
        // An apostrophe, or a Rust lifetime, is not a string.
        if c == 39, i >= n || s[i] != 39 { i = from + 1 } else { i = min(n, i + 1); add(from, .string) }
      } else if digit(c) { while i < n, digit(s[i]) || letter(s[i]) || s[i] == 46 && digit(at(i + 1)) { i += 1 }; add(from, .number) }
      else if letter(c) {
        while i < n, letter(s[i]) || digit(s[i]) { i += 1 }
        if words.contains(String(decoding: s[from..<i], as: UTF16.self)) { add(from, .keyword) } else if at(i) == 40 { add(from, .name) }
      } else { i += 1 }
    }
    return out
  }
}
