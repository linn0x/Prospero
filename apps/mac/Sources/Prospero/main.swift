import AppKit
import ProsperoKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private var app: AppModel!

  func applicationDidFinishLaunching(_ notification: Notification) {
    let environment = ProcessInfo.processInfo.environment
    // Only the packaged app uses the user's own data; other builds must name a folder.
    let packaged = Bundle.main.bundleIdentifier == "ai.prospero.desktop"
    let own = packaged ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Prospero Rust").path : nil
    guard let home = environment["PROSPERO_RUST_HOME"].flatMap({ $0.isEmpty ? nil : $0 }) ?? own else {
      let alert = NSAlert()
      alert.messageText = "PROSPERO_RUST_HOME is not set"
      alert.informativeText = "The development build needs its own data folder. See apps/mac/README.md."
      alert.runModal()
      return NSApp.terminate(nil)
    }
    // Two copies, of whatever version, would both run the Bots' work.
    if packaged, let other = NSRunningApplication.runningApplications(withBundleIdentifier: "ai.prospero.desktop").first(where: { $0 != .current && !$0.isTerminated }) {
      other.activate()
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
    #if BENCH
    if let out = environment["PROSPERO_TOOLS_BENCH"] { Task { await ToolsBench.run(app, out) } }
    #endif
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
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let files = app?.unsavedFiles ?? []
    if files.isEmpty { return .terminateNow }
    let alert = NSAlert()
    alert.messageText = L("Unsaved changes in \(files.count.of("file"))", "有 \(files.count) 个文件尚未保存")
    alert.informativeText = files.prefix(8).map(\.path).joined(separator: "\n") + (files.count > 8 ? "\n…" : "")
    alert.addButton(withTitle: L("Save All and Quit", "全部保存并退出"))
    alert.addButton(withTitle: L("Cancel", "取消"))
    alert.addButton(withTitle: L("Discard and Quit", "放弃修改并退出")).hasDestructiveAction = true
    switch alert.runModal() {
    case .alertThirdButtonReturn: return .terminateNow
    case .alertFirstButtonReturn:
      Task {
        var saved = true
        for file in files { let done = await file.save(); saved = saved && done }
        sender.reply(toApplicationShouldTerminate: saved)
      }
      return .terminateLater
    default: return .terminateCancel
    }
  }
  func applicationWillTerminate(_ notification: Notification) { app?.stop() }
}

setvbuf(stdout, nil, _IOLBF, 0)
let delegate = AppDelegate()
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
