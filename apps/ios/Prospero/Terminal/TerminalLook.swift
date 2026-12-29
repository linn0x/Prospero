import CoreText
import SwiftTerm
import SwiftUI
import UIKit

/// How the terminal of the old app looked (`apps/mobile/assets/term.html`): its two palettes, its font and
/// its sizes. The view here draws natively, so these are the numbers that keep it the same terminal.
enum TerminalLook {
  struct Palette {
    var background, foreground, cursor, selection: UInt32
    /// black, red, green, yellow, blue, magenta, cyan, white, then the bright eight.
    var ansi: [UInt32]
  }
  static let dark = Palette(background: 0x14171F, foreground: 0xF5F7FA, cursor: 0xF5F7FA, selection: 0x26457A, ansi: [
    0x14171F, 0xF56B6B, 0x52D18E, 0xF2AC42, 0x7EA7FF, 0xBB9AF7, 0x7DCFFF, 0xB8C0CC,
    0x8E97A6, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7EA7FF, 0xBB9AF7, 0x7DCFFF, 0xF5F7FA,
  ])
  static let light = Palette(background: 0xFFFFFF, foreground: 0x0F141C, cursor: 0x2454CC, selection: 0xDAE5FF, ansi: [
    0x0F141C, 0xB42323, 0x147247, 0x945200, 0x2454CC, 0x7457C7, 0x0F7490, 0x475262,
    0x5E6978, 0xD13838, 0x1D8F59, 0xB26500, 0x3667DF, 0x8A6CE0, 0x188AAA, 0x0F141C,
  ])
  /// Colors 16 to 255 as every terminal has them: the 6×6×6 cube, then the greys.
  static func extended(_ index: Int) -> UInt32 {
    let steps: [UInt32] = [0, 95, 135, 175, 215, 255]
    if index < 232 { return steps[(index - 16) / 36] << 16 | steps[(index - 16) / 6 % 6] << 8 | steps[(index - 16) % 6] }
    return UInt32(8 + (index - 232) * 10) * 0x010101
  }
  static func palette(dark isDark: Bool) -> Palette { isDark ? dark : light }

  static func color(_ hex: UInt32) -> UIColor {
    UIColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
  }
  static func cell(_ hex: UInt32) -> SwiftTerm.Color {
    SwiftTerm.Color(red: UInt16((hex >> 16) & 0xff) * 257, green: UInt16((hex >> 8) & 0xff) * 257, blue: UInt16(hex & 0xff) * 257)
  }
  static let background = Color(UIColor { color($0.userInterfaceStyle == .dark ? dark.background : light.background) })

  /// Only whole sizes, so that the letters stay sharp; the pinch, A+ and A− move along these.
  static let steps: [Double] = [8, 9, 10, 11, 12, 14, 16, 18, 20]
  static func snap(_ size: Double) -> Double { steps.min { abs($0 - size) < abs($1 - size) } ?? 12 }
  static func step(_ size: Double, by direction: Int) -> Double {
    let place = steps.firstIndex(of: snap(size)) ?? 4
    return steps[min(steps.count - 1, max(0, place + direction))]
  }
  /// Without a size of the user's own: 12 points on a phone, 14 where there is room, times the system's text size.
  static func standard(width: Double, scale: Double) -> Double { snap((width > 0 && width < 460 ? 12 : 14) * scale) }

