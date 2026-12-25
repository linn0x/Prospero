import ProsperoKit
import SwiftUI

struct SettingsScreen: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    @Bindable var model = model
    Form {
      Section("外观") {
        Picker("主题", selection: $model.settings.theme) {
          Text("跟随系统").tag(Settings.Theme.system); Text("浅色").tag(Settings.Theme.light); Text("深色").tag(Settings.Theme.dark)
        }
        VStack(alignment: .leading, spacing: 10) {
          Stepper("对话字号 \(Int(model.settings.chatSize))", value: $model.settings.chatSize, in: 12...22, step: 1)
          Text("修好了登录后的跳转，`npm test` 全部通过。").font(.system(size: model.settings.chatSize)).foregroundStyle(.secondary)
        }
      }
      Section("首页") {
        Picker("近期对话数量", selection: $model.settings.recentCount) { ForEach([3, 5, 8, 10], id: \.self) { Text("\($0)").tag($0) } }
      }
      Section {
        NavigationLink("空闲时") { RepliesEditor(title: "空闲时", lines: $model.settings.idleReplies, standard: Settings.defaultIdle) }
        NavigationLink("运行中") { RepliesEditor(title: "运行中", lines: $model.settings.busyReplies, standard: Settings.defaultBusy) }
      } header: { Text("快捷指令") } footer: { Text("显示在输入框上方，点一下就发送。") }
      Section {
        Button("设备管理", systemImage: "desktopcomputer") { dismiss(); Task { try? await Task.sleep(for: .milliseconds(350)); model.sheet = .hosts } }
      } footer: {
        Text("Prospero \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))")
      }
    }
    .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
  }
}

/// One line for each reply: at most 24, each at most 500 characters.
private struct RepliesEditor: View {
  var title: String
  @Binding var lines: [String]
  var standard: [String]
  @State private var text = ""

  var body: some View {
    Form {
      Section { TextEditor(text: $text).frame(minHeight: 220).font(.body) } footer: { Text("每行一条，最多 24 条。") }
      Section { Button("恢复默认") { text = standard.joined(separator: "\n") }.disabled(Self.parse(text) == standard) }
    }
    .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    .onAppear { text = lines.joined(separator: "\n") }
    .onChange(of: text) { lines = Self.parse(text) }
  }
  private static func parse(_ text: String) -> [String] {
    text.split(separator: "\n").map { String($0.trimmingCharacters(in: .whitespaces).prefix(500)) }.filter { !$0.isEmpty }.prefix(24).map { $0 }
  }
}
