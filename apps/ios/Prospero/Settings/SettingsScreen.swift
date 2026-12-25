import ProsperoKit
import SwiftUI

/// The settings of the app: groups of cards under small grey titles, as the old page drew them.
struct SettingsScreen: View {
  @Environment(AppModel.self) private var model
  /// Read by the switcher of computers.
  @AppStorage("prospero.switchHaptics") private var switchHaptics = true
  @State private var editing = false
  @State private var idle = ""
  @State private var busy = ""
  @FocusState private var typing: Bool

  var body: some View {
    @Bindable var model = model
    let computers = model.computers.list
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        Text("外观、阅读字号、常用设备与快捷指令统一在此配置。").font(.system(size: 12)).lineSpacing(4).foregroundStyle(Theme.textDim).padding(.horizontal, 3)

        group("设备管理 · \(computers.count)", note: computers.isEmpty ? nil : "点击已配对设备可编辑直连地址、端口与 Relay。") {
          link("添加设备", "扫码或输入 IP 与配对码连接一台电脑", "plus", last: computers.isEmpty) { model.push(.pair(manual: false)) }
          ForEach(computers) { paired in device(paired, last: paired.id == computers.last?.id) }
        }

        group("外观", note: "立即应用到整个应用；跟随系统会自动切换浅色与深色。") {
          options(Settings.Theme.allCases, selection: $model.settings.theme) { ["system": "跟随系统", "light": "浅色", "dark": "深色"][$0.rawValue] ?? $0.rawValue }
        }

        group("对话阅读", note: "正文、代码、公式和输入文字同步调整；终端保留独立字号。") { font }

        group("首页近期对话数量", note: "仅控制最近记录展示条数，不会删除历史会话。") {
          options([3, 5, 8, 10], selection: $model.settings.recentCount) { "\($0)" }
        }

        group("操作反馈", note: nil) {
          HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
              Text("设备切换震动").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
              Text("长按进入快速切换、滑过设备时提供轻微反馈").font(.system(size: 11)).lineSpacing(3).foregroundStyle(Theme.textFaint)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Toggle("设备切换震动", isOn: $switchHaptics).labelsHidden().tint(Theme.accent)
          }.padding(14).frame(minHeight: 72)
        }

