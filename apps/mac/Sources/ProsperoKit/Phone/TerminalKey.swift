/// Extra keys on the phone follow the same modes as a physical keyboard.
/// SwiftTerm handles hardware events and IME composition itself.
public enum TerminalKey {
  private static let esc = "\u{1b}"
  private static let functions = ["OP", "OQ", "OR", "OS", "[15~", "[17~", "[18~", "[19~", "[20~", "[21~", "[23~", "[24~"]

  public static func function(_ number: Int) -> String {
    (1...functions.count).contains(number) ? esc + functions[number - 1] : ""
  }

  /// The Mac's explicit word movement bindings take precedence over the raw arrow encoding.
  public static func bound(_ sequence: String, control: Bool, option: Bool, application: Bool, kitty: Int) -> String {
    if option, !control, kitty == 0 {
      if sequence == esc + "[D" { return esc + "b" }
      if sequence == esc + "[C" { return esc + "f" }
    }
    return encode(sequence, control: control, option: option, application: application, kitty: kitty)
  }

  public static func encode(_ sequence: String, control: Bool, option: Bool, application: Bool, kitty: Int) -> String {
    let code = 1 + (option ? 2 : 0) + (control ? 4 : 0)
    let csi = esc + "[", modified = code != 1
    let enhanced = kitty & 9 != 0
    if sequence.hasPrefix(esc), sequence.utf8.count >= 3 {
      let body = sequence.dropFirst(2)
      if body.count == 1, let key = body.first, "ABCDHF".contains(key) {
        if modified { return csi + "1;\(code)" + body }
        return (application && !enhanced ? esc + "O" : csi) + body
      }
      if sequence.hasPrefix(esc + "O"), body.count == 1, let key = body.first, "PQRS".contains(key) {
        // A modified F3 must not look like a cursor position reply.
        if key == "R", enhanced || modified { return modified ? csi + "13;\(code)~" : csi + "13~" }
        if modified { return csi + "1;\(code)" + body }
        return enhanced ? csi + body : sequence
      }
      if modified, sequence.hasPrefix(csi), body.last == "~", Int(body.dropLast()) != nil {
        return csi + body.dropLast() + ";\(code)~"
      }
      return sequence
    }

    guard sequence.unicodeScalars.count == 1, let scalar = sequence.unicodeScalars.first else { return sequence }
    let value = scalar.value
    if enhanced, modified || value == 27 || kitty & 8 != 0 {
      let base = (65...90).contains(value) ? value + 32 : value
      return csi + "\(base)" + (modified ? ";\(code)" : "") + "u"
    }
    if control, [9, 13, 27].contains(value) { return csi + "27;\(code);\(value)~" }
    var out = sequence
    if control {
      switch value {
      case 64...95, 97...122: out = String(UnicodeScalar(value & 31)!)
      case 32, 50: out = "\u{0}"
      case 51...55: out = String(UnicodeScalar(value - 24)!)
      case 56, 63: out = "\u{7f}"
      case 127: out = "\u{8}"
      default: break
      }
    }
    return option ? esc + out : out
  }
}
