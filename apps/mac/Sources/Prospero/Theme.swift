import AppKit
import SwiftUI

/// The colours and sizes of the interface, as they were in the Electron app.
/// Every colour follows light and dark by itself; a change of tint rebuilds the windows.
enum Theme {
  struct Colors {
    var canvas, sidebar, raised, popover, surface, sunken, secondary, strong: NSColor
    var border, borderStrong, text, muted, accent, accentHover, onAccent, accentSoft: NSColor
    var glow: [NSColor]
    var isLight: Bool { text.brightnessComponent < 0.5 }
    mutating func flatten() {
      // As with glass: what is read is the lightest, and the chosen row shows on the sidebar.
      if isLight { sidebar = canvas; canvas = canvas.blended(withFraction: 0.7, of: .white) ?? canvas }
      else { sidebar = canvas.blended(withFraction: sidebar.alphaComponent, of: sidebar.withAlphaComponent(1)) ?? canvas }
      glow = glow.map { $0.withAlphaComponent(0) }
    }
    /// The desktop shines through, blurred. Text keeps enough behind it to be read. White glass is nearly white:
    /// more of the desktop in it looks like dirt, and grey on it like more of that.
    mutating func thin() {
      // The desktop gives the sidebar a hint of its colour, not its colour. White, the chosen row would not show on it.
      sidebar = canvas.withAlphaComponent(isLight ? 0.75 : 0.5)
      canvas = isLight ? (canvas.blended(withFraction: 0.6, of: .white) ?? canvas).withAlphaComponent(0.92) : canvas.withAlphaComponent(0.68)
      if isLight { glow = glow.map { $0.withAlphaComponent($0.alphaComponent * 0.35) } }
      muted = muted.blended(withFraction: 0.3, of: text) ?? muted
      surface = surface.withAlphaComponent(isLight ? 0.68 : 0.60)
      for path in [\Colors.secondary, \.strong, \.sunken] { self[keyPath: path] = text.withAlphaComponent((path == \.strong ? 0.11 : path == \.secondary ? 0.075 : 0.05) * (isLight ? 0.6 : 1)) }
      border = text.withAlphaComponent(isLight ? 0.08 : 0.10)
      borderStrong = text.withAlphaComponent(isLight ? 0.14 : 0.20)
    }
  }
  nonisolated(unsafe) private static var light = crystal.light
  nonisolated(unsafe) private static var dark = crystal.dark
  static func set(tint: String, glass: Bool, font: String) {
    (light, dark) = tint == "mist" ? mist : tint == "quartz" ? quartz : crystal
    // Who asked the system for solid surfaces gets them here too.
    let system = NSWorkspace.shared, glass = glass && !system.accessibilityDisplayShouldReduceTransparency && !system.accessibilityDisplayShouldIncreaseContrast
    if glass { light.thin(); dark.thin() } else { light.flatten(); dark.flatten() }
    self.glass = glass
    family = font.split(separator: ",").lazy.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
      .first { NSFontManager.shared.availableMembers(ofFontFamily: $0)?.isEmpty == false }
  }
  /// Frosted, see-through surfaces; otherwise flat colours.
  nonisolated(unsafe) static private(set) var glass = true
  /// The chosen interface font, when this Mac has it.
  nonisolated(unsafe) static private(set) var family: String?

