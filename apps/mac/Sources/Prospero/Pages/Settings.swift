import ProsperoKit
import ServiceManagement
import SwiftUI

extension Color { init(_ color: NSColor) { self.init(nsColor: color) } }

@MainActor
private func binding<Value: Equatable>(_ app: AppModel, _ path: WritableKeyPath<Preferences.Values, Value>, _ changed: @escaping @MainActor () -> Void = {}) -> Binding<Value> {
  Binding { app.preferences.values[keyPath: path] } set: { if app.preferences.values[keyPath: path] != $0 { app.preferences.values[keyPath: path] = $0; changed() } }
}

struct GeneralPage: View {
  let app: AppModel
  @State private var atLogin = SMAppService.mainApp.status == .enabled
  @State private var loginError: String?
  var body: some View {
    PageHeader(title: L("General", "通用"))
    Section(L("Startup", "启动")) {
      SettingRow(title: L("Open at login", "开机启动"), about: loginError ?? "") {
        Toggle("", isOn: Binding { atLogin } set: { login($0) }).toggleStyle(Switch(name: L("Open at login", "开机启动")))
        if loginError != nil { Button(L("Try Again", "重试")) { login(!atLogin) }.buttonStyle(PillStyle(small: true)) }
      }
      SettingRow(title: L("Start the background service", "启动后台服务"), about: L("With Prospero, and again if it stops by itself.", "打开 Prospero 时自动启动，意外停止后也会重新启动。")) {
        Toggle("", isOn: binding(app, \.startsDaemon)).toggleStyle(Switch(name: L("Start the background service", "启动后台服务")))
      }
      SettingRow(title: L("Keep running in the menu bar", "关闭窗口后保留在菜单栏")) {
        Toggle("", isOn: binding(app, \.keepsRunning)).toggleStyle(Switch(name: L("Keep running in the menu bar", "关闭窗口后保留在菜单栏")))
      }
    }
    Section {
      SettingRow(title: L("Language", "界面语言")) {
        Choice(value: binding(app, \.language) { app.appearanceChanged(rebuild: true) }, options: [("zh", "中文"), ("en", "English")], width: 130, name: L("Language", "界面语言"))
      }
    }
  }
}

private extension GeneralPage {
  func login(_ on: Bool) {
    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; loginError = nil } catch { loginError = error.localizedDescription }
    atLogin = SMAppService.mainApp.status == .enabled
  }
}

struct AppearancePage: View {
  let app: AppModel
  @State private var sliding: Double?
  var body: some View {
    let size = Int(sliding ?? app.preferences.values.conversationFontSize)
    PageHeader(title: L("Appearance", "外观"))
    Section(L("Theme", "主题")) {
      SettingRow(title: L("Light or dark", "明暗")) {
        Choice(value: binding(app, \.theme) { app.appearanceChanged(rebuild: false) }, options: [("system", L("System", "跟随系统")), ("light", L("Light", "浅色")), ("dark", L("Dark", "深色"))], width: 130, name: L("Light or dark", "明暗"))
      }
      SettingRow(title: L("Tint", "色调")) {
        Choice(value: binding(app, \.tint) { app.appearanceChanged(rebuild: true) }, options: [("crystal", L("Crystal", "纯净冰透")), ("mist", L("Mist Indigo", "薄雾靛蓝")), ("quartz", L("Warm Quartz", "暖石英"))], width: 130, name: L("Tint", "色调"))
      }
      SettingRow(title: L("Frosted glass", "毛玻璃")) {
        Toggle("", isOn: binding(app, \.glass) { app.appearanceChanged(rebuild: true) }).toggleStyle(Switch(name: L("Frosted glass", "毛玻璃")))
      }
    }
    Section(L("Text", "文字")) {
      SettingRow(title: L("Interface font", "界面字体")) {
        FontField(name: L("Interface font", "界面字体"), prompt: L("System font", "系统默认"), saved: app.preferences.values.interfaceFont) {
          app.preferences.values.interfaceFont = $0
          app.appearanceChanged(rebuild: true)
        }
      }
      SettingRow(title: L("Conversation text size", "对话字号")) {
        HStack(spacing: 8) {
          if size != 16 { Button(L("Reset", "恢复默认")) { reading(16) }.buttonStyle(PillStyle(small: true)) }
          Slider(value: Binding { sliding ?? app.preferences.values.conversationFontSize } set: { sliding = $0.rounded() }, in: 13...24) { if !$0, let sliding { reading(sliding) } }
            .controlSize(.small).frame(width: 150).accessibilityLabel(L("Conversation text size", "对话字号")).accessibilityValue("\(size)")
          Text(String(size)).font(.ui(size: 13).monospacedDigit()).frame(width: 20, alignment: .trailing)
        }
      }
      Row {
        Text(L("Clear text, comfortable reading. Aa Bb 0123456789", "让文字清晰，让阅读自然。Aa Bb 0123456789")).font(.ui(size: CGFloat(size))).padding(.vertical, 6)
      }
    }
  }
  private func reading(_ size: Double) {
    app.preferences.values.conversationFontSize = size
    sliding = nil
    app.appearanceChanged(rebuild: true)
  }
}

