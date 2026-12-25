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
  /// Colors 16 to 255 as every terminal has them: the 6×6×6 cube, then the greys. Newer versions of the
  /// terminal view would derive them from the theme instead, which the old terminal did not; setting each
  /// one in the terminal's own language works in every version.
  static let extended: String = {
    var out = ""
    let steps = [0, 95, 135, 175, 215, 255]
    for index in 16..<256 {
      let (r, g, b) = index < 232 ? (steps[(index - 16) / 36], steps[(index - 16) / 6 % 6], steps[(index - 16) % 6]) : (8 + (index - 232) * 10, 8 + (index - 232) * 10, 8 + (index - 232) * 10)
      out += String(format: "\u{1b}]4;%d;rgb:%02x/%02x/%02x\u{07}", index, r, g, b)
    }
    return out
  }()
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
  /// Newer versions of the terminal view take a line height; older ones keep the font's own.
  @MainActor static let spaced = TerminalView.instancesRespond(to: Selector(("setLineSpacing:")))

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
  static func cell(size: Double, spaced: Bool) -> CGSize {
    let font = font(size)
    let width = ("W" as NSString).size(withAttributes: [.font: font]).width
    let height = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
    return CGSize(width: max(1, width), height: max(1, ceil(height * (spaced ? lineSpacing : 1))))
  }
  /// The largest size, no larger than the given one and in half points, at which so many columns fit.
  static func fitting(_ columns: Int, width: Double, upTo size: Double) -> Double {
    guard width > 0, columns > 0 else { return size }
    let ratio = cell(size: size, spaced: false).width / size
    return min(size, max(6, (width / (Double(columns) * ratio) * 2).rounded(.down) / 2))
  }
  /// The grid a terminal on this phone will have, before any is shown: for starting a program at the
  /// size it will be seen at.
  @MainActor static func grid(size: Double? = nil) -> (cols: Int, rows: Int) {
    let screen = UIScreen.main.bounds.size
    let points = size ?? standard(width: screen.width, scale: UIFontMetrics.default.scaledValue(for: 1))
    let cell = cell(size: points, spaced: spaced)
    let width = screen.width - inset.leading - inset.trailing
    // The status bar, the page's own bar, the input row and the key row take about this much.
    let height = screen.height - 59 - 41 - 43 - 39 - 34 - inset.top - inset.bottom
    return (max(20, Int(width / cell.width)), max(8, Int(height / cell.height)))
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
