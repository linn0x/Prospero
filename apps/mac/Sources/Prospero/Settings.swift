import ProsperoKit
import ServiceManagement
import SwiftUI

extension Color { init(_ color: NSColor) { self.init(nsColor: color) } }

/// The settings, in place of the sessions as in the old app.
struct SettingsPage: View {
  enum Category: String, CaseIterable {
    case general, appearance, terminal, runtime
    var title: String {
      switch self {
      case .general: L("General", "通用")
      case .appearance: L("Appearance", "外观")
      case .terminal: L("Terminal", "终端")
      case .runtime: L("Runtime", "运行时")
      }
    }
    var about: String {
      switch self {
      case .general: L("Startup behavior and language for this Mac.", "启动行为与这台设备的界面语言。")
      case .appearance: L("The theme and its colours.", "调整主题与色调。")
      case .terminal: L("Applies to every open terminal at once.", "立即应用到所有打开的终端。")
      case .runtime: L("The background service that keeps your sessions.", "保存和运行会话的后台服务。")
      }
    }
    var icon: String { switch self { case .general: "settings-2"; case .appearance: "palette"; case .terminal: "terminal"; case .runtime: "server" } }
  }

  static func make(_ model: WindowModel) -> NSView {
    let view = NSHostingView(rootView: SettingsPage(model: model, app: model.app))
    view.sizingOptions = []
    view.safeAreaRegions = []
    return view
  }

  let model: WindowModel
  let app: AppModel
  @State private var atLogin = SMAppService.mainApp.status == .enabled
  @State private var loginError: String?

  private var category: Category { model.settings ?? .general }
  private func binding<Value: Equatable>(_ path: WritableKeyPath<Preferences.Values, Value>, _ changed: @escaping () -> Void = {}) -> Binding<Value> {
    Binding { app.preferences.values[keyPath: path] } set: { if app.preferences.values[keyPath: path] != $0 { app.preferences.values[keyPath: path] = $0; changed() } }
  }

  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 3) {
        ForEach(Category.allCases, id: \.self) { item in CategoryButton(item: item, chosen: item == category) { model.settings = item } }
        Spacer()
      }
      .padding(.vertical, 14).padding(.horizontal, 10).frame(width: 168)
      Rectangle().fill(Color(Theme.hairline)).frame(width: 1)
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Text(category.title).font(.system(size: 17, weight: .semibold))
          Text(category.about).font(.system(size: 12)).foregroundStyle(Color(Theme.muted)).padding(.top, 5).padding(.bottom, 14)
          line
          switch category {
          case .general: general
          case .appearance: appearance
          case .terminal: terminal
          case .runtime: runtime
          }
        }
        .frame(maxWidth: 760, alignment: .leading).padding(EdgeInsets(top: 20, leading: 26, bottom: 32, trailing: 26))
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .foregroundStyle(Color(Theme.text)).tint(Color(Theme.accent))
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private var line: some View { Rectangle().fill(Color(Theme.hairline)).frame(height: 1) }

  private func row(_ title: String, _ about: String, @ViewBuilder _ control: () -> some View) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 20) {
        VStack(alignment: .leading, spacing: 5) {
          Text(title).font(.system(size: 14))
          Text(about).font(.system(size: 12)).foregroundStyle(Color(Theme.muted)).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        control().labelsHidden()
      }
      .padding(.vertical, 12)
      line
    }
  }

  @ViewBuilder private var general: some View {
    row(L("Start the background service", "启动本地服务"), L("Start it when Prospero opens, and again if it stops.", "打开 Prospero 时自动启动会话服务，意外停止后也会重新启动。")) {
      Toggle("", isOn: binding(\.startsDaemon)).toggleStyle(Switch(name: L("Start the background service", "启动本地服务")))
    }
    row(L("Keep running in the background", "在后台运行"), L("Prospero stays in the menu bar after you close its window.", "关闭窗口后，Prospero 继续在后台运行。")) {
      Toggle("", isOn: binding(\.keepsRunning)).toggleStyle(Switch(name: L("Keep running in the background", "在后台运行")))
    }
    row(L("Open at login", "开机启动"), loginError ?? L("Open Prospero after you log in.", "登录系统后自动打开 Prospero。")) {
      Toggle("", isOn: Binding { atLogin } set: { on in
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; loginError = nil } catch { loginError = error.localizedDescription }
        atLogin = SMAppService.mainApp.status == .enabled
      }).toggleStyle(Switch(name: L("Open at login", "开机启动")))
    }
    row(L("Language", "界面语言"), L("Kept on this Mac.", "语言选择保存在这台设备上。")) {
      Choice(value: binding(\.language) { app.appearanceChanged(rebuild: true) }, options: [("zh", "中文"), ("en", "English")], width: 140)
    }
  }

  @ViewBuilder private var appearance: some View {
    row(L("Theme", "主题"), L("Applies to every window at once.", "立即应用于侧栏、面板和窗口。")) {
      Choice(value: binding(\.theme) { app.appearanceChanged(rebuild: false) }, options: [("system", L("System", "跟随系统")), ("light", L("Light", "浅色")), ("dark", L("Dark", "深色"))], width: 140)
    }
    row(L("Tint", "色调"), L("The background and accent colours.", "切换底色与主题强调色。")) {
      Choice(value: binding(\.tint) { app.appearanceChanged(rebuild: true) }, options: [("crystal", L("Crystal", "纯净冰透")), ("mist", L("Mist Indigo", "薄雾靛蓝")), ("quartz", L("Warm Quartz", "暖石英"))], width: 140)
    }
  }

  @ViewBuilder private var terminal: some View {
    row(L("Font size", "字号"), L("From 8 to 48.", "8–48 之间的整数。")) {
      HStack(spacing: 8) {
        IconStep(icon: "chevron-down", name: L("Smaller", "减小")) { size(-1) }
        Text(String(Int(app.preferences.values.terminalFontSize))).font(.system(size: 13).monospacedDigit()).frame(width: 26)
        IconStep(icon: "chevron-up", name: L("Larger", "增大")) { size(1) }
      }
    }
  }
  private func size(_ step: Double) {
    app.preferences.values.terminalFontSize = min(48, max(8, app.preferences.values.terminalFontSize + step))
    app.windows.forEach { $0.setTerminalFont(app.preferences.values.terminalFontSize) }
  }

  @ViewBuilder private var runtime: some View {
    let online = app.store.link == .online
    row("Daemon", app.daemonProblem ?? app.daemonStatus) {
      Button(online ? L("Restart", "重启") : L("Start", "启动")) { if online { app.restartDaemon() } else { app.startDaemon() } }
        .buttonStyle(PillStyle(prominent: !online))
    }
    Text(L("Sessions keep running while the service restarts.", "重启服务时，正在运行的会话不会中断。")).font(.system(size: 12)).foregroundStyle(Color(Theme.muted)).padding(.top, 14)
  }
}

