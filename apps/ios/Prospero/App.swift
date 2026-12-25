import ProsperoKit
import SwiftUI

@main struct ProsperoApp: App {
  @State private var model: AppModel

  init() {
    let arguments = ProcessInfo.processInfo.arguments, defaults = UserDefaults.standard
    // For tests, which start from nothing and pair without a camera.
    let fresh = arguments.contains("--fresh")
    let vault: any RemoteVault = fresh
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
    _model = State(initialValue: model)
  }

  var body: some Scene {
    WindowGroup { RootView().environment(model) }
  }
}