  /// The page leaves this much around the grid: 4 above and below, 6 before, 3 after.
  static let inset = EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 3)
  /// Lines are 1.16 times as tall as the font makes them.
  static let lineSpacing = 1.16
  static let wideColumns = 88
  static func font(_ size: Double) -> UIFont {
    guard let font = UIFont(name: "JetBrainsMonoNFM-Regular", size: size) ?? UIFont(name: "JetBrainsMono Nerd Font Mono", size: size) else { return .monospacedSystemFont(ofSize: size, weight: .regular) }
    // The font would join "=>" and "!=" into one drawing; a terminal shows every cell as it was written.
    let plain = font.fontDescriptor.addingAttributes([.featureSettings: [
      [UIFontDescriptor.FeatureKey.type: kContextualAlternatesType, UIFontDescriptor.FeatureKey.selector: kContextualAlternatesOffSelector],
      [UIFontDescriptor.FeatureKey.type: kLigaturesType, UIFontDescriptor.FeatureKey.selector: kCommonLigaturesOffSelector],
      [UIFontDescriptor.FeatureKey.type: kLigaturesType, UIFontDescriptor.FeatureKey.selector: kContextualLigaturesOffSelector],
    ]])
    return UIFont(descriptor: plain, size: size)
  }
  /// The app carries one weight of the font. Bold comes from the system's fixed-width font, which has the
  /// same advance; italics are the same letters slanted.
  static func bold(_ size: Double) -> UIFont { .monospacedSystemFont(ofSize: size, weight: .semibold) }
  static func italic(_ base: UIFont) -> UIFont {
    UIFont(descriptor: base.fontDescriptor.withMatrix(CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)), size: base.pointSize)
  }

  /// One cell at a size, as the terminal view measures it.
  static func cell(size: Double, scale: Double = 1) -> CGSize {
    let font = font(size)
    let width = ("W" as NSString).size(withAttributes: [.font: font]).width
    let height = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
    // Match SwiftTerm's pixel rounding before multiplying by the column count.
    return CGSize(width: max(1, (width * scale).rounded() / scale), height: max(1, ceil(height * lineSpacing)))
  }
  /// The largest size, no larger than the given one and in half points, at which so many columns fit.
  static func fitting(_ columns: Int, width: Double, upTo size: Double) -> Double {
    guard width > 0, columns > 0 else { return size }
    let ratio = ("W" as NSString).size(withAttributes: [.font: font(size)]).width / size
    return min(size, max(6, (width / (Double(columns) * ratio) * 2).rounded(.down) / 2))
  }
  /// The old terminal kept this much of the width free for its scroll bar when it counted columns.
  static let gutter = 14.0
  /// Columns and rows of a terminal in a space, counted as the old one did: the columns from the width
  /// less the scroll bar's, the rows from the whole height.
  static func grid(in space: CGSize, cell: CGSize) -> (cols: Int, rows: Int) {
    (max(2, Int((space.width - gutter) / cell.width)), max(1, Int(space.height / cell.height)))
  }
  /// The grid a terminal on this phone will have, before any is shown: for starting a program at the
  /// size it will be seen at.
  @MainActor static func grid(size: Double? = nil) -> (cols: Int, rows: Int) {
    let screen = UIScreen.main.bounds.size
    let points = size ?? standard(width: screen.width, scale: UIFontMetrics.default.scaledValue(for: 1))
    // The status bar, the page's own bar, the input row and the key row take about this much.
    let grid = grid(in: CGSize(width: screen.width, height: screen.height - 59 - 41 - 43 - 39 - 34), cell: cell(size: points, scale: UIScreen.main.scale))
    return (max(20, grid.cols), max(8, grid.rows))
  }
}

/// The old terminal never drew a letter that could not be read: a color too close to what is behind it
/// was moved away until it stood out 4.5 to 1 (xterm.js `minimumContrastRatio`), whichever of the two
/// colors the letters were drawn in: black letters showed in the dark, and so did swapped colors and
/// plain letters on a bright background. The view here has no such rule and cannot be given one, so the
/// same is done to what the program writes: nothing of it is changed, but after a change of look that
/// would leave letters unlike the old terminal's, one more is written that sets the color they need.
struct Legible {
  var dark = true { didSet { if dark != oldValue { known = [:] } } }
  private enum Ink: Equatable { case plain, ansi(Int), rgb(UInt32) }
  /// What the program asked for, and what stands in the terminal in its place: a color written over the
  /// letters' or the background's own, and whether faint and blinking were taken off again.
  private struct Pen {
    var ink = Ink.plain, ground = Ink.plain
    var bold = false, inverse = false, dim = false, blink = false
    var overInk: UInt32?, overGround: UInt32?
    var dimOn = false, blinkOn = false
  }
  private var pen = Pen(), saved = Pen(), held: [UInt8] = []
  private var known: [UInt64: UInt32?] = [:]