        group("快捷指令", note: editing ? "每行一条，留空可隐藏该组。最多 24 条，每条最多 500 字。点按指令会直接发送。" : nil) { replies }

      }
      .padding(.horizontal, Theme.Space.lg).padding(.top, 20).padding(.bottom, 40)
      .frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.interactively)
    .background(Theme.bg)
    .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
  }

  // MARK: Pieces

  private func group<Content: View>(_ title: String, note: String?, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textDim).padding(.horizontal, 3)
      VStack(spacing: 0) { content() }
        .frame(maxWidth: .infinity)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
      if let note { Text(note).font(.system(size: 11)).lineSpacing(4).foregroundStyle(Theme.textFaint).padding(.horizontal, 3) }
    }
  }
  private var line: some View { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }

  private func link(_ title: String, _ detail: String, _ symbol: String, last: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Sym(symbol, 18).foregroundStyle(Theme.accent).frame(width: 34, height: 34).background(Theme.accentBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        VStack(alignment: .leading, spacing: 3) {
          Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
          Text(detail).font(.system(size: 11)).lineSpacing(3).foregroundStyle(Theme.textFaint)
        }.frame(maxWidth: .infinity, alignment: .leading)
        Sym("chevron.right", 16).foregroundStyle(Theme.textFaint)
      }
      .padding(14).frame(minHeight: 72)
      .overlay(alignment: .bottom) { if !last { line } }
    }.buttonStyle(PressRow())
  }

  private func device(_ paired: PairedComputer, last: Bool) -> some View {
    let computer = model.links[paired.id], state = LinkState(computer)
    let status: String = switch computer?.state { case .online: "已连接"; case .connecting: "连接中"; case .reconnecting: "重连中"; case .failed: "连接失败"; default: "未连接" }
    let relayed: Bool? = if case .online(let relay)? = computer?.state { relay } else { nil }
    let way = ["auto": "自动选择", "direct": "仅直连", "relay": "仅 Relay"][paired.way.rawValue] ?? "自动选择"
    return Button { model.push(.computer(host: paired.id)) } label: {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Circle().fill(state.color).frame(width: 7, height: 7)
          Text(paired.host.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
          Spacer(minLength: 0)
          Text(status).font(.system(size: 10.5)).foregroundStyle(Theme.textDim)
          Sym("chevron.right", 16).foregroundStyle(Theme.textFaint)
        }
        Group {
          Text(way + (relayed.map { $0 ? " · 当前经 Relay" : " · 当前直连" } ?? "") + " · \(paired.host.addrs.count) 个直连地址").font(.system(size: 11)).foregroundStyle(Theme.textDim)
          HStack(spacing: 6) {
            Text("Relay").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
            Text(paired.host.relay?.url ?? "未配置 · 重新扫码可添加凭证").font(.system(size: 10.5)).foregroundStyle(Theme.textFaint).lineLimit(1).truncationMode(.middle)
          }
        }.padding(.leading, 15)
      }
      .padding(14).frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .bottom) { if !last { line } }
    }
    .buttonStyle(PressRow())
    .accessibilityLabel("\(paired.host.name)，\(status)").accessibilityHint("编辑连接方式与地址")
  }

  /// Several choices side by side in a track; the chosen one is tinted.
  private func options<Value: Hashable>(_ values: [Value], selection: Binding<Value>, title: @escaping (Value) -> String) -> some View {
    HStack(spacing: 5) {
      ForEach(values, id: \.self) { value in
        let on = value == selection.wrappedValue
        Button { if !on { Haptics.select(); selection.wrappedValue = value } } label: {
          Text(title(value)).font(.system(size: 13, weight: .semibold)).foregroundStyle(on ? Theme.text : Theme.textDim)
            .frame(maxWidth: .infinity, minHeight: 44).background(on ? Theme.accentDim : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? [.isSelected] : [])
      }
    }
    .padding(3).background(Theme.bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).padding(12)
  }

  private var font: some View {
    let size = Int(model.settings.chatSize)
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("对话字体大小").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
        Spacer()
        Button { model.settings.chatSize = 15 } label: { Text("恢复默认").font(.system(size: 12)).foregroundStyle(size == 15 ? Theme.textFaint : Theme.accent).padding(.leading, 12).frame(minHeight: 44) }
          .buttonStyle(PressFade()).disabled(size == 15).accessibilityLabel("恢复默认对话字号")
      }
      HStack(spacing: 0) {
        step("A−", 15, off: size <= 12, label: "缩小对话字体") { model.settings.chatSize = Double(size - 1) }
        Text("\(size)").font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text).frame(maxWidth: .infinity).accessibilityLabel("对话字号 \(size)")
        step("A+", 21, off: size >= 22, label: "放大对话字体") { model.settings.chatSize = Double(size + 1) }
      }.background(Theme.bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      Text("让每一段对话，都清晰易读。").font(.system(size: Double(size))).lineSpacing(Double(size) * 0.25).foregroundStyle(Theme.textDim)
      Text("应用于所有对话，自动保存。").font(.system(size: 11)).foregroundStyle(Theme.textFaint)
    }.padding(14)
  }
  private func step(_ title: String, _ points: Double, off: Bool, label: String, action: @escaping () -> Void) -> some View {
    Button { Haptics.select(); action() } label: { Text(title).font(.system(size: points, weight: .semibold)).foregroundStyle(Theme.text).frame(maxWidth: .infinity, minHeight: 46) }
      .buttonStyle(PressRow(radius: 10)).disabled(off).opacity(off ? 0.35 : 1).accessibilityLabel(label)
  }

  // MARK: Quick replies

  private var changed: Bool { Self.parse(idle) != model.settings.idleReplies || Self.parse(busy) != model.settings.busyReplies }

  @ViewBuilder private var replies: some View {
    Button {
      if !editing { idle = model.settings.idleReplies.joined(separator: "\n"); busy = model.settings.busyReplies.joined(separator: "\n") }
      editing.toggle()
    } label: {
      HStack {
        Text((editing ? "收起编辑" : "编辑快捷指令") + (editing && changed ? " · 未保存" : "")).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
        Spacer()
        Sym(editing ? "chevron.down" : "chevron.right", 15).foregroundStyle(Theme.textFaint)
      }.padding(.horizontal, 14).frame(minHeight: 52)
    }.buttonStyle(PressRow())
    if editing {
      line
      box("空闲时", $idle)
      box("运行中", $busy)
      line
      HStack(spacing: 12) {
        Button {
          model.settings.idleReplies = Self.parse(idle); model.settings.busyReplies = Self.parse(busy)
          typing = false; Haptics.success(); model.say("快捷指令已保存")
        } label: {
          Text("保存").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent).frame(maxWidth: .infinity, minHeight: 40)
            .background(Theme.accentBg, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        }.buttonStyle(PressFade(to: 0.7)).disabled(!changed).opacity(changed ? 1 : 0.45)
        Button { idle = Settings.defaultIdle.joined(separator: "\n"); busy = Settings.defaultBusy.joined(separator: "\n") } label: {
          Text("恢复默认").font(.system(size: 13)).foregroundStyle(Theme.textDim).padding(.horizontal, 8).frame(minHeight: 40)
        }.buttonStyle(PressFade())
      }.padding(.horizontal, 12).padding(.vertical, 10)
    }
  }
  private func box(_ title: String, _ text: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textDim)
      TextField("", text: text, prompt: Text("每行填写一条快捷指令").foregroundStyle(Theme.textFaint), axis: .vertical)
        .font(.system(size: 14)).lineSpacing(5).foregroundStyle(Theme.text).lineLimit(4...12).focused($typing)
        .frame(minHeight: 88, alignment: .top)
    }.padding(.horizontal, 14).padding(.vertical, 10)
  }
  private static func parse(_ text: String) -> [String] {
    text.split(separator: "\n").map { String($0.trimmingCharacters(in: .whitespaces).prefix(500)) }.filter { !$0.isEmpty }.prefix(24).map { $0 }
  }
}
