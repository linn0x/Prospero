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
  /// Without a size of the user's own: 10 points on a phone, 12 where there is room, times the system's text size.
  static func standard(width: Double, scale: Double) -> Double { snap((width > 0 && width < 460 ? 10 : 12) * scale) }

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
  static func cell(size: Double) -> CGSize {
    let font = font(size)
    let width = ("W" as NSString).size(withAttributes: [.font: font]).width
    let height = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
    return CGSize(width: max(1, width), height: max(1, ceil(height * lineSpacing)))
  }
  /// The largest size, no larger than the given one and in half points, at which so many columns fit.
  static func fitting(_ columns: Int, width: Double, upTo size: Double) -> Double {
    guard width > 0, columns > 0 else { return size }
    let ratio = cell(size: size).width / size
    return min(size, max(6, (width / (Double(columns) * ratio) * 2).rounded(.down) / 2))
  }
  /// The grid a terminal on this phone will have, before any is shown: for starting a program at the
  /// size it will be seen at.
  @MainActor static func grid(size: Double? = nil) -> (cols: Int, rows: Int) {
    let screen = UIScreen.main.bounds.size
    let points = size ?? standard(width: screen.width, scale: UIFontMetrics.default.scaledValue(for: 1))
    let cell = cell(size: points)
    let width = screen.width - inset.leading - inset.trailing
    // The status bar, the page's own bar, the input row and the key row take about this much.
    let height = screen.height - 59 - 41 - 43 - 39 - 34 - inset.top - inset.bottom
    return (max(20, Int(width / cell.width)), max(8, Int(height / cell.height)))
  }
}

/// The old terminal never drew a letter that could not be read: a color too close to the page's own
/// background was moved away from it until it stood out 4.5 to 1 (xterm.js `minimumContrastRatio`), so
/// black letters showed in the dark. The view here has no such rule. The same is done to what the
/// program writes: nothing of it is changed, but after a change of color that would leave unreadable
/// letters on their background, one more is written that makes them readable.
struct Legible {
  var dark = true { didSet { if dark != oldValue { known = [:] } } }
  private enum Ink: Equatable { case plain, ansi(Int), rgb(UInt32) }
  /// What the program asked for, and the color written in its place while that could not be read.
  private struct Pen { var ink = Ink.plain, ground = Ink.plain; var bold = false, inverse = false; var forced: UInt32? }
  private var pen = Pen(), saved = Pen(), held: [UInt8] = []
  private var known: [UInt64: UInt32?] = [:]

  mutating func reset() { pen = Pen(); saved = Pen(); held = [] }

  mutating func pass(_ bytes: [UInt8]) -> [UInt8] {
    if held.isEmpty, !bytes.contains(0x1b) { return bytes }
    let all = held.isEmpty ? bytes : held + bytes, count = all.count
    held = []
    var out: [UInt8] = [], at = 0
    out.reserveCapacity(count + 64)
    while at < count {
      guard let escape = all[at...].firstIndex(of: 0x1b) else { out += all[at...]; break }
      out += all[at..<escape]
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

  private mutating func took(_ parameters: ArraySlice<UInt8>, _ final: UInt8, _ out: inout [UInt8]) {
    switch final {
    case 0x6d:
      // Only plain "set the look" sequences: `CSI > … m` is about keys.
      guard parameters.allSatisfy({ (0x30...0x3b).contains($0) }) else { return }
      look(parameters)
      let wanted = readable()
      guard wanted != pen.forced else { return }
      pen.forced = wanted
      out += Array("\u{1b}[\(wanted.map { "38;2;\($0 >> 16 & 0xff);\($0 >> 8 & 0xff);\($0 & 0xff)" } ?? asked)m".utf8)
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

  /// What the program asked for, written again.
  private var asked: String {
    switch pen.ink {
    case .plain: "39"
    case .ansi(let index): index < 8 ? "\(30 + index)" : index < 16 ? "\(82 + index)" : "38;5;\(index)"
    case .rgb(let color): "38;2;\(color >> 16 & 0xff);\(color >> 8 & 0xff);\(color & 0xff)"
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
      case 22: pen.bold = false
      case 7: pen.inverse = true
      case 27: pen.inverse = false
      case 30...37: pen.ink = .ansi(code - 30); pen.forced = nil
      case 90...97: pen.ink = .ansi(code - 82); pen.forced = nil
      case 39: pen.ink = .plain; pen.forced = nil
      case 40...47: pen.ground = .ansi(code - 40)
      case 100...107: pen.ground = .ansi(code - 92)
      case 49: pen.ground = .plain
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
        if code == 48 { pen.ground = ink } else { pen.ink = ink; pen.forced = nil }
      default: break
      }
      at += 1
    } while at < fields.count
  }

  /// The color to write in place of the one asked for, when letters in that one could not be read
  /// on what is behind them. Swapped colors are left as they are.
  private mutating func readable() -> UInt32? {
    guard !pen.inverse else { return nil }
    let palette = TerminalLook.palette(dark: dark), color: UInt32, behind: UInt32
    switch pen.ink {
    case .plain: return nil
    // Bold letters in one of the first colors are drawn in its bright twin.
    case .ansi(let index): color = index < 16 ? palette.ansi[pen.bold && index < 7 ? index + 8 : index] : TerminalLook.extended(index)
    case .rgb(let value): color = value
    }
    switch pen.ground {
    case .plain: behind = palette.background
    case .ansi(let index): behind = index < 16 ? palette.ansi[index] : TerminalLook.extended(index)
    case .rgb(let value): behind = value
    }
    let key = UInt64(color) << 24 | UInt64(behind)
    if let found = known[key] { return found }
    if known.count > 2048 { known = [:] }
    let moved = Self.apart(color, from: behind)
    known[key] = moved
    return moved
  }

  private static func channels(_ color: UInt32) -> [Double] { [Double(color >> 16 & 0xff), Double(color >> 8 & 0xff), Double(color & 0xff)] }
  private static func light(_ parts: [Double]) -> Double {
    let linear = parts.map { $0 / 255 <= 0.03928 ? $0 / 255 / 12.92 : pow(($0 / 255 + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
  }
  private static func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

  /// The color moved a tenth at a time, toward white or toward black, until it stands out 4.5 to 1; nil when it does already.
  static func apart(_ color: UInt32, from ground: UInt32) -> UInt32? {
    let back = light(channels(ground)), own = light(channels(color))
    guard ratio(back, own) < 4.5 else { return nil }
    func moved(up: Bool) -> (parts: [Double], ratio: Double) {
      var parts = channels(color), now = ratio(back, own)
      while now < 4.5, parts.contains(where: { up ? $0 < 255 : $0 > 0 }) {
        parts = parts.map { up ? min(255, $0 + ((255 - $0) * 0.1).rounded(.up)) : $0 - ($0 * 0.1).rounded(.up) }
        now = ratio(back, light(parts))
      }
      return (parts, now)
    }
    var best = moved(up: own >= back)
    if best.ratio < 4.5 { let other = moved(up: own < back); if other.ratio > best.ratio { best = other } }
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
