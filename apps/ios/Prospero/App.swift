import ProsperoKit
import SwiftUI

@main struct ProsperoApp: App {
  @UIApplicationDelegateAdaptor(AlertDelegate.self) private var delegate
  @State private var model: AppModel

  init() {
    let arguments = ProcessInfo.processInfo.arguments, defaults = UserDefaults.standard
    // For tests, which start from nothing and pair without a camera.
    let fresh = arguments.contains("--fresh")
    let vault: any RemoteVault = fresh || arguments.contains("--keep")
      ? FileVault(FileManager.default.temporaryDirectory.appendingPathComponent("prospero-test-vault"))
      : KeychainVault(service: "com.linn0x.prospero.remote.native")
    if fresh {
      if let bundle = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: bundle) }
      try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("prospero-test-vault"))
      defaults.set(true, forKey: "prospero.adoptedLegacy")
    }
    let model = AppModel(vault: vault, defaults: defaults)
    if let code = arguments.first(where: { $0.hasPrefix("--pair=") })?.dropFirst(7) { try? model.pair(code: String(code)) }
    if let tab = arguments.first(where: { $0.hasPrefix("--tab=") })?.dropFirst(6), let tab = HomeTab(rawValue: String(tab)) { model.tab = tab }
    if let theme = arguments.first(where: { $0.hasPrefix("--theme=") })?.dropFirst(8), let theme = Settings.Theme(rawValue: String(theme)) { model.settings.theme = theme }
    if let path = arguments.first(where: { $0.hasPrefix("--meter=") })?.dropFirst(8) { Meter.shared = Meter(String(path)) { [weak model] in "online=\(model?.computer?.isOnline == true) sessions=\(model?.computer?.sessions.count ?? 0) pages=\(model?.path.count ?? 0)" } }
    if !fresh && !arguments.contains("--keep") { SessionAlerts.shared.model = model }
    _model = State(initialValue: model)
  }

  var body: some Scene {
    WindowGroup { RootView().environment(model) }
  }
}

/// For measuring: when each frame came, written to the file a launch argument names. A frame that
/// comes late is the main thread being busy.
@MainActor final class Meter: NSObject {
  static var shared: Meter?
  private var lines = "", written = 0.0, state = ""
  private let file: FileHandle?
  private let probe: () -> String
  /// `probe` says where the app is; each change of it is written with its time, after `#`.
  init(_ path: String, probe: @escaping () -> String) {
    FileManager.default.createFile(atPath: path, contents: nil)
    file = FileHandle(forWritingAtPath: path)
    self.probe = probe
    super.init()
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    if sysctl(&name, 4, &info, &size, nil, 0) == 0 { lines += "# born \(Double(info.kp_proc.p_starttime.tv_sec) + Double(info.kp_proc.p_starttime.tv_usec) / 1e6)\n" }
    lines += "# made \(Date().timeIntervalSince1970)\n"
    CADisplayLink(target: self, selector: #selector(tick)).add(to: .main, forMode: .common)
  }
  @objc private func tick(_ link: CADisplayLink) {
    let now = Date().timeIntervalSince1970
    lines += "\(now)\n"
    let next = probe()
    if next != state { state = next; lines += "# \(next.replacing(" ", with: ",")) \(now)\n"; written = 0 }
    if now - written > 0.5 { written = now; file?.write(Data(lines.utf8)); lines = "" }
  }
}
