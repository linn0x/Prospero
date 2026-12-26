import ProsperoKit
import SwiftUI

/// The keys a phone's keyboard lacks, and a row to write a whole line in before it is sent.
/// From the top: a notice while keys go nowhere, the input row while it is written in, the letters for Ctrl and Opt, the keys,
/// and a second row of keys once "···" is pressed.
struct KeyBar: View {
  var pane: Pane
  var agent: String
  var frozen: Bool
  @Binding var composer: Bool
  var typing: FocusState<Bool>.Binding
  /// The size follows the system's.
  var system: Bool
  /// -1 and 1 step the size; 0 gives it back to the system.
  var resize: (Int) -> Void
  var find: () -> Void
  var extract: () -> Void
  var retry: () -> Void
  @State private var expanded = false
  @State private var text = ""
  @State private var recalled = -1

  var body: some View {
    @Bindable var pane = pane
    VStack(spacing: 0) {
      Rectangle().fill(Theme.border).frame(height: Theme.hairline)
      if frozen { notice }
      // The row to write in is there only while it is written in: reading a terminal shows one row of keys.
      input.frame(height: writing ? nil : 0, alignment: .top).clipped().opacity(writing ? 1 : 0).accessibilityHidden(!writing)
      if writing { line }
      if !frozen, pane.control || pane.option { letters; line }
      HStack(spacing: 0) {
        ScrollView(.horizontal) { HStack(spacing: 4) { primary }.padding(.horizontal, 8).padding(.vertical, 3) }.scrollIndicators(.hidden)
        Button { Haptics.select(); expanded.toggle() } label: {
          Text(pane.option ? "⌥" : expanded ? "−" : "···").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.textDim)
            .frame(width: 40).frame(minHeight: 34).contentShape(Rectangle())
        }
        .buttonStyle(PressFade(to: 0.5)).accessibilityLabel(expanded ? "收起终端工具" : "展开终端工具")
        .overlay(alignment: .leading) { Rectangle().fill(Theme.border).frame(width: Theme.hairline) }
      }
      if expanded {
        ScrollView(.horizontal) { HStack(spacing: 4) { secondary }.padding(.horizontal, 8).padding(.vertical, 4) }.scrollIndicators(.hidden)
      }
    }
    .background(Theme.bg)
  }

  private var writing: Bool { composer && (typing.wrappedValue || !text.isEmpty) }
  private var line: some View { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
  private var bar: some View { Rectangle().fill(Theme.border).frame(width: 1, height: 18).padding(.horizontal, 2) }

  private var notice: some View {
    HStack(spacing: 8) {
      Text("主机未连接；快捷键和粘贴已冻结，不会自动重放。").font(.system(size: 11.5)).foregroundStyle(Theme.warn).frame(maxWidth: .infinity, alignment: .leading)
      Button("重试", action: retry).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text).buttonStyle(PressFade())
    }
    .padding(.horizontal, 12).frame(minHeight: 34).background(Theme.warnBg)
  }

  // MARK: The input row

  private var input: some View {
    let filled = !text.isEmpty
    return HStack(alignment: .bottom, spacing: 5) {
      if !pane.history.isEmpty {
        Button {
          recalled = min(recalled + 1, pane.history.count - 1)
          text = pane.history[recalled]
        } label: { Text("↺").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textDim).frame(width: 32, height: 32).card(7) }
          .buttonStyle(PressFade(to: 0.6)).disabled(frozen || recalled >= pane.history.count - 1).opacity(frozen || recalled >= pane.history.count - 1 ? 0.38 : 1)
          .accessibilityLabel("上一条已发送命令")
      }
      TextField("", text: $text, prompt: Text(agent == "shell" ? "输入 Shell 命令（支持中文与语音）…" : "发消息给 \(Agents.name(agent))（支持中文、多行与语音）…").foregroundStyle(Theme.textFaint), axis: .vertical)
        .font(.system(size: 13.5)).foregroundStyle(Theme.text).lineLimit(1...5)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .focused(typing)
        .padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: 32)
        .card(7)
        .accessibilityLabel("终端命令与提示词输入框")
        .onChange(of: text) { _, now in if recalled >= 0, pane.history.indices.contains(recalled), pane.history[recalled] != now { recalled = -1 } }
      if filled {
        Button { submit(enter: false) } label: { Text("填入").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textDim).padding(.horizontal, 9).frame(minHeight: 32).card(7) }
          .buttonStyle(PressFade(to: 0.6)).disabled(frozen).opacity(frozen ? 0.38 : 1).accessibilityLabel("仅填入终端不回车")
      }
      Button { submit(enter: true) } label: {
        Text(filled ? "发送 ⏎" : "回车 ⏎").font(.system(size: 12.5, weight: filled ? .bold : .semibold)).foregroundStyle(filled ? Theme.onAccent : Theme.text)
          .padding(.horizontal, 11).frame(minHeight: 32).card(7, fill: filled ? Theme.accent : Theme.surfaceRaised, border: filled ? Theme.accent : Theme.border)
      }
      .buttonStyle(PressFade(to: 0.6)).disabled(frozen).opacity(frozen ? 0.38 : 1)
      .accessibilityLabel("发送到终端并执行")
    }
    .padding(.horizontal, 8).padding(.vertical, 4)
  }

  private func submit(enter: Bool) {
    let sent = text
    pane.line(sent, enter: enter) { went in
      guard went else { return }
      if text == sent { text = "" }
      recalled = -1
      Haptics.light()
    }
  }

  // MARK: Keys

  private var letters: some View {
    HStack(spacing: 0) {
      Text(pane.control && pane.option ? "Ctrl + Opt +" : pane.control ? "Ctrl +" : "Opt +").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.accent).padding(.leading, 10).padding(.trailing, 6)
      ScrollView(.horizontal) {
        HStack(spacing: 4) {
          ForEach(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ"), id: \.self) { letter in
            Button { Haptics.light(); pane.key(pane.option && !pane.control ? letter.lowercased() : String(letter)) } label: {
              Text(String(letter)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 32, height: 30)
            }.buttonStyle(KeyStyle(fixed: true)).accessibilityLabel("\(pane.control ? "Control " : "")\(pane.option ? "Option " : "")\(letter)")
          }
        }.padding(.trailing, 10)
      }.scrollIndicators(.hidden)
    }.frame(minHeight: 36)
  }

  @ViewBuilder private var primary: some View {
    toggle("⌨", on: writing, raised: true, live: true, label: writing ? "收起命令输入栏" : "打开命令输入栏") {
      if writing { typing.wrappedValue = false } else { composer = true; typing.wrappedValue = true }
    }
    bar
    key("Esc", label: "发送 Esc 中断或取消") { pane.key("\u{1b}") }
    key("⏎") { pane.key("\r") }
    key("Tab") { pane.key("\t") }
    key("⇧Tab", label: "Shift Tab 切换模式") { pane.raw("\u{1b}[Z") }
    key("↑", repeats: true) { pane.arrow("A") }
    key("↓", repeats: true) { pane.arrow("B") }
    key("←", repeats: true) { pane.arrow("D") }
    key("→", repeats: true) { pane.arrow("C") }
    toggle("Ctrl", on: pane.control, live: true, label: "Control 组合键") { pane.control.toggle() }
    if expanded {
      toggle("Opt ⌥", on: pane.option, live: true, label: "Option / Alt 组合键") { pane.option.toggle() }
      if let newline = Self.newline(agent) { key("↵ 换行", label: "在 Agent 中换行") { pane.raw(newline) } }
      key("␣", label: "空格") { pane.key(" ") }
      key("⌫", repeats: true) { pane.key("\u{7f}") }
      key("Del", repeats: true) { pane.key("\u{1b}[3~") }
      key("Home") { pane.key("\u{1b}[H") }
      key("End") { pane.key("\u{1b}[F") }
      key("PgUp") { pane.key("\u{1b}[5~") }
      key("PgDn") { pane.key("\u{1b}[6~") }
      ForEach(["/", "-", "~", "|"], id: \.self) { sign in key(sign) { pane.key(sign) } }
    }
  }

  @ViewBuilder private var secondary: some View {
    ForEach(Array("CODZLRAEWK"), id: \.self) { letter in
      key("^\(letter)", label: letter == "O" ? "Ctrl O 展开或收起详情" : "^\(letter)") { pane.raw(String(UnicodeScalar(letter.asciiValue! - 64))) }
    }
    bar
    key("粘贴", label: "粘贴剪贴板内容") { pane.paste() }
    key("选词/链接", live: false, label: "提取终端文字与链接", action: extract)
    toggle("直连键盘", on: !composer, live: true, label: composer ? "键盘直接输入终端" : "改用命令输入栏") {
      composer.toggle()
      if composer { typing.wrappedValue = true } else { typing.wrappedValue = false; pane.view?.takesKeyboard = true; _ = pane.view?.becomeFirstResponder() }
    }
    toggle("88列宽屏", on: pane.wide, label: pane.wide ? "关闭 88 列宽屏适配" : "开启 88 列宽屏适配") { pane.wide.toggle() }
    key("复制全部", live: false, label: "复制终端全部内容") { pane.copyAll() }
    key("查找", live: false, label: "搜索终端内容", action: find)
    key("A−", live: false, label: "缩小终端文字") { resize(-1) }
    key("A+", live: false, label: "放大终端文字") { resize(1) }
    toggle("跟随系统", on: system, quiet: true, label: system ? "终端字号已跟随系统" : "将终端字号重置为跟随系统") { resize(0) }
    key("⌄ 键盘", live: false, label: "收起键盘") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
    key("↧ 底部", live: false, label: "滚动到底部") { pane.scrollToBottom() }
  }

  /// A key. Those that send to the terminal are dimmed while it takes nothing.
  private func key(_ title: String, repeats: Bool = false, live: Bool = true, label: String? = nil, action: @escaping () -> Void) -> some View {
    Button { Haptics.light(); action() } label: { Text(title).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Theme.text) }
      .buttonStyle(KeyStyle())
      .buttonRepeatBehavior(repeats ? .enabled : .disabled)
      .disabled(live && frozen).opacity(live && frozen ? 0.38 : 1)
      .accessibilityLabel(label ?? title)
  }
  /// `quiet` is the "follows the system" key: lit, but in plain letters and a fainter edge.
  private func toggle(_ title: String, on: Bool, raised: Bool = false, quiet: Bool = false, live: Bool = false, label: String, action: @escaping () -> Void) -> some View {
    Button { Haptics.select(); action() } label: { Text(title).font(.system(size: 12.5, weight: on && !quiet ? .bold : raised ? .semibold : .regular)).foregroundStyle(on ? Theme.accent : Theme.text).padding(.horizontal, quiet ? 1 : 0) }
      .buttonStyle(KeyStyle(fill: on ? Theme.accentBg : raised ? Theme.surfaceRaised : Theme.surface, border: on ? (quiet ? Theme.accentDim : Theme.accent) : Theme.border))
      .disabled(live && frozen).opacity(live && frozen ? 0.38 : 1)
      .accessibilityLabel(label).accessibilityAddTraits(on ? [.isSelected] : [])
  }

  /// What makes a new line in the program's own input without sending it.
  static func newline(_ agent: String) -> String? {
    switch agent {
    case "claude", "shell": "\u{1b}\r"
    case "codex", "agy", "pi", "opencode", "grok", "trae", "deepseek": "\u{1b}[13;2u"
    default: nil
    }
  }
}

/// A key of the bar: a small card that darkens and shrinks a little while it is pressed.
private struct KeyStyle: ButtonStyle {
  var fill = Theme.surface
  var border = Theme.border
  var fixed = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .padding(.horizontal, fixed ? 0 : 9).padding(.vertical, fixed ? 0 : 5)
      .frame(minWidth: fixed ? nil : 34, minHeight: fixed ? nil : 30)
      .card(6, fill: configuration.isPressed ? Theme.pressed : fill, border: border)
      .scaleEffect(configuration.isPressed ? 0.96 : 1)
      .contentShape(Rectangle().inset(by: -3))
  }
}