  private static func hex(_ value: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: alpha)
  }
  private static func color(_ path: @escaping @Sendable (Colors) -> NSColor) -> NSColor { NSColor(name: nil) { path($0.isDark ? dark : light) } }
  private static func color(_ light: NSColor, _ dark: NSColor) -> NSColor { NSColor(name: nil) { $0.isDark ? dark : light } }

  /// Behind everything.
  static var canvas: NSColor { color { $0.canvas } }
  static var sidebar: NSColor { color { $0.sidebar } }
  /// Over the canvas wherever something is read: only the sidebar and what floats are see-through.
  static var calm: NSColor { color { $0.isLight ? NSColor.white.withAlphaComponent(0.62) : ($0.canvas.blended(withFraction: 0.5, of: $0.surface) ?? $0.canvas).withAlphaComponent(0.86) } }
  /// Pages other than a terminal.
  static var content: NSColor { color { $0.surface } }
  static var raised: NSColor { color { $0.raised } }
  static var popover: NSColor { color { $0.popover } }
  static var sunken: NSColor { color { $0.sunken } }
  static var secondary: NSColor { color { $0.secondary } }
  static var strong: NSColor { color { $0.strong } }
  static var border: NSColor { color { $0.border } }
  static var borderStrong: NSColor { color { $0.borderStrong } }
  static var text: NSColor { color { $0.text } }
  static var muted: NSColor { color { $0.muted } }
  static var accent: NSColor { color { $0.accent } }
  static var accentHover: NSColor { color { $0.accentHover } }
  static var onAccent: NSColor { color { $0.onAccent } }
  static var accentSoft: NSColor { color { $0.accentSoft } }
  static func glow(_ index: Int) -> NSColor { color { $0.glow[index] } }

  /// The outline of the floating surfaces, and the fill of what is selected on them.
  static var edge: NSColor { glass ? glassEdge : border }
  private static let glassEdge = color(hex(0xffffff, 0.78), hex(0xffffff, 0.11))
  static let pill = color(hex(0xffffff, 0.92), hex(0xffffff, 0.11))
  static let shine = color(hex(0xffffff, 0.92), hex(0xffffff, 0.14))
  static let hairline = color(hex(0x0f172a, 0.075), hex(0xffffff, 0.085))
  static let field = color(hex(0x141820, 0.05), hex(0xeceef3, 0.05))
  /// The panel beside the conversation: a lighter sheet on white glass, never a grey one.
  static var panel: NSColor { glass ? whitePanel : field }
  private static let whitePanel = color(hex(0xffffff, 0.55), hex(0xeceef3, 0.05))
  static let hover = color(hex(0x141820, 0.07), hex(0xeceef3, 0.08))
  static let scrim = color(hex(0x141820, 0.18), hex(0x050810, 0.5))
  static let green = color(hex(0x16794c), hex(0x5fd19a))
  /// Conversations.
  static var bubble: NSColor { color { $0.accent.withAlphaComponent($0.isLight ? 0.09 : 0.13) } }
  static var onBubble: NSColor { color { $0.text.blended(withFraction: $0.isLight ? 0.2 : 0.12, of: $0.accent) ?? $0.text } }
  static var composer: NSColor { glass ? glassComposer : color { $0.isLight ? $0.surface : $0.surface.blended(withFraction: 0.62, of: $0.raised) ?? $0.surface } }
  /// Text that scrolls beneath is a shimmer, not a smudge.
  private static var glassComposer: NSColor { color { $0.raised.withAlphaComponent($0.isLight ? 0.72 : 0.78) } }
  static let block = color(hex(0x141820, 0.04), hex(0xeceef3, 0.04))
  static let codeKeyword = color(hex(0x8450b0), hex(0xd4a4fa))
  static let codeString = color(hex(0x297646), hex(0x98cf9e))
  static let codeName = color(hex(0x245dab), hex(0x94bdf5))
  static let codeNumber = color(hex(0x995522), hex(0xeeb576))
  static let added = color(hex(0x146c43), hex(0x72dbaa))
  static let addedFill = color(hex(0xe3f6ec), hex(0x163326))
  static let removed = color(hex(0xb4232c), hex(0xf599a0))
  static let removedFill = color(hex(0xfdecec), hex(0x3b1f24))
  static let yellow = color(hex(0x9a5d0e), hex(0xf0b45a))
  static let red = color(hex(0xc03535), hex(0xf08080))
  /// Kinds of files.
  static let filePink = color(hex(0xab4a79), hex(0xe6a0c4))
  static let fileRust = color(hex(0xba583b), hex(0xe89579))
  static let fileBlue = color(hex(0x387ba2), hex(0x80b8dc))
  static let fileGold = color(hex(0x926931), hex(0xdbb474))
  /// The terminal's own background, from Ghostty/config.
  static let terminal = hex(0x16171a)

  private static let crystal = (
    light: Colors(canvas: hex(0xeaeff6), sidebar: hex(0xf7f9fd, 0.68), raised: hex(0xffffff), popover: hex(0xf7f9fc), surface: hex(0xffffff), sunken: hex(0xeef1f6), secondary: hex(0xeef2f8), strong: hex(0xe5ebf7),
      border: hex(0xdce2ec), borderStrong: hex(0xc4cddc), text: hex(0x141820), muted: hex(0x525b6b), accent: hex(0x2d5bd0), accentHover: hex(0x244db8), onAccent: hex(0xffffff), accentSoft: hex(0xe6edfc),
      glow: [hex(0xd4e2f8, 0.72), hex(0xe2eaf6, 0.78)]),
    dark: Colors(canvas: hex(0x0b0d11), sidebar: hex(0x1a1d24, 0.58), raised: hex(0x242834), popover: hex(0x242834), surface: hex(0x16181e), sunken: hex(0x12141a), secondary: hex(0x232732), strong: hex(0x2a2f3c),
      border: hex(0x2b2f3b), borderStrong: hex(0x3e4454), text: hex(0xeceef3), muted: hex(0x9aa2b1), accent: hex(0x8eaeff), accentHover: hex(0xa6c0ff), onAccent: hex(0x0b1b42), accentSoft: hex(0x8eaeff, 0.13),
      glow: [hex(0x789be1, 0.08), hex(0x91aad2, 0.05)]))
  private static let mist = (
    light: Colors(canvas: hex(0xececf5), sidebar: hex(0xf6f6fd, 0.66), raised: hex(0xffffff), popover: hex(0xf6f6fd), surface: hex(0xffffff), sunken: hex(0xeef1f6), secondary: hex(0xefeff8), strong: hex(0xe6e5f6),
      border: hex(0xdce2ec), borderStrong: hex(0xc4cddc), text: hex(0x141820), muted: hex(0x525b6b), accent: hex(0x5248d4), accentHover: hex(0x4339bf), onAccent: hex(0xffffff), accentSoft: hex(0xe9e8fc),
      glow: [hex(0xd6d6f8, 0.72), hex(0xe2e0f8, 0.65)]),
    dark: Colors(canvas: hex(0x0c0b12), sidebar: hex(0x1b1a25, 0.58), raised: hex(0x252433), popover: hex(0x252433), surface: hex(0x17161f), sunken: hex(0x121119), secondary: hex(0x22212f), strong: hex(0x2d2c3e),
      border: hex(0x2c2b3a), borderStrong: hex(0x403e52), text: hex(0xecebf4), muted: hex(0x9c9ab0), accent: hex(0xaba5ff), accentHover: hex(0xbeb9ff), onAccent: hex(0x18124d), accentSoft: hex(0xaba5ff, 0.13),
      glow: [hex(0x8078eb, 0.085), hex(0x918ad2, 0.05)]))
  private static let quartz = (
    light: Colors(canvas: hex(0xf1ece8), sidebar: hex(0xfaf6f3, 0.68), raised: hex(0xffffff), popover: hex(0xfaf6f3), surface: hex(0xffffff), sunken: hex(0xeef1f6), secondary: hex(0xf4efea), strong: hex(0xefe6e0),
      border: hex(0xdce2ec), borderStrong: hex(0xc4cddc), text: hex(0x1d1815), muted: hex(0x6c615a), accent: hex(0x9e4b3b), accentHover: hex(0x873e30), onAccent: hex(0xffffff), accentSoft: hex(0xf8e8e4),
      glow: [hex(0xf0e0d6, 0.68), hex(0xeee4dc, 0.72)]),
    dark: Colors(canvas: hex(0x110e0d), sidebar: hex(0x201b19, 0.6), raised: hex(0x2b2422), popover: hex(0x2b2422), surface: hex(0x1b1716), sunken: hex(0x151110), secondary: hex(0x282220), strong: hex(0x332b28),
      border: hex(0x332b28), borderStrong: hex(0x473d39), text: hex(0xf1eae7), muted: hex(0xaba09b), accent: hex(0xefa898), accentHover: hex(0xf6bfb3), onAccent: hex(0x44160e), accentSoft: hex(0xefa898, 0.13),
      glow: [hex(0xd29480, 0.075), hex(0xbe9b87, 0.045)]))
}

