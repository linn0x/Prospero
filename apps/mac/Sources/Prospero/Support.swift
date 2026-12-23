import AppKit
import Observation

/// Picks the text for the user's language. English and Chinese ship today.
func L(_ english: String, _ chinese: String) -> String { Language.chinese ? chinese : english }

enum Language {
  static let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
}

extension NSPasteboard {
  /// Tests use one of their own and leave the user's alone.
  @MainActor static let shared = ProcessInfo.processInfo.environment["PROSPERO_PASTEBOARD"].map { NSPasteboard(name: .init($0)) } ?? .general
}

/// Runs a closure now and again after anything observable that it read changes.
/// Several changes in one turn of the run loop cause one run.
@MainActor
final class Watcher {
  private let body: @MainActor () -> Void
  private var active = true

  init(_ body: @escaping @MainActor () -> Void) { self.body = body; run() }

  func stop() { active = false }

  private func run() {
    guard active else { return }
    withObservationTracking(body) { [weak self] in
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.run() } }
    }
  }
}

enum Theme {
  /// The terminal's own background, from Ghostty/config.
  static let terminal = NSColor(srgbRed: 0x16 / 255, green: 0x17 / 255, blue: 0x1a / 255, alpha: 1)
  static let content = NSColor(name: nil) { $0.isDark ? NSColor(srgbRed: 0x1b / 255, green: 0x1c / 255, blue: 0x20 / 255, alpha: 1) : .windowBackgroundColor }
  static let hover = NSColor.labelColor.withAlphaComponent(0.07)
  static let selection = NSColor.labelColor.withAlphaComponent(0.12)
}

extension NSAppearance { var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua } }

/// A borderless symbol button with a hover background.
final class IconButton: NSButton {
  private let run: () -> Void
  private var hovering = false { didSet { needsDisplay = true } }

  init(_ symbol: String, _ label: String, size: CGFloat = 13, action: @escaping () -> Void) {
    run = action
    super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 24))
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
      .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    isBordered = false
    imagePosition = .imageOnly
    contentTintColor = .secondaryLabelColor
    toolTip = label
    setAccessibilityLabel(label)
    refusesFirstResponder = true
    target = self
    self.action = #selector(fire)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  @objc private func fire() { run() }
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }
  override func draw(_ rect: NSRect) {
    if hovering { Theme.hover.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    super.draw(rect)
  }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
  private let run: () -> Void
  init(_ title: String, enabled: Bool = true, _ run: @escaping () -> Void) {
    self.run = run
    super.init(title: title, action: enabled ? #selector(fire) : nil, keyEquivalent: "")
    target = self
  }
  required init(coder: NSCoder) { fatalError("not used") }
  @objc private func fire() { run() }
}
