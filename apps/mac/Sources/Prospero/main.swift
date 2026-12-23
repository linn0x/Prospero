import AppKit
import ProsperoKit

/// Spike shell: one window attached to one existing session. The workspace
/// replaces this file.
final class AppDelegate: NSObject, NSApplicationDelegate {
  var window: NSWindow!
  var terminal: TerminalView!

  func applicationDidFinishLaunching(_ notification: Notification) {
    let environment = ProcessInfo.processInfo.environment
    guard let home = environment["PROSPERO_RUST_HOME"], let session = environment["PROSPERO_ATTACH"] else {
      print("PROSPERO_RUST_HOME and PROSPERO_ATTACH are required"); return NSApp.terminate(nil)
    }
    let connection = URL(fileURLWithPath: home).appendingPathComponent("daemon/connection.json")
    terminal = TerminalView(session: session) {
      (try? Data(contentsOf: connection)).flatMap { try? JSONDecoder().decode(DaemonEndpoint.self, from: $0) }
    }
    terminal.onStatus = { print("[status]", $0) }
    let size = (environment["PROSPERO_WINDOW"] ?? "812x437").split(separator: "x").compactMap { Double($0) }
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size[0], height: size[1]),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    window.title = "Prospero"
    window.contentView = terminal
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(terminal)
    NSApp.activate(ignoringOtherApps: true)
    terminal.open()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

setvbuf(stdout, nil, _IOLBF, 0)
let delegate = AppDelegate()
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