extension View {
  /// Liquid Glass where the system has it, else a plain fill.
  @ViewBuilder func liquid(_ shape: some Shape, tint: NSColor? = nil, fill: NSColor, line: NSColor? = nil, presses: Bool = true) -> some View {
    if #available(macOS 26, *), Theme.glass { glassEffect(.regular.tint(tint.map { Color(nsColor: $0) }).interactive(presses), in: shape) }
    else { background(shape.fill(Color(tint ?? fill))).overlay { if let line { shape.stroke(Color(line)) } } }
  }
}

extension NSFont {
  /// The interface font.
  static func ui(ofSize size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
    let system = NSFont.systemFont(ofSize: size, weight: weight)
    guard let family = Theme.family else { return system }
    // AppKit counts weights from 0 to 15; 5 is regular.
    let level = weight.rawValue >= NSFont.Weight.bold.rawValue ? 9 : weight.rawValue >= NSFont.Weight.semibold.rawValue ? 8 : weight.rawValue >= NSFont.Weight.medium.rawValue ? 6 : 5
    return NSFontManager.shared.font(withFamily: family, traits: [], weight: level, size: size) ?? system
  }
}

extension NSAppearance { var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua } }

extension NSRect {
  /// A selected row or tab: a fill with light along its upper edge.
  func fillPill(radius: CGFloat) {
    let path = NSBezierPath(roundedRect: self, xRadius: radius, yRadius: radius)
    Theme.pill.setFill()
    path.fill()
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    Theme.shine.setStroke()
    let flipped = NSGraphicsContext.current?.isFlipped == true
    let line = NSBezierPath(roundedRect: insetBy(dx: 0.5, dy: 0.5).offsetBy(dx: 0, dy: flipped ? 0 : 0), xRadius: radius, yRadius: radius)
    let half = NSRect(x: minX, y: flipped ? minY : maxY - radius / 2, width: width, height: radius / 2)
    NSBezierPath(rect: half).addClip()
    line.stroke()
    NSGraphicsContext.restoreGraphicsState()
  }
}

