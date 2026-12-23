import AppKit
import ProsperoKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private var app: AppModel!

  func applicationDidFinishLaunching(_ notification: Notification) {
    let environment = ProcessInfo.processInfo.environment
    // Until migration exists this build must not touch the installed app's data.
    guard let home = environment["PROSPERO_RUST_HOME"], !home.isEmpty else {
      let alert = NSAlert()
      alert.messageText = "PROSPERO_RUST_HOME is not set"
      alert.informativeText = "The development build needs its own data folder. See apps/mac/README.md."
      alert.runModal()
      return NSApp.terminate(nil)
    }
    app = AppModel(home: URL(fileURLWithPath: home))
    app.applyAppearance()
    MainMenu.install()
    let saved = app.preferences.values.windows
    if let attach = environment["PROSPERO_ATTACH"] { return openOnly(attach, size: environment["PROSPERO_WINDOW"]) }
    (saved.isEmpty ? [WindowLayout()] : saved).forEach { app.openWindow($0) }
    app.start()
    NSApp.activate(ignoringOtherApps: true)
  }

  /// For perf/: one session in focus mode, at a fixed terminal size.
  private var opener: Watcher?
  private func openOnly(_ session: String, size: String?) {
    let window = app.openWindow()
    window.model.focusMode = true
    let size = (size ?? "812x437").split(separator: "x").compactMap { Double($0) }
    let around = ContentView.insets
    window.window?.setContentSize(NSSize(width: size[0] + around.left + around.right, height: size[1] + around.top + around.bottom))
    opener = Watcher { [app, weak self] in
      guard app!.store.sessions[session] != nil else { return }
      DispatchQueue.main.async { window.model.open(session); self?.opener?.stop() }
    }
    app.start()
    NSApp.activate(ignoringOtherApps: true)
  }

  @objc func newWindow(_ sender: Any?) {
    if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.isARepeat == true { return }
    let layout = WindowLayout()
    app.openWindow(layout).model.layout.workspace = app.windows.first?.model.layout.workspace
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if app.windows.isEmpty { app.showWindow() }
    return true
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !app.preferences.values.keepsRunning }
  func applicationWillTerminate(_ notification: Notification) { app?.stop() }
}

setvbuf(stdout, nil, _IOLBF, 0)
let delegate = AppDelegate()
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