private struct CategoryButton: View {
  let item: SettingsPage.Category
  let chosen: Bool
  let action: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Image(nsImage: Icon.image(item.icon, 18))
        Text(item.title).font(.system(size: 13, weight: chosen ? .medium : .regular))
        Spacer(minLength: 0)
      }
      .foregroundStyle(Color(chosen || hovering ? Theme.text : Theme.muted))
      .padding(.horizontal, 12).frame(height: 33)
      .background {
        if chosen { Capsule().fill(Color(Theme.pill)).overlay(Capsule().strokeBorder(Color(Theme.hairline))).shadow(color: .black.opacity(0.1), radius: 2, y: 1) }
        else if hovering { Capsule().fill(Color(Theme.hover)) }
      }
      .contentShape(Capsule())
    }
    .buttonStyle(.plain).onHover { hovering = $0 }
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }
}

private struct IconStep: View {
  let icon, name: String
  let action: () -> Void
  var body: some View {
    Button(action: action) { Image(nsImage: Icon.image(icon, 14)).frame(width: 26, height: 26).background(RoundedRectangle(cornerRadius: 8).fill(Color(Theme.secondary))) }
      .buttonStyle(.plain).help(name).accessibilityLabel(name)
  }
}

// MARK: Controls shared by the forms

struct Switch: ToggleStyle {
  let name: String
  func makeBody(configuration: Configuration) -> some View {
    let on = configuration.isOn
    return Button { configuration.isOn.toggle() } label: {
      Capsule().fill(Color(on ? Theme.accent : Theme.strong)).overlay(Capsule().strokeBorder(Color(on ? Theme.accent : Theme.borderStrong)))
        .overlay(alignment: on ? .trailing : .leading) { Circle().fill(Color(on ? Theme.onAccent : Theme.muted)).frame(width: 16, height: 16).padding(3) }
        .frame(width: 40, height: 22).animation(.easeOut(duration: 0.12), value: on)
    }
    .buttonStyle(.plain).accessibilityLabel(name).accessibilityValue(on ? L("On", "开") : L("Off", "关"))
  }
}

struct PillStyle: ButtonStyle {
  var prominent = false
  func makeBody(configuration: Configuration) -> some View { Shape(configuration: configuration, prominent: prominent) }
  private struct Shape: View {
    let configuration: Configuration
    let prominent: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
      configuration.label.font(.system(size: 14, weight: .medium)).lineLimit(1)
        .foregroundStyle(Color(prominent ? Theme.onAccent : Theme.text))
        .padding(.horizontal, 14).frame(height: 32)
        .background(Capsule().fill(Color(prominent ? (hovering ? Theme.accentHover : Theme.accent) : (hovering ? Theme.strong : Theme.secondary))))
        .overlay { if !prominent { Capsule().strokeBorder(Color(Theme.borderStrong)) } }
        .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45).contentShape(Capsule()).onHover { hovering = $0 }
    }
  }
}

/// A pop-up menu drawn as a field.
struct Choice<Value: Hashable>: View {
  @Binding var value: Value
  let options: [(Value, String)]
  var width: CGFloat?
  var name = ""
  var body: some View {
    Menu {
      Picker(name, selection: $value) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }.pickerStyle(.inline).labelsHidden()
    } label: {
      HStack(spacing: 6) {
        Text(options.first { $0.0 == value }?.1 ?? "").font(.system(size: 14)).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        Image(nsImage: Icon.image("chevron-down", 15)).foregroundStyle(Color(Theme.muted))
      }
      .foregroundStyle(Color(Theme.text)).padding(.leading, 10).padding(.trailing, 8)
      .frame(width: width, height: 32).frame(maxWidth: width == nil ? .infinity : nil)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(Theme.borderStrong).opacity(0.3)))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(Theme.borderStrong)))
      .contentShape(Rectangle())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    .accessibilityLabel(name).accessibilityValue(options.first { $0.0 == value }?.1 ?? "")
  }
}