/// A plain coloured box: the floating surfaces and lines. No drawing, no blur.
class Surface: NSView {
  var fill: NSColor { didSet { needsDisplay = true } }
  var line: NSColor?
  var radius: CGFloat
  init(_ fill: NSColor, line: NSColor? = nil, radius: CGFloat = 0) {
    self.fill = fill; self.line = line; self.radius = radius
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() {
    layer?.backgroundColor = fill.cgColor
    layer?.borderColor = line?.cgColor
    layer?.borderWidth = line == nil ? 0 : 1
    layer?.cornerRadius = radius
    layer?.cornerCurve = .continuous
  }
}

/// Real glass: it bends and blurs what is behind it. Before macOS 26 it only blurs.
final class Glass: NSView {
  private let effect: NSView
  var radius: CGFloat { didSet { shape() } }
  /// `outside` also shows what is behind the window.
  init(radius: CGFloat, tint: NSColor? = nil, outside: Bool = false) {
    self.radius = radius
    if #available(macOS 26, *), !outside {
      let glass = NSGlassEffectView()
      glass.tintColor = tint
      effect = glass
    } else {
      let blur = NSVisualEffectView()
      blur.material = outside ? .popover : .hudWindow
      blur.blendingMode = outside ? .behindWindow : .withinWindow
      blur.state = .active
      blur.wantsLayer = true
      effect = blur
    }
    super.init(frame: .zero)
    addSubview(effect)
    shape()
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  private func shape() {
    if #available(macOS 26, *), let glass = effect as? NSGlassEffectView { glass.cornerRadius = radius; return }
    effect.layer?.cornerRadius = radius
    effect.layer?.cornerCurve = .continuous
    effect.layer?.masksToBounds = radius > 0
  }
  override func layout() { super.layout(); effect.frame = bounds }
  /// A capsule behind small controls.
  static func capsule(_ height: CGFloat) -> Glass? { Theme.glass ? Glass(radius: height / 2) : nil }
  override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); effect.frame = bounds }
  /// It is only a background.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The window's background: two very soft lights on a flat colour.
final class Canvas: Surface {
  private let lights = [CAGradientLayer(), CAGradientLayer()]
  private static let places = [(CGPoint(x: 0.18, y: 0.08), CGPoint(x: 0.93, y: 0.73)), (CGPoint(x: 0.85, y: 0.9), CGPoint(x: 1.45, y: 1.5))]