struct TerminalPage: View {
  let app: AppModel
  var body: some View {
    PageHeader(title: L("Terminal", "终端"))
    Section(about: L("Applies to every open terminal at once. Separate fallback fonts with commas.", "立即应用到所有打开的终端。多个备用字体用逗号分隔。")) {
      SettingRow(title: L("Font", "字体")) {
        FontField(name: L("Font", "字体"), prompt: "Menlo", saved: app.preferences.values.terminalFont) {
          app.preferences.values.terminalFont = $0.isEmpty ? "Menlo" : $0
          Ghostty.shared.setFonts(app.preferences.values.terminalFont)
        }
      }
      SettingRow(title: L("Font size", "字号")) {
        HStack(spacing: 8) {
          IconStep(icon: "chevron-down", name: L("Smaller", "减小")) { size(-1) }
          Text(String(Int(app.preferences.values.terminalFontSize))).font(.ui(size: 13).monospacedDigit()).frame(width: 22)
          IconStep(icon: "chevron-up", name: L("Larger", "增大")) { size(1) }
        }
      }
      sample
    }
  }
  private var sample: some View {
    let size = app.preferences.values.terminalFontSize, family = app.preferences.values.terminalFont.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "Menlo"
    return Text("~/website $ git status\nOn branch main  0O 1lI {} => !=").font(.custom(family, fixedSize: size)).foregroundStyle(Color(white: 0.85)).lineLimit(2)
      .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color(Theme.terminal)).accessibilityLabel(L("Terminal sample", "终端示例"))
  }
  private func size(_ step: Double) {
    app.preferences.values.terminalFontSize = min(48, max(8, app.preferences.values.terminalFontSize + step))
    app.windows.forEach { $0.setTerminalFont(app.preferences.values.terminalFontSize) }
  }
}

/// Families by name. Saves only what this Mac can show.
private struct FontField: View {
  let name, prompt, saved: String
  let save: (String) -> Void
  @State private var text: String?
  @State private var unknown: String?
  var body: some View {
    VStack(alignment: .trailing, spacing: 4) {
      Field(name: name, text: Binding { text ?? saved } set: { text = $0; unknown = nil }, prompt: prompt, invalid: unknown != nil, limit: 200, commit: commit).frame(width: 220)
      if let unknown { Text(L("“\(unknown)” is not installed", "未安装“\(unknown)”")).font(.ui(size: 12)).foregroundStyle(Color(Theme.red)) }
    }
  }
  private func commit() {
    guard let text else { return }
    let names = text.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }.filter { !$0.isEmpty }
    unknown = names.first { NSFontManager.shared.availableMembers(ofFontFamily: $0)?.isEmpty != false }
    guard unknown == nil else { return }
    let next = names.joined(separator: ", ")
    self.text = nil
    if next != saved { save(next) }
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
  var small = false
  func makeBody(configuration: Configuration) -> some View { Shape(configuration: configuration, prominent: prominent, small: small) }
  private struct Shape: View {
    let configuration: Configuration
    let prominent, small: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
      configuration.label.font(.ui(size: small ? 12 : 13, weight: .medium)).lineLimit(1)
        .foregroundStyle(Color(prominent ? Theme.onAccent : Theme.text))
        .padding(.horizontal, small ? 10 : 14).frame(height: small ? 24 : 30)
        .liquid(Capsule(), tint: prominent ? (hovering ? Theme.accentHover : Theme.accent) : nil, fill: hovering ? Theme.strong : Theme.secondary, line: prominent ? nil : Theme.borderStrong)
        .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45).contentShape(Capsule()).onHover { hovering = $0 }
    }
  }
}

/// Two or three choices side by side.
struct Segments<Value: Hashable>: View {
  @Namespace private var space
  @Binding var value: Value
  let options: [(Value, String)]
  var body: some View {
    HStack(spacing: 2) {
      ForEach(options, id: \.0) { option in
        let on = option.0 == value
        Button { value = option.0 } label: {
          Text(option.1).font(.ui(size: 13, weight: on ? .medium : .regular)).foregroundStyle(Color(on ? Theme.text : Theme.muted)).frame(maxWidth: .infinity).frame(height: 26)
            .background { if on { thumb } }.contentShape(Rectangle())
        }
        // "Board 12" is "Board", with 12 in it.
        .buttonStyle(.plain).accessibilityLabel(option.1.replacing(/\ \d+$/, with: "")).accessibilityValue(option.1.firstMatch(of: /\ (\d+)$/).map { String($0.1) } ?? "").accessibilityAddTraits(on ? .isSelected : [])
      }
    }
    .padding(2).background(RoundedRectangle(cornerRadius: Theme.glass ? 15 : 8, style: .continuous).fill(Color(Theme.secondary)))
    .animation(.smooth(duration: 0.18), value: value)
  }
  @ViewBuilder private var thumb: some View {
    if Theme.glass { Color.clear.liquid(Capsule(), fill: Theme.strong, presses: false).matchedGeometryEffect(id: "thumb", in: space) }
    else { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(Theme.strong)) }
  }
}

/// A pop-up menu drawn as a field.
struct Choice<Value: Hashable>: View {
  @Binding var value: Value
  let options: [(Value, String)]
  /// More of them under a heading.
  var more: (title: String, options: [(Value, String)])?
  var width: CGFloat?
  var name = ""
  private var chosen: String { (options + (more?.options ?? [])).first { $0.0 == value }?.1 ?? "" }
  var body: some View {
    Menu {
      Picker(name, selection: $value) {
        ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        if let more { Section(more.title) { ForEach(more.options, id: \.0) { Text($0.1).tag($0.0) } } }
      }.pickerStyle(.inline).labelsHidden()
    } label: {
      HStack(spacing: 6) {
        Text(chosen).font(.ui(size: 13)).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        Image(nsImage: Icon.image("chevron-down", 15)).foregroundStyle(Color(Theme.muted))
      }
      .foregroundStyle(Color(Theme.text)).padding(.leading, 10).padding(.trailing, 8)
      .frame(width: width, height: 30).frame(maxWidth: width == nil ? .infinity : nil)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(Theme.borderStrong).opacity(0.3)))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(Theme.borderStrong)))
      .contentShape(Rectangle())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    .accessibilityLabel(name).accessibilityValue(chosen)
  }
}
