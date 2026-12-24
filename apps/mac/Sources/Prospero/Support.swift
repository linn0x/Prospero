import AppKit
import Observation

/// Picks the text for the user's language. English and Chinese ship today.
func L(_ english: String, _ chinese: String) -> String { Language.chinese ? chinese : english }
extension Int {
  /// "1 session", "2 sessions".
  func of(_ noun: String) -> String { "\(self) \(noun)\(self == 1 ? "" : "s")" }
}

enum Language {
  /// Set before the first window is made; a change rebuilds the windows.
  nonisolated(unsafe) static var chinese = true
  static func set(_ name: String) { chinese = (ProcessInfo.processInfo.environment["PROSPERO_LANGUAGE"] ?? name) != "en" }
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

extension NSView {
  func enclosing<T: NSView>(_ kind: T.Type) -> T? {
    var view: NSView? = self
    while let next = view { if let found = next as? T { return found }; view = next.superview }
    return nil
  }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
  private let run: () -> Void
  @MainActor init(_ title: String, icon: String? = nil, enabled: Bool = true, _ run: @escaping () -> Void) {
    self.run = run
    super.init(title: title, action: enabled ? #selector(fire) : nil, keyEquivalent: "")
    if let icon { image = Icon.image(icon, 15) }
    target = self
  }
  required init(coder: NSCoder) { fatalError("not used") }
  @objc private func fire() { run() }
}