  /// Lies on the lights, if they are to shine through.
  var over: CAShapeLayer? { didSet { if let over, Theme.glass { layer?.addSublayer(over); needsDisplay = true } } }
  init() {
    super.init(Theme.canvas)
    for (light, place) in zip(lights, Self.places) {
      light.type = .radial
      light.startPoint = place.0
      light.endPoint = place.1
      light.locations = [0, 0.65]
      light.actions = ["bounds": NSNull(), "position": NSNull(), "colors": NSNull()]
      layer?.addSublayer(light)
    }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override func updateLayer() {
    super.updateLayer()
    for (index, light) in lights.enumerated() {
      let color = Theme.glow(index).usingColorSpace(.sRGB) ?? .clear
      light.colors = [color.cgColor, color.withAlphaComponent(0).cgColor]
    }
    over?.fillColor = Theme.calm.cgColor
  }
  override func layout() { super.layout(); lights.forEach { $0.frame = bounds } }
  override var mouseDownCanMoveWindow: Bool { true }
}

/// An icon, a title, or both, with a background under the pointer.
final class IconButton: NSButton {
  private let run: () -> Void
  private let radius: CGFloat
  var icon: NSImage? { didSet { needsDisplay = true } }
  var label: String { didSet { needsDisplay = true } }
  var showsLabel = true { didSet { needsDisplay = true } }
  var tint: NSColor { didSet { needsDisplay = true } }
  var chosen = false { didSet { needsDisplay = true } }
  var leftAligned = false
  /// Shows that a menu opens.
  var opens = false
  private let textFont: NSFont
  private var hovering = false { didSet { needsDisplay = true } }

  /// `title` is drawn; `label` is spoken and shown as a tooltip.
  init(_ icon: String?, _ label: String, title: String = "", size: CGFloat = 15, font: NSFont = .ui(ofSize: 12), radius: CGFloat = 7, tint: NSColor = Theme.muted, action: @escaping () -> Void) {
    run = action
    self.icon = icon.map { Icon.image($0, size) }
    self.label = title
    self.radius = radius
    self.tint = tint
    textFont = font
    super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
    self.title = ""
    isBordered = false
    toolTip = label
    setAccessibilityLabel(label)
    refusesFirstResponder = true
    target = self
    self.action = #selector(fire)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  /// Acts after the answer: AppKit reports a failed press, whatever is returned, if the button is disabled by then.
  override func accessibilityPerformPress() -> Bool { guard isEnabled else { return false }; DispatchQueue.main.async { self.performClick(nil) }; return true }
  @objc private func fire() { run() }
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }

  private var ink: NSColor { (hovering && isEnabled) || chosen ? Theme.text : tint }
  private var text: NSAttributedString {
    NSAttributedString(string: showsLabel ? label : "", attributes: [.font: textFont, .foregroundColor: isEnabled ? ink : ink.withAlphaComponent(0.4)])
  }
  private var gap: CGFloat { icon != nil && showsLabel && !label.isEmpty ? 6 : 0 }
  var wantedWidth: CGFloat { ceil((icon?.size.width ?? 0) + gap + text.size().width) + 16 + (opens ? 18 : 0) }

  override func draw(_ rect: NSRect) {
    let box = bounds, round = min(radius, box.height / 2)
    if chosen { box.fillPill(radius: round) }
    else if hovering, isEnabled {
      (isHighlighted ? Theme.hover.withAlphaComponent(0.13) : Theme.hover).setFill()
      NSBezierPath(roundedRect: box, xRadius: round, yRadius: round).fill()
    }
    let text = text, size = text.size(), mark = icon?.size ?? .zero
    let total = mark.width + gap + size.width + (opens ? 18 : 0)
    var x = leftAligned ? 6 : ((box.width - total) / 2).rounded()
    if let icon { icon.drawTemplate(in: NSRect(x: x, y: ((box.height - mark.height) / 2).rounded(), width: mark.width, height: mark.height), ink, isEnabled ? 1 : 0.4) }
    x += mark.width + gap
    if size.width > 0 { text.draw(with: NSRect(x: x, y: ((box.height - size.height) / 2).rounded(), width: max(0, box.width - x - 4), height: size.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
    if opens { Icon.image("chevron-down", 13).drawTemplate(in: NSRect(x: x + size.width + 5, y: ((box.height - 13) / 2).rounded(), width: 13, height: 13), tint, isEnabled ? 1 : 0.4) }
  }
}

extension NSImage {
  /// Draws a template image in one colour.
  func drawTemplate(in rect: NSRect, _ color: NSColor, _ alpha: CGFloat = 1) {
    // A sign with colours of its own keeps them.
    if !isTemplate { return draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
    let tinted = NSImage(size: rect.size, flipped: false) { box in
      self.draw(in: box)
      color.set()
      box.fill(using: .sourceAtop)
      return true
    }
    tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
  }
}