  mutating func reset() { pen = Pen(); saved = Pen(); held = [] }

  mutating func pass(_ bytes: [UInt8]) -> [UInt8] {
    if held.isEmpty, !bytes.contains(0x1b), pen.overInk == nil, pen.overGround == nil { return bytes }
    let all = held.isEmpty ? bytes : held + bytes, count = all.count
    held = []
    var out: [UInt8] = [], at = 0
    out.reserveCapacity(count + 64)
    while at < count {
      guard let escape = all[at...].firstIndex(of: 0x1b) else { text(all[at...], &out); break }
      text(all[at..<escape], &out)
      // A sequence cut off by the end of the piece waits for the rest of it.
      guard escape + 1 < count else { held = [0x1b]; break }
      guard all[escape + 1] == 0x5b else {
        switch all[escape + 1] { case 0x37: saved = pen; case 0x38: pen = saved; case 0x63: pen = Pen(); default: break }
        out += all[escape...(escape + 1)]
        at = escape + 2
        continue
      }
      var end = escape + 2
      while end < count, (0x20...0x3f).contains(all[end]) { end += 1 }
      guard end < count else {
        if count - escape <= 64 { held = Array(all[escape...]) } else { out += all[escape...] }
        break
      }
      out += all[escape...end]
      took(all[(escape + 2)..<end], all[end], &out)
      at = end + 1
    }
    return out
  }

  /// Letters pass as they are. Lines, boxes and blocks are drawings, not letters: the old terminal left
  /// their color alone, or pictures made of them would change. While a color is written over the
  /// program's, they get the program's own back.
  private func text(_ bytes: ArraySlice<UInt8>, _ out: inout [UInt8]) {
    guard let over = pen.inverse ? pen.overGround : pen.overInk, bytes.contains(where: { $0 == 0xe2 || $0 == 0xee }) else { out += bytes; return }
    let own = Array("\u{1b}[\(Self.code(pen.inverse ? pen.ground : pen.ink, ground: pen.inverse))m".utf8)
    let moved = Array("\u{1b}[\(Self.code(.rgb(over), ground: pen.inverse))m".utf8)
    var at = bytes.startIndex, drawing = false
    while at < bytes.endIndex {
      let lead = bytes[at]
      // U+2500 to U+259F, and the arrows and rounded ends of U+E0A0 to U+E0D7.
      let drawn = at + 2 < bytes.endIndex && ((lead == 0xe2 && (0x94...0x96).contains(bytes[at + 1])) || (lead == 0xee && (bytes[at + 1] == 0x82 && bytes[at + 2] >= 0xa0 || bytes[at + 1] == 0x83 && bytes[at + 2] <= 0x97)))
      if drawn != drawing, drawn || lead != 0x20 { out += drawn ? own : moved; drawing = drawn }
      if drawn { out += bytes[at...(at + 2)]; at += 3 } else { out.append(lead); at += 1 }
    }
    if drawing { out += moved }
  }

  private mutating func took(_ parameters: ArraySlice<UInt8>, _ final: UInt8, _ out: inout [UInt8]) {
    switch final {
    case 0x6d:
      // Only plain "set the look" sequences: `CSI > … m` is about keys.
      guard parameters.allSatisfy({ (0x30...0x3b).contains($0) }) else { return }
      look(parameters)
      settle(&out)
    case 0x68, 0x6c:
      // The other screen keeps the pen of this one, and gives it back.
      guard parameters.elementsEqual("?1049".utf8) || parameters.elementsEqual("?1048".utf8) else { return }
      if final == 0x68 { saved = pen } else { pen = saved }
    case 0x73 where parameters.isEmpty: saved = pen
    case 0x75 where parameters.isEmpty: pen = saved
    case 0x70 where parameters.elementsEqual("!".utf8): pen = Pen()
    default: break
    }
  }

