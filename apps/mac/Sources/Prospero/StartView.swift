import ProsperoKit
import SwiftUI

/// Shown while no session is open: what waits, what was used last, and how to begin.
struct StartView: View {
  let model: WindowModel
  static func make(_ model: WindowModel) -> NSView {
    let view = NSHostingView(rootView: StartView(model: model))
    view.sizingOptions = []
    view.safeAreaRegions = []
    return view
  }
  private var app: AppModel { model.app }
  private var controller: WindowController? { app.windows.first { $0.model === model } }

  var body: some View {
    // Laid out only while it is on screen.
    if model.layout.tab == nil, model.page == nil { content }
  }

  private var content: some View {
    let live = app.sorted(app.store.sessions.values.filter { !$0.isArchived && !app.isInner($0) || $0.needsAttention && !$0.isArchived })
    let waiting = live.filter(\.needsAttention).prefix(6), recent = live.filter { !$0.needsAttention }.sorted { $0.updatedAt > $1.updatedAt }.prefix(6)
    let offline = app.store.link != .online && app.store.link != .connecting || app.daemonState == .starting
    return VStack(spacing: 14) {
      Text(L("No session open", "没有打开的会话")).font(.ui(size: 15, weight: .medium))
      if offline || !waiting.isEmpty || !recent.isEmpty {
        VStack(spacing: 2) {
          if offline {
            StartRow(title: app.daemonState == .starting ? L("Starting the background service…", "正在启动后台服务…") : L("The background service is not running", "后台服务没有运行"),
              detail: app.daemonProblem ?? (app.daemonState == .starting ? "" : L("Click to start it", "点击启动")), icon: Icon.image("server", 15), mark: app.daemonState == .starting ? .working : .failed) { app.startDaemon() }
              .disabled(app.daemonState == .starting)
          }
          ForEach(waiting) { session in row(session) }
          ForEach(recent) { session in row(session) }
        }
        .frame(maxWidth: 420)
      }
      HStack(spacing: 8) {
        Button { controller?.newSession(nil) } label: { IconLabel(L("New Session", "新建会话"), "plus") }
        if app.places.isEmpty { Button { app.chooseProject(in: controller?.window) } label: { IconLabel(L("Choose Folder…", "选择文件夹…"), "folder-plus") } }
      }
      .buttonStyle(.start)
      Text(L("⌘N new session   ⌘T new terminal   ⌘K search", "⌘N 新建会话   ⌘T 新建终端   ⌘K 搜索")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted))
    }
    .foregroundStyle(Color(Theme.text)).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func row(_ session: Session) -> some View {
    let member = app.inner(session)
    let detail = session.status == .waitingPermission ? L("Needs your approval", "等你批准") : session.status == .waitingInput ? L("Waiting for an answer", "等你回答") : member?.group ?? app.projectName(session.workspace)
    return StartRow(title: member?.name ?? session.label, detail: detail, icon: Icon.agent(session.agent.rawValue), mark: Mark(session, unread: app.preferences.values.unreadSessions.contains(session.id))) { model.visit(session.id) }
  }
}

private struct StartRow: View {
  let title, detail: String
  let icon: NSImage
  let mark: Mark
  let action: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 9) {
        Image(nsImage: icon).foregroundStyle(Color(Theme.muted))
        Text(title).font(.ui(size: 13)).lineLimit(1)
        Spacer(minLength: 8)
        Text(detail).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1).truncationMode(.middle)
        if mark != .none { Circle().fill(Color(mark.color)).frame(width: 7, height: 7) }
      }
      .padding(.horizontal, 10).frame(height: 30)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(hovering ? Theme.hover : .clear)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).onHover { hovering = $0 }
    .accessibilityElement(children: .ignore).accessibilityLabel([title, detail, mark.spoken].filter { !$0.isEmpty }.joined(separator: ", ")).accessibilityAddTraits(.isButton).accessibilityAction { action() }
  }
}

private struct StartButton: ButtonStyle {
  @State private var hovering = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.ui(size: 13, weight: .medium)).padding(.horizontal, 12).frame(height: 30)
      .background(Capsule().fill(Color(configuration.isPressed ? Theme.strong : hovering ? Theme.hover : Theme.secondary))).contentShape(Capsule()).onHover { hovering = $0 }
  }
}
extension ButtonStyle where Self == StartButton { static var start: StartButton { StartButton() } }
