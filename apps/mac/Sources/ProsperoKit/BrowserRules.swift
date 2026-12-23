import Foundation

public struct BrowserError: LocalizedError, Sendable {
  public var errorDescription: String?
  public init(_ text: String) { errorDescription = text }
}

/// What the built-in browser opens, and what an agent must ask for first.
public enum BrowserRules {
  /// Turns typed text into an http(s) address.
  public static func normalize(_ raw: String) throws -> URL {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.utf8.count <= 8192, !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
      throw BrowserError("URL 无效 / Invalid URL")
    }
    func matches(_ pattern: String) -> Bool { text.range(of: "^(?:\(pattern))$", options: [.regularExpression, .caseInsensitive]) != nil }
    let rest = #"(?::\d{1,5})?(?:[/?#].*)?"#
    let candidate: String
    if matches("https?://.*") { candidate = text }
    else if matches(#"(?:localhost|[a-z0-9-]+\.localhost|127\.0\.0\.1|\[::1\])"# + rest) { candidate = "http://" + text }
    else if matches(#"[a-z][a-z0-9+.-]*:.*"#), !matches(#"[a-z0-9.-]+:\d{1,5}(?:[/?#].*)?"#) {
      throw BrowserError("仅支持 http:// 与 https:// 地址 / Only http:// and https:// URLs are allowed")
    } else { candidate = "https://" + text }
    guard var parts = URLComponents(string: candidate), let host = parts.host, !host.isEmpty else {
      throw BrowserError("URL 格式无效 / Invalid URL: \(text)")
    }
    parts.scheme = parts.scheme?.lowercased()
    parts.host = host.lowercased()
    if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
    guard let url = parts.url, allowed(url) else { throw BrowserError("URL 格式无效 / Invalid URL: \(text)") }
    return url
  }

  public static func allowed(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

  public static func isLoopback(_ url: URL?) -> Bool {
    guard let host = url?.host()?.lowercased() else { return false }
    return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) || host.hasSuffix(".localhost")
  }

  /// Host and port: another port on the same machine is another site.
  public static func site(_ url: URL?) -> String {
    guard let url, let host = url.host()?.lowercased() else { return "" }
    return url.port.map { "\(host):\($0)" } ?? host
  }

  /// Scripts need approval everywhere except on this Mac in developer mode.
  /// Everything else is free on this Mac and on sites the user trusts.
  public static func needsApproval(_ action: String, _ url: URL?, developer: Bool, trusted: Set<String>) -> Bool {
    let local = isLoopback(url)
    if action == "eval" { return !(developer && local) }
    if local { return false }
    let site = site(url)
    return site.isEmpty || !trusted.contains(site)
  }
}

/// A key or shortcut named like "Enter" or "Meta+a", as a US keyboard has it.
public struct BrowserKey: Equatable, Sendable {
  public struct Modifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = Self(rawValue: 1), control = Self(rawValue: 2), option = Self(rawValue: 4), command = Self(rawValue: 8)
  }
  public var characters: String
  public var plain: String
  public var code: UInt16
  public var modifiers: Modifiers

  private static let named: [String: (String, UInt16)] = [
    "enter": ("\r", 36), "return": ("\r", 36), "tab": ("\t", 48), "escape": ("\u{1b}", 53), "esc": ("\u{1b}", 53),
    "backspace": ("\u{7f}", 51), "delete": ("\u{f728}", 117), "space": (" ", 49),
    "arrowup": ("\u{f700}", 126), "arrowdown": ("\u{f701}", 125), "arrowleft": ("\u{f702}", 123), "arrowright": ("\u{f703}", 124),
    "home": ("\u{f729}", 115), "end": ("\u{f72b}", 119), "pageup": ("\u{f72c}", 116), "pagedown": ("\u{f72d}", 121),
    "f1": ("\u{f704}", 122), "f2": ("\u{f705}", 120), "f3": ("\u{f706}", 99), "f4": ("\u{f707}", 118), "f5": ("\u{f708}", 96), "f6": ("\u{f709}", 97),
    "f7": ("\u{f70a}", 98), "f8": ("\u{f70b}", 100), "f9": ("\u{f70c}", 101), "f10": ("\u{f70d}", 109), "f11": ("\u{f70e}", 103), "f12": ("\u{f70f}", 111),
  ]
  private static let codes: [Character: UInt16] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
    "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33,
    "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50, " ": 49,
  ]
  private static let shifted = Dictionary(uniqueKeysWithValues: zip("!@#$%^&*()_+{}|:\"<>?~", "1234567890-=[]\\;',./`"))

  public init(_ name: String) throws {
    var parts = name.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
    // "+" itself, alone or after modifiers.
    if name == "+" { parts = ["+"] } else if name.hasSuffix("++") { parts = parts.dropLast(2) + ["+"] }
    guard let last = parts.popLast(), !last.isEmpty else { throw BrowserError("按键名称不能为空 / A key name is required") }
    var held: Modifiers = []
    for part in parts {
      switch part.trimmingCharacters(in: .whitespaces).lowercased() {
      case "shift": held.insert(.shift)
      case "ctrl", "control": held.insert(.control)
      case "alt", "option": held.insert(.option)
      case "meta", "cmd", "command": held.insert(.command)
      default: throw BrowserError("未知的修饰键 / Unknown modifier: \(part)")
      }
    }
    let key = last == " " ? last : last.trimmingCharacters(in: .whitespaces)
    if let (text, code) = Self.named[key.lowercased()] {
      self.init(characters: text == "\t" && held.contains(.shift) ? "\u{19}" : text, plain: text, code: code, modifiers: held)
      return
    }
    guard key.count == 1, var character = key.first else { throw BrowserError("未知的按键 / Unknown key: \(key)") }
    if let base = Self.shifted[character] { held.insert(.shift); character = base }
    else if character.isUppercase { held.insert(.shift); character = Character(character.lowercased()) }
    guard let code = Self.codes[character] else { throw BrowserError("未知的按键 / Unknown key: \(key)") }
    let upper = Self.shifted.first { $0.value == character }?.key ?? Character(character.uppercased())
    let plain = String(held.contains(.shift) ? upper : character)
    let control = held.contains(.control) ? character.asciiValue.flatMap { $0 >= 97 && $0 <= 122 ? String(UnicodeScalar($0 - 96)) : nil } : nil
    self.init(characters: control ?? plain, plain: plain, code: code, modifiers: held)
  }

  private init(characters: String, plain: String, code: UInt16, modifiers: Modifiers) {
    self.characters = characters; self.plain = plain; self.code = code; self.modifiers = modifiers
  }
}