  private static func code(_ ink: Ink, ground: Bool) -> String {
    let base = ground ? 40 : 30
    switch ink {
    case .plain: return "\(base + 9)"
    case .ansi(let index): return index < 8 ? "\(base + index)" : index < 16 ? "\(base + 52 + index)" : "\(base + 8);5;\(index)"
    case .rgb(let color): return "\(base + 8);2;\(color >> 16 & 0xff);\(color >> 8 & 0xff);\(color & 0xff)"
    }
  }

  private mutating func look(_ parameters: ArraySlice<UInt8>) {
    let fields = parameters.split(separator: 0x3b, omittingEmptySubsequences: false).map { field in
      field.split(separator: 0x3a, omittingEmptySubsequences: false).map { Int(String(decoding: $0, as: UTF8.self)) ?? 0 }
    }
    var at = 0
    repeat {
      let field = at < fields.count ? fields[at] : [], code = field.first ?? 0
      switch code {
      case 0: pen = Pen()
      case 1: pen.bold = true
      case 2: pen.dim = true; pen.dimOn = true
      case 22: pen.bold = false; pen.dim = false; pen.dimOn = false
      case 5, 6: pen.blink = true; pen.blinkOn = true
      case 25: pen.blink = false; pen.blinkOn = false
      case 7: pen.inverse = true
      case 27: pen.inverse = false
      case 30...37: pen.ink = .ansi(code - 30); pen.overInk = nil
      case 90...97: pen.ink = .ansi(code - 82); pen.overInk = nil
      case 39: pen.ink = .plain; pen.overInk = nil
      case 40...47: pen.ground = .ansi(code - 40); pen.overGround = nil
      case 100...107: pen.ground = .ansi(code - 92); pen.overGround = nil
      case 49: pen.ground = .plain; pen.overGround = nil
      case 38, 48:
        // "38;5;n" and "38;2;r;g;b" spend the fields that follow; "38:5:n" carries them in its own.
        var parts = Array(field.dropFirst())
        if parts.isEmpty {
          let kind = at + 1 < fields.count ? fields[at + 1].first ?? 0 : 0, length = kind == 5 ? 2 : kind == 2 ? 4 : 1
          parts = fields[min(fields.count, at + 1)..<min(fields.count, at + 1 + length)].map { $0.first ?? 0 }
          at += length
        }
        var ink: Ink?
        if parts.first == 5, parts.count > 1 { ink = .ansi(parts[1] & 0xff) }
        else if parts.first == 2, parts.count >= 4 {
          let last = parts.suffix(3).map { UInt32($0 & 0xff) }
          ink = .rgb(last[0] << 16 | last[1] << 8 | last[2])
        }
        guard let ink else { break }
        if code == 48 { pen.ground = ink; pen.overGround = nil } else { pen.ink = ink; pen.overInk = nil }
      default: break
      }
      at += 1
    } while at < fields.count
  }

  /// A color as it is drawn. Bold letters in one of the first eight colors take the bright twin; the
  /// view here does that for seven of them only.
  private func shade(_ ink: Ink, plain: UInt32, bright: Int) -> UInt32 {
    let palette = TerminalLook.palette(dark: dark)
    switch ink {
    case .plain: return plain
    case .ansi(let index): return index < 16 ? palette.ansi[pen.bold && index < bright ? index + 8 : index] : TerminalLook.extended(index)
    case .rgb(let value): return value
    }
  }

