import Foundation

/// What a line of Markdown may hold besides the marks that Foundation knows.
public enum MarkdownText {
  public struct Formula: Hashable, Sendable {
    public var latex: String
    public var display: Bool
    /// As it was written, for a formula that cannot be drawn and for copying.
    public var source: String
    public init(latex: String, display: Bool, source: String) { self.latex = latex; self.display = display; self.source = source }
  }
  /// Stands for a formula. It belongs to nobody's alphabet.
  public static let mark: Character = "\u{F8F1}"

  /// Takes `$…$`, `$$…$$`, `\(…\)` and `\[…\]` out, but not from code.
  public static func formulas(_ text: String) -> (text: String, formulas: [Formula]) {
    guard text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return (text, []) }
    let s = Array(text), n = s.count
    var out = "", found: [Formula] = [], i = 0
    func end(_ close: [Character], from: Int) -> Int? {
      var k = from
      while k + close.count <= n, k - from <= 2000 {
        if Array(s[k..<k + close.count]) == close { return k }
        k += s[k] == "\\" && close[0] != "\\" ? 2 : 1
      }
      return nil
    }
    func take(_ from: Int, _ to: Int, _ skip: Int, _ display: Bool) {
      found.append(Formula(latex: String(s[from..<to]).trimmingCharacters(in: .whitespacesAndNewlines), display: display, source: String(s[i..<to + skip])))
      out.append(mark)
      i = to + skip
    }
    while i < n {
      let c = s[i], next = i + 1 < n ? s[i + 1] : " "
      if c == "`" {
        // A code span ends with as many ticks as it began with.
        let ticks = s[i...].prefix { $0 == "`" }.count
        var k = i + ticks
        while k < n { if s[k] == "`" { let run = s[k...].prefix { $0 == "`" }.count; k += run; if run == ticks { break } } else { k += 1 } }
        // Without an end the ticks are only ticks.
        let closed = k <= n && k - ticks > i + ticks - 1 && s[max(0, k - ticks)..<k].allSatisfy { $0 == "`" } && k - ticks >= i + ticks
        let to = closed ? k : i + ticks
        out += String(s[i..<to]); i = to
      } else if c == "\\", next == "(" || next == "[", let to = end(["\\", next == "(" ? ")" : "]"], from: i + 2), to > i + 2 { take(i + 2, to, 2, next == "[") }
      else if c == "\\" { out.append(c); if i + 1 < n { out.append(next) }; i += 2 }
      else if c == "$", next == "$", let to = end(["$", "$"], from: i + 2), to > i + 2 { take(i + 2, to, 2, true) }
      else if c == "$", !next.isWhitespace, next != "$", let to = end(["$"], from: i + 1), to > i + 1, !s[to - 1].isWhitespace, !(to + 1 < n && s[to + 1].isASCII && (s[to + 1].isNumber || s[to + 1].isLetter)), isMath(s[(i + 1)..<to]) { take(i + 1, to, 1, false) }
      else { out.append(c); i += 1 }
    }
    return (out, found)
  }
  /// Prices are not formulas: "$5 or $".
  private static func isMath(_ text: ArraySlice<Character>) -> Bool {
    if text.contains("\n") && text.contains(where: { $0 == "\n" }) && text.count > 300 { return false }
    guard text.first?.isNumber == true else { return true }
    return !text.contains(" ") || text.contains { "\\^_=+<>{".contains($0) }
  }

  private static let tags: Set = ["a", "abbr", "article", "b", "big", "blockquote", "br", "button", "center", "cite", "code", "dd", "del", "details", "dfn", "div", "dl", "dt", "em", "figcaption", "figure", "font", "footer", "form",
    "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "i", "iframe", "img", "input", "ins", "kbd", "label", "li", "link", "main", "mark", "meta", "nav", "ol", "p", "picture", "pre", "q", "s", "samp", "script", "section", "small", "source", "span",
    "strike", "strong", "style", "sub", "summary", "sup", "svg", "table", "tbody", "td", "tfoot", "th", "thead", "time", "tr", "tt", "u", "ul", "var", "video", "wbr"]
  public enum Tag: Sendable { case dropped, lineBreak, text }
  /// A tag of a web page is not shown. `Vec<String>` is what the writer means.
  public static func tag(_ text: String) -> Tag {
    if text.hasPrefix("<!--") { return .dropped }
    guard let name = text.firstMatch(of: /^<\/?([A-Za-z][A-Za-z0-9]*)[\s\/>]/)?.1.lowercased() else { return .text }
    return name == "br" ? .lineBreak : tags.contains(name) ? .dropped : .text
  }
  /// Nothing but tags, which would leave an empty line.
  static func isOnlyTags(_ text: String) -> Bool {
    guard text.first == "<" else { return false }
    let rest = text.replacing(/<!--[\s\S]*?-->|<\/?[A-Za-z][^<>]*>/) { tag(String($0.output)) == .text ? String($0.output) : "" }
    return rest.allSatisfy(\.isWhitespace)
  }

  /// `:rocket:` as people write it in GitHub.
  public static func emoji(_ text: String) -> String {
    guard text.contains(":") else { return text }
    return text.replacing(/:([a-z0-9_+\-]{2,40}):/) { named(String($0.output.1)) ?? String($0.output.0) }
  }
  private static func named(_ name: String) -> String? { aliases[name] ?? names[name] }
  private static let names: [String: String] = {
    var out: [String: String] = [:]
    for range in [0x203C...0x3299, 0x1F300...0x1FAFF] {
      for value in range {
        guard let scalar = Unicode.Scalar(UInt32(value)), scalar.properties.isEmoji, let name = scalar.properties.name else { continue }
        // A sign that is drawn as text by default asks for its picture.
        out[name.lowercased().replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")] = String(scalar) + (scalar.properties.isEmojiPresentation ? "" : "\u{FE0F}")
      }
    }
    return out
  }()
  private static let aliases: [String: String] = ["+1": "👍", "thumbsup": "👍", "-1": "👎", "thumbsdown": "👎", "tada": "🎉", "warning": "⚠️", "white_check_mark": "✅", "x": "❌", "heavy_check_mark": "✔️", "check": "✔️", "boom": "💥", "zap": "⚡", "star": "⭐",
    "heart": "❤️", "smile": "😄", "smiley": "😃", "grin": "😁", "joy": "😂", "laughing": "😆", "wink": "😉", "blush": "😊", "sob": "😭", "cry": "😢", "thinking": "🤔", "sunglasses": "😎", "heart_eyes": "😍", "sweat_smile": "😅", "rofl": "🤣", "scream": "😱",
    "clap": "👏", "pray": "🙏", "wave": "👋", "ok_hand": "👌", "muscle": "💪", "point_right": "👉", "point_left": "👈", "point_up": "☝️", "point_down": "👇", "raised_hands": "🙌", "eyes": "👀", "100": "💯", "bulb": "💡", "memo": "📝", "pencil": "📝", "pencil2": "✏️",
    "book": "📖", "books": "📚", "computer": "💻", "iphone": "📱", "email": "📧", "phone": "☎️", "lock": "🔒", "unlock": "🔓", "key": "🔑", "mag": "🔍", "mag_right": "🔎", "link": "🔗", "gear": "⚙️", "tools": "🛠️", "hammer_and_wrench": "🛠️", "construction": "🚧",
    "recycle": "♻️", "art": "🎨", "chart": "💹", "chart_with_upwards_trend": "📈", "chart_with_downwards_trend": "📉", "bar_chart": "📊", "date": "📅", "calendar": "📆", "hourglass": "⌛", "stopwatch": "⏱️", "alarm_clock": "⏰", "rotating_light": "🚨", "no_entry": "⛔",
    "no_entry_sign": "🚫", "question": "❓", "exclamation": "❗", "information_source": "ℹ️", "arrow_right": "➡️", "arrow_left": "⬅️", "arrow_up": "⬆️", "arrow_down": "⬇️", "red_circle": "🔴", "large_blue_circle": "🔵", "green_circle": "🟢", "yellow_circle": "🟡",
    "sunny": "☀️", "moon": "🌔", "earth_asia": "🌏", "coffee": "☕", "beer": "🍺", "cake": "🍰", "gift": "🎁", "trophy": "🏆", "checkered_flag": "🏁", "poop": "💩", "ghost": "👻", "robot": "🤖", "penguin": "🐧", "cat": "🐱", "dog": "🐶", "whale": "🐳",
    "green_heart": "💚", "blue_heart": "💙", "broken_heart": "💔", "point_up_2": "👆", "card_file_box": "🗃️", "wrench": "🔧", "hammer": "🔨", "ambulance": "🚑", "mute": "🔇", "loud_sound": "🔊", "truck": "🚚", "label": "🏷️", "bookmark": "🔖", "fire": "🔥", "bug": "🐛"]

  /// The files of the workspace that a text links to, each once.
  public static func files(_ text: String, in workspace: String) -> [String] {
    let bare = text.replacing(/(?s)```.*?(```|$)|`[^`\n]*`/, with: ""), root = URL(fileURLWithPath: workspace).resolvingSymlinksInPath().path + "/"
    let named = Dictionary(bare.matches(of: /(?m)^ {0,3}\[([^\]^]+)\]:\s*<?([^\s>]+)>?/).map { ($0.output.1.lowercased(), String($0.output.2)) }) { a, _ in a }
    var out: [String] = []
    let links = bare.matches(of: /\[([^\]\n]*)\](?:\(\s*<?([^\s)>]+)>?[^)\n]*\)|\[([^\]\n]*)\])/).compactMap { match in match.output.2.map(String.init) ?? named[(match.output.3.flatMap { $0.isEmpty ? nil : $0 } ?? match.output.1).lowercased()] }
    for link in links {
      guard let file = ChatLink.file(link, in: workspace)?.path, file.hasPrefix(root) else { continue }
      var folder: ObjCBool = false
      let path = String(file.dropFirst(root.count))
      if FileManager.default.fileExists(atPath: file, isDirectory: &folder), !folder.boolValue, !out.contains(path) { out.append(path) }
    }
    return out
  }
}
