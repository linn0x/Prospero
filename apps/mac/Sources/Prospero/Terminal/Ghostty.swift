import AppKit
import GhosttyC

/// The process-wide Ghostty runtime. All calls are made on the main thread.
@MainActor
final class Ghostty {
  static let shared = Ghostty()
  private(set) var app: ghostty_app_t?
  private var config: ghostty_config_t?

  private init() {
    guard let resources = Self.resources else { return }
    setenv("GHOSTTY_RESOURCES_DIR", resources.appendingPathComponent("ghostty").path, 1)
    guard ghostty_init(0, nil) == GHOSTTY_SUCCESS else { return }
    config = Self.configuration(Self.fonts)
    var runtime = ghostty_runtime_config_s()
    runtime.wakeup_cb = { _ in DispatchQueue.main.async { MainActor.assumeIsolated { Ghostty.shared.tick() } } }
    runtime.action_cb = { _, target, action in
      // Ghostty performs surface actions from the main thread's tick.
      MainActor.assumeIsolated { Ghostty.perform(action, on: target) }
    }
    runtime.read_clipboard_cb = { userdata, _, state in
      MainActor.assumeIsolated { TerminalView.from(userdata)?.completePaste(state) ?? false }
    }
    runtime.confirm_read_clipboard_cb = { userdata, text, state, request in
      let text = text.map { String(cString: $0) } ?? ""
      MainActor.assumeIsolated { TerminalView.from(userdata)?.confirmPaste(text, state: state, request: request) }
    }
    runtime.write_clipboard_cb = { _, _, contents, count, _ in
      guard let contents else { return }
      for item in UnsafeBufferPointer(start: contents, count: count) where String(cString: item.mime) == "text/plain" {
        let text = String(cString: item.data)
        // A program's own copy request can arrive from Ghostty's IO thread.
        DispatchQueue.main.async { NSPasteboard.shared.clearContents(); NSPasteboard.shared.setString(text, forType: .string) }
        return
      }
    }
    runtime.close_surface_cb = { _, _ in }
    app = ghostty_app_new(&runtime, config)
  }

  /// Families by order of preference, before the first terminal opens.
  static var fonts = ""
  static var mouseSelects = false
  /// Named in every configuration, or a new one would put terminals back to the size in the file.
  static var size = 14.0

  private static func configuration(_ fonts: String) -> ghostty_config_t? {
    guard let resources else { return nil }
    let config = ghostty_config_new()
    ghostty_config_load_file(config, resources.appendingPathComponent("terminal.conf").path)
    var lines = "font-size = \(size)\n" + (mouseSelects ? "mouse-reporting = false\n" : "")
    var names = fonts.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.contains(where: \.isNewline) }
    if names.isEmpty { names = ["Menlo"] }
    // Left to itself the terminal looks up each Chinese character alone and mixes
    // Song, Kai and Hei in one line; one family after the user's own keeps them alike.
    if !names.contains("PingFang SC") { names.append("PingFang SC") }
    if !names.isEmpty {
      // An empty value forgets the fonts named before it.
      lines += (["font-family = \"\""] + names.map { "font-family = \"\($0.replacingOccurrences(of: "\"", with: ""))\"" }).joined(separator: "\n") + "\n"
    }
    if !lines.isEmpty {
      let file = FileManager.default.temporaryDirectory.appendingPathComponent("prospero-terminal-\(getpid()).conf")
      if (try? Data(lines.utf8).write(to: file, options: .atomic)) != nil {
        ghostty_config_load_file(config, file.path)
        try? FileManager.default.removeItem(at: file)
      }
    }
    ghostty_config_finalize(config)
    return config
  }

  /// Applies to every open terminal; each keeps its font size.
  func setFonts(_ fonts: String) {
    Self.fonts = fonts
    renew()
  }
  func setMouse(selects: Bool) {
    Self.mouseSelects = selects
    renew()
  }
  private func renew() {
    guard let app, let next = Self.configuration(Self.fonts) else { return }
    ghostty_app_update_config(app, next)
    if let config { ghostty_config_free(config) }
    config = next
  }

  private static var resources: URL? {
    if let path = ProcessInfo.processInfo.environment["PROSPERO_MAC_RESOURCES"] { return URL(fileURLWithPath: path) }
    return Bundle.main.resourceURL
  }

  private func tick() { if let app { ghostty_app_tick(app) } }

  private static func perform(_ action: ghostty_action_s, on target: ghostty_target_s) -> Bool {
    guard target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface,
      let view = TerminalView.from(ghostty_surface_userdata(surface)) else { return false }
    switch action.tag {
    case GHOSTTY_ACTION_SET_TITLE, GHOSTTY_ACTION_SET_TAB_TITLE:
      let value = action.tag == GHOSTTY_ACTION_SET_TITLE ? action.action.set_title.title : action.action.set_tab_title.title
      view.setProgramTitle(value.map { String(cString: $0) } ?? "")
      return true
    case GHOSTTY_ACTION_RING_BELL:
      view.ringBell()
      return true
    case GHOSTTY_ACTION_MOUSE_SHAPE:
      view.setCursor(action.action.mouse_shape)
      return true
    case GHOSTTY_ACTION_OPEN_URL:
      let raw = action.action.open_url
      guard let bytes = raw.url else { return true }
      let text = String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(raw.len)), as: UTF8.self)
      if let url = URL(string: text), ["http", "https", "mailto"].contains(url.scheme?.lowercased()) {
        NSWorkspace.shared.open(url)
      }
      return true
    case GHOSTTY_ACTION_SEARCH_TOTAL:
      view.found(total: Int(action.action.search_total.total))
      return true
    case GHOSTTY_ACTION_SEARCH_SELECTED:
      view.found(selected: Int(action.action.search_selected.selected))
      return true
    case GHOSTTY_ACTION_START_SEARCH, GHOSTTY_ACTION_END_SEARCH: return true
    case GHOSTTY_ACTION_SCROLLBAR, GHOSTTY_ACTION_READONLY: return true
    default: return false
    }
  }
}
