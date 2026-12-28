import SwiftUI
import UIKit

/// The look of the app before this one, kept: its colors, spaces, corners and type sizes
/// (`apps/mobile/src/lib/theme.ts`, the iOS palettes). Pages are laid out with these, not with system forms.
enum Theme {
  private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(UIColor { traits in
      let hex = traits.userInterfaceStyle == .dark ? dark : light
      return UIColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    })
  }
  static let bg = pair(0xF2F2F7, 0x000000)
  static let surface = pair(0xFFFFFF, 0x1C1C1E)
  static let surfaceRaised = pair(0xEDEDF2, 0x2C2C2E)
  static let pressed = pair(0xD9D9DE, 0x3A3A3C)
  static let border = pair(0xD8D8DC, 0x38383A)
  static let text = pair(0x000000, 0xFFFFFF)
  static let textDim = pair(0x55555A, 0xAEAEB2)
  static let textFaint = pair(0x6E6E73, 0x8E8E93)
  static let accent = pair(0x007AFF, 0x0A84FF)
  static let accentDim = pair(0xCFE4FF, 0x0B3A70)
  static let onAccent = Color.white
  static let success = pair(0x248A3D, 0x30D158)
  static let warn = pair(0xB25000, 0xFF9F0A)
  static let danger = pair(0xD70015, 0xFF453A)
  static let successBg = pair(0xE4F6E8, 0x0F2E18)
  static let warnBg = pair(0xFFF1DE, 0x33230A)
  static let dangerBg = pair(0xFFE9E7, 0x3A1512)
  static let accentBg = pair(0xEAF3FF, 0x0B2440)
  /// The assistant mode writes in orange where coding writes in blue.
  static let assistant = pair(0xC25E00, 0xFF9F0A)
  static let assistantBg = pair(0xFFF4E5, 0x2B1D08)
  static var hairline: Double { 1 / UIScreen.main.scale }

  enum Space { static let xs = 4.0, sm = 8.0, md = 12.0, lg = 16.0, xl = 24.0 }
  enum Radius { static let sm = 10.0, md = 14.0, lg = 22.0 }

  /// title 19 bold, body 15 medium, sub 13 (line 18), meta 11.5, mono 12 Menlo.
  static let title = Font.system(size: 19, weight: .bold)
  static let body = Font.system(size: 16.5, weight: .medium)
  static let sub = Font.system(size: 14.5)
  static let meta = Font.system(size: 13)
  static let mono = Font.custom("Menlo", size: 13.5)

  /// The color of a session's or a connection's state, by its name on the wire.
  static func status(_ name: String) -> Color {
    switch name {
    case "running", "starting", "completed", "connected": success
    case "waiting_approval", "connecting", "reconnecting": warn
    case "waiting_input": accent
    case "died", "failed": danger
    default: textFaint
    }
  }
  static func utilization(_ percent: Double) -> Color { percent >= 95 ? danger : percent >= 80 ? warn : accent }
}

extension View {
  /// A card of the old app: its surface, a hairline border, its corner.
  func card(_ radius: Double = Theme.Radius.md, fill: Color = Theme.surface, border: Color = Theme.border) -> some View {
    background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
      .overlay { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(border, lineWidth: 1 / UIScreen.main.scale) }
  }
}