  /// Writes what is still needed for the letters to come out as the old terminal drew them.
  private mutating func settle(_ out: inout [UInt8]) {
    let palette = TerminalLook.palette(dark: dark)
    // With the colors swapped the letters are drawn in the background's color, on the letters' own.
    let letters = pen.inverse ? pen.ground : pen.ink, behind = pen.inverse ? pen.ink : pen.ground
    let ownPlain = pen.inverse ? palette.background : palette.foreground
    let back = shade(behind, plain: pen.inverse ? palette.foreground : palette.background, bright: 0)
    let old = shade(letters, plain: ownPlain, bright: 8), here = shade(letters, plain: ownPlain, bright: 7)
    // Faint letters had to stand out half as much, and one that had to be moved was not made faint.
    let moved = apart(old, from: back, faint: pen.dim)
    let wanted = moved ?? old
    let over: UInt32? = wanted == here ? nil : wanted
    var codes: [String] = []
    if pen.inverse {
      if over != pen.overGround { pen.overGround = over; codes.append(over.map { Self.code(.rgb($0), ground: true) } ?? Self.code(pen.ground, ground: true)) }
      if pen.overInk != nil { pen.overInk = nil; codes.append(Self.code(pen.ink, ground: false)) }
    } else {
      if over != pen.overInk { pen.overInk = over; codes.append(over.map { Self.code(.rgb($0), ground: false) } ?? Self.code(pen.ink, ground: false)) }
      if pen.overGround != nil { pen.overGround = nil; codes.append(Self.code(pen.ground, ground: true)) }
    }
    let faint = pen.dim && !pen.bold && moved == nil
    if faint != pen.dimOn {
      pen.dimOn = faint
      // Bold letters were never faint there. There is no "not faint" of its own: 22 takes bold with it.
      codes.append(faint ? "2" : pen.bold ? "22;1" : "22")
    }
    // The old terminal never blinked its letters.
    if pen.blinkOn { pen.blinkOn = false; codes.append("25") }
    if !codes.isEmpty { out += Array("\u{1b}[\(codes.joined(separator: ";"))m".utf8) }
  }

  private mutating func apart(_ color: UInt32, from behind: UInt32, faint: Bool) -> UInt32? {
    let key = UInt64(color) << 25 | UInt64(behind) << 1 | (faint ? 1 : 0)
    if let found = known[key] { return found }
    if known.count > 2048 { known = [:] }
    let moved = Self.apart(color, from: behind, by: faint ? 2.25 : 4.5)
    known[key] = moved
    return moved
  }

  private static func channels(_ color: UInt32) -> [Double] { [Double(color >> 16 & 0xff), Double(color >> 8 & 0xff), Double(color & 0xff)] }
  private static func light(_ parts: [Double]) -> Double {
    let linear = parts.map { $0 / 255 <= 0.03928 ? $0 / 255 / 12.92 : pow(($0 / 255 + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
  }
  private static func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

  /// The color moved a tenth at a time, toward white or toward black, until it stands out as much as asked; nil when it does already.
  static func apart(_ color: UInt32, from ground: UInt32, by least: Double = 4.5) -> UInt32? {
    let back = light(channels(ground)), own = light(channels(color))
    guard ratio(back, own) < least else { return nil }
    func moved(up: Bool) -> (parts: [Double], ratio: Double) {
      var parts = channels(color), now = ratio(back, own)
      while now < least, parts.contains(where: { up ? $0 < 255 : $0 > 0 }) {
        parts = parts.map { up ? min(255, $0 + ((255 - $0) * 0.1).rounded(.up)) : $0 - ($0 * 0.1).rounded(.up) }
        now = ratio(back, light(parts))
      }
      return (parts, now)
    }
    var best = moved(up: own >= back)
    if best.ratio < least { let other = moved(up: own < back); if other.ratio > best.ratio { best = other } }
    return UInt32(best.parts[0]) << 16 | UInt32(best.parts[1]) << 8 | UInt32(best.parts[2])
  }
}

/// A symbol fitted into a square of the given side, which is how the old app sized its icons:
/// the drawing comes out smaller than text of the same size would.
struct Sym: View {
  var name: String
  var size: Double
  var weight = Font.Weight.regular
  init(_ name: String, _ size: Double, _ weight: Font.Weight = .regular) { self.name = name; self.size = size; self.weight = weight }
  var body: some View {
    Image(systemName: name).resizable().aspectRatio(contentMode: .fit).fontWeight(weight).frame(width: size * 0.8, height: size * 0.8).frame(width: size, height: size).accessibilityHidden(true)
  }
}
