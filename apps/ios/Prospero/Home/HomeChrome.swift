import ProsperoKit
import SwiftUI

/// The switch at the top left of the home screen: 助理 or 编码. Each side writes in its own color when chosen.
struct ModeSwitch: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    let unread = (model.computer?.bots ?? []).contains { $0.unread > 0 }
    HStack(spacing: 0) {
      segment("助理", on: model.tab == .assistant, color: Theme.assistant, dot: model.tab != .assistant && unread) { model.tab = .assistant }
        .accessibilityLabel("助理模式").accessibilityHint("切换到个人助理：提醒、任务与记忆")
      segment("编码", on: model.tab != .assistant, color: Theme.accent, dot: false) { model.tab = .sessions }
        .accessibilityLabel("编码模式").accessibilityHint("切换到编码：会话与终端")
    }
    .padding(3)
  }

  private func segment(_ title: String, on: Bool, color: Color, dot: Bool, action: @escaping () -> Void) -> some View {
    Button { if !on { Haptics.select(); action() } } label: {
      HStack(spacing: 5) {
        Text(title).font(.system(size: 16.5, weight: .semibold)).foregroundStyle(on ? color : Theme.textDim)
        if dot { Circle().fill(Theme.danger).frame(width: 6, height: 6) }
      }
      .padding(.horizontal, 11).frame(minWidth: 58, minHeight: 38)
      .background(on ? Theme.pressed : .clear, in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(PressFade(to: 0.6))
    .accessibilityAddTraits(on ? [.isSelected] : [])
  }
}

/// The chosen computer at the top right: a dot for the connection, its name, a chevron. It opens the list of computers.
struct HostPill: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    let state = LinkState(model.computer), name = model.computer?.paired.host.name ?? "电脑"
    Button {
      // The list of computers belongs to the coding home.
      if model.tab == .assistant { model.tab = .sessions }
      model.sheet = .hosts
    } label: {
      HStack(spacing: 6) {
        Circle().fill(state.color).frame(width: 6.5, height: 6.5)
        Text(name).font(.system(size: 16.5)).foregroundStyle(Theme.text).lineLimit(1)
        Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textDim)
      }
      .padding(.horizontal, 8).frame(maxWidth: 122, minHeight: 36)
    }
    .accessibilityLabel("选择电脑，当前为 \(name)，\(state.badge)").accessibilityHint("切换或管理已配对电脑")
  }
}

/// Where a page names the computer in its bar. On the assistants' home it is the mode switch, as in the old app.
struct HostButton: View {
  @Environment(AppModel.self) private var model
  var body: some View { if model.tab == .assistant { ModeSwitch() } else { HostPill() } }
}

extension View {
  /// The bar of the home screen: the mode switch on the left, the computer and "more" on the right.
  func homeHeader(switch shown: Bool = true) -> some View { modifier(HomeHeader(shown: shown)) }
}

private struct HomeHeader: ViewModifier {
  var shown: Bool
  @Environment(AppModel.self) private var model
  func body(content: Content) -> some View {
    content.toolbar {
      if shown { ToolbarItem(placement: .topBarLeading) { ModeSwitch() } }
      ToolbarItemGroup(placement: .topBarTrailing) {
        HostPill()
        Button { model.sheet = .more } label: { Image(systemName: "ellipsis.circle").font(.system(size: 15.5)).foregroundStyle(Theme.text) }
          .accessibilityLabel("更多功能").accessibilityHint("打开终端、账号与设置菜单")
      }
    }
  }
}

/// What the "more" button of the home screen offers, under the name of the computer.
struct MoreSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    let computer = model.computer
    let shells = computer?.sessions.values.filter { $0.agent == .shell && !$0.isOver && !$0.isArchived }.count ?? 0
    SheetScaffold(title: computer?.paired.host.name ?? "更多功能") {
      if let computer {
        if computer.has("terminal.remote.v1") || ["macos", "darwin", "windows", "win32", "linux"].contains(computer.info?.platform?.lowercased() ?? "") {
          ActionRow(label: "远程终端", detail: shells > 0 ? "当前有 \(shells) 个运行中的终端" : "打开或新建远程 Shell 终端", symbol: "terminal") { go { model.tab = .terminals } }
        }
        ActionRow(label: "账号与模型源", detail: "管理当前电脑的 Agent 登录态与模型源", symbol: "command") { go { model.push(.accounts(host: computer.id)) } }
      }
      ActionRow(label: "应用设置", detail: "主题、字体与连接配置", symbol: "gearshape.fill") { go { model.push(.settings) } }
    }
  }
  private func go(_ then: @escaping () -> Void) {
    dismiss()
    if model.tab == .assistant { model.tab = .sessions }
    then()
  }
}

/// Shown instead of a page's content while the computer cannot be reached and nothing is known of it yet.
struct LinkGate<Content: View>: View {
  var computer: Computer
  @ViewBuilder var content: Content
  var body: some View {
    switch computer.state {
    case .online: content
    case .failed(let problem): notice("exclamationmark.triangle.fill", Theme.warn, "暂时无法读取", Words.trouble(computer) ?? Words.problem(problem), "重新连接")
    case .idle: notice("exclamationmark.triangle.fill", Theme.warn, "未连接", "连接电脑后，这里会自动同步。", "重新连接")
    case .connecting, .reconnecting:
      // What is known from before stays in view while the connection comes back.
      if computer.info != nil { content } else { notice("folder.fill", Theme.textFaint, "正在连接 \(computer.paired.host.name)", Words.trouble(computer) ?? "建立连接后会自动同步。", nil) }
    }
  }
  private func notice(_ symbol: String, _ tint: Color, _ title: String, _ detail: String, _ action: String?) -> some View {
    NoticeCard(symbol: symbol, tint: tint, title: title, detail: detail, action: action) { computer.connect() }
      .padding(Theme.Space.md).frame(maxWidth: 720).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Theme.bg)
  }
}

/// The old app's empty card: an icon, a bold line, a grey note and one tinted button.
struct NoticeCard: View {
  var symbol: String
  var tint = Theme.textFaint
  var title: String
  var detail: String
  var action: String?
  var run: () -> Void = {}
  var body: some View {
    VStack(spacing: Theme.Space.sm) {
      Image(systemName: symbol).font(.system(size: 21)).foregroundStyle(tint)
      Text(title).font(.system(size: 16.5, weight: .bold)).tracking(-0.3).foregroundStyle(Theme.text).multilineTextAlignment(.center)
      Text(detail).font(.system(size: 14)).lineSpacing(3).foregroundStyle(Theme.textDim).multilineTextAlignment(.center).frame(maxWidth: 320)
      if let action {
        Button(action: run) {
          Text(action).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.accent)
            .padding(.horizontal, Theme.Space.lg).frame(minHeight: 38)
        }.buttonStyle(PressRow(radius: 8, fill: Theme.accentBg))
      }
    }
    .padding(Theme.Space.lg).frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
    .card(10)
  }
}
