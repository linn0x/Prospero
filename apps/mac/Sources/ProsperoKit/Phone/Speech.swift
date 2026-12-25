import Foundation

/// One recording heard twice, as Chinese and as English, made into one text.
public enum Speech {
  public struct Token: Equatable, Sendable {
    public var text: String
    public var start, duration, confidence: Double
    public init(text: String, start: Double, duration: Double, confidence: Double) { self.text = text; self.start = start; self.duration = duration; self.confidence = confidence }
  }

  /// Words likely to be said to a coding agent; the recogniser is told to expect them.
  public static let terms = [
    "Prospero", "Codex", "Claude", "Git", "GitHub", "TypeScript", "React Native", "Expo", "JavaScript", "Xcode", "iPhone", "daemon", "workspace",
    "repository", "commit", "branch", "pull request", "diff", "lint", "unit test", "API", "JSON", "Swift", "Rust", "Python",
  ]
  private static let common: Set<String> = [
    "a", "add", "agent", "all", "and", "app", "are", "as", "at", "be", "branch", "build", "by", "can", "check", "code", "commit", "create",
    "daemon", "diff", "do", "error", "errors", "file", "files", "fix", "for", "from", "get", "git", "in", "install", "into", "is", "it", "lint", "mode",
    "need", "of", "on", "open", "plan", "please", "pull", "request", "resume", "run", "search", "start", "test", "tests", "that", "the", "this", "to",
    "type", "unit", "update", "use", "with", "workspace", "you",
  ]
  private static let closing = Set(",.;:!?，。！？；：、)]}")

  private static func han(_ text: some StringProtocol) -> Bool { text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) } }
  private static func punctuation(_ text: String) -> Bool { !text.isEmpty && text.allSatisfy(closing.contains) }
  private static func latin(_ text: String) -> [String] { text.lowercased().matches(of: /[a-z][a-z0-9+#.\-]*/).map { String($0.0) } }

  private static func quality(_ token: Token, chinese: Bool, _ words: Set<String>) -> Double {
    let text = token.text.trimmingCharacters(in: .whitespaces)
    if punctuation(text) { return 0.5 }
    var quality = token.confidence
    let found = latin(text), known = found.allSatisfy(words.contains)
    if chinese {
      if han(text) { quality += 0.08 }
      if !found.isEmpty { quality += known ? 0.08 : -0.14 }
    } else {
      if han(text) { quality -= 0.2 }
      if !found.isEmpty { quality += known ? 0.12 : -0.06 }
    }
    return min(1.2, max(0, quality))
  }
  private static func quality(_ tokens: [Token], chinese: Bool, _ words: Set<String>) -> Double {
    let spoken = tokens.filter { !punctuation($0.text.trimmingCharacters(in: .whitespaces)) }
    if spoken.isEmpty { return -1 }
    var weighted = 0.0, total = 0.0
    for token in spoken {
      // One wrong token stretched over seconds must not swallow the other language after it.
      let weight = max(0.08, min(0.65, token.duration == 0 ? 0.08 : token.duration))
      weighted += quality(token, chinese: chinese, words) * weight
      total += weight
    }
    return weighted / total
  }

  static func join(_ parts: [String]) -> String {
    var out = ""
    for raw in parts {
      let part = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let next = part.first else { continue }
      if out.isEmpty { out = part; continue }
      if punctuation(part) { out += part; continue }
      if han(String(next)), out.last == "," { out.removeLast(); out += "，" }
      if han(String(next)), out.last == "." { out.removeLast(); out += "。" }
      let last = out.last ?? " "
      let tight = (han(String(last)) && han(String(next))) || (han(String(next)) && "，。！？；：、".contains(last)) || "([{“‘".contains(last) || closing.contains(next)
      out += (tight ? "" : " ") + part
    }
    return out.replacing(/\s+([,.;:!?，。！？；：、)\]}])/) { String($0.1) }.replacing(/([(\[{“‘])\s+/) { String($0.1) }.replacing(/\s{2,}/, with: " ").trimmingCharacters(in: .whitespaces)
  }

  static func technical(_ text: String) -> String {
    text.replacing(/\btype\s*script\b/.ignoresCase(), with: "TypeScript").replacing(/\bjava\s*script\b/.ignoresCase(), with: "JavaScript")
      .replacing(/\breact\s+native\b/.ignoresCase(), with: "React Native").replacing(/\bgit\s*hub\b/.ignoresCase(), with: "GitHub")
      .replacing(/\bx\s*code\b/.ignoresCase(), with: "Xcode").replacing(/\bi\s*phone\b/.ignoresCase(), with: "iPhone")
      .replacing(/\bcode\s*x\b/.ignoresCase(), with: "Codex").replacing(/\bg[ie]t\s+diff\b/.ignoresCase(), with: "Git diff")
  }

  /// Chinese tokens heard with confidence are fixed points; what lies between them goes to whichever
  /// language heard it better. Both were heard from the same recording, so their times agree.
  public static func merge(chinese: [Token], english: [Token], terms: [String] = Speech.terms) -> String {
    func clean(_ tokens: [Token]) -> [Token] {
      tokens.filter { $0.start.isFinite && $0.duration.isFinite && $0.confidence.isFinite && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        .map { Token(text: $0.text, start: max(0, $0.start), duration: max(0, $0.duration), confidence: min(1, max(0, $0.confidence))) }
        .sorted { ($0.start, $0.duration) < ($1.start, $1.duration) }
    }
    let zh = clean(chinese), en = clean(english)
    if zh.isEmpty, en.isEmpty { return "" }
    let words = common.union(terms.flatMap(latin))
    let end = (zh + en).map { $0.start + $0.duration }.max() ?? 0
    var parts: [String] = [], cursor = 0.0
    func gap(_ start: Double, _ finish: Double) {
      guard finish > start + 0.001 else { return }
      let inside: (Token) -> Bool = { $0.start >= start - 0.015 && $0.start < finish - 0.015 }
      let zhGap = zh.filter(inside), enGap = en.filter(inside)
      let chosen = quality(enGap, chinese: false, words) > quality(zhGap, chinese: true, words) + 0.025 ? enGap : zhGap.isEmpty ? enGap : zhGap
      parts += chosen.map(\.text)
    }
    for anchor in zh where han(anchor.text) && anchor.confidence >= 0.88 && anchor.duration > 0 {
      if anchor.start < cursor - 0.015 { continue }
      gap(cursor, anchor.start)
      parts.append(anchor.text)
      cursor = max(cursor, anchor.start + anchor.duration)
    }
    gap(cursor, end + 0.02)
    return technical(join(parts))
  }

  /// What was said, added to what was already typed.
  public static func append(_ spoken: String, to draft: String) -> String {
    let spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let first = spoken.first else { return draft }
    guard let last = draft.last else { return spoken }
    return draft + (last.isWhitespace || closing.contains(first) ? "" : " ") + spoken
  }
}
