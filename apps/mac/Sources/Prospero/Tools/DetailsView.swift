import ProsperoKit
import SwiftUI

/// What the session in front is and does: how it runs, its task and the
/// sessions it started.
struct DetailsView: View {
  let model: WindowModel
  @State private var tokens: Int64?
  @State private var task: LinkedTask?
  @State private var children: [ChildSession] = []

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        if let session = model.session { about(session) }
        Section(title: L("Project", "项目")) {
          line(L("Name", "名称"), model.root.map(model.app.projectName) ?? "")
          SettingRow(title: L("Folder", "文件夹"), about: ((model.root ?? "") as NSString).abbreviatingWithTildeInPath) {
            Button(L("Show in Finder", "在访达中显示")) { if let root = model.root { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root)]) } }.buttonStyle(PillStyle(small: true))
          }
        } actions: {}
        if let task {
          Section(title: L("Task", "任务")) {
            SettingRow(title: task.title, about: task.spec) { Text(Self.word(task.status)).foregroundStyle(Color(Theme.muted)).font(.ui(size: 13)) }
          } actions: {}
        }
        if !children.isEmpty {
          Section(title: L("Child sessions", "子会话")) {
            ForEach(children) { child in
              SettingRow(title: String(child.task.prefix(160)), about: Self.word(child.status)) {
                Button(L("Open", "打开")) { model.find(child.id) }.buttonStyle(PillStyle(small: true))
              }
            }
          } actions: {}
        }
      }.padding(16)
    }
    .foregroundStyle(Color(Theme.text)).tint(Color(Theme.accent))
    .task(id: "\(model.session?.id ?? "") \(model.session?.revision ?? 0)") { await read() }
  }

  private func line(_ title: String, _ value: String) -> some View {
    SettingRow(title: title) { Text(value).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).textSelection(.enabled).multilineTextAlignment(.trailing) }
  }

  @ViewBuilder private func about(_ session: Session) -> some View {
    let app = model.app
    Section(title: L("Session", "会话")) {
      line(L("Status", "状态"), session.isArchived ? L("Archived", "已归档") : Self.word(session.status.rawValue))
      if let swarm = app.swarms.of(session.id) {
        SettingRow(title: "Swarm", about: swarm.title) { Button(L("Open", "打开")) { model.open(swarm.pane) }.buttonStyle(PillStyle(small: true)) }
      }
      if let bot = app.bots.of(session.id)?.bot {
        SettingRow(title: "Bot", about: bot.name) { Button(L("Open", "打开")) { model.visitBot(session.id) }.buttonStyle(PillStyle(small: true)) }
      }
      line("Agent", Session.agentNames[session.agent.rawValue] ?? session.agent.rawValue)
      line(L("Type", "类型"), session.kind == .pty ? L("Terminal", "终端") : L("Conversation", "对话"))
      if session.agent != .shell {
        line(L("Account", "账号"), account(session))
        if let name = session.model { line(L("Model", "模型"), name + (session.effort.map { " · " + $0 } ?? "")) }
        line(L("Approvals", "审批"), ChatView.policy(session.approvalPolicy))
        if let tokens { line("Tokens", tokens.formatted()) }
      }
      SettingRow(title: "ID", about: session.id) {
        Button(L("Copy", "复制")) { NSPasteboard.shared.clearContents(); NSPasteboard.shared.setString(session.id, forType: .string) }.buttonStyle(PillStyle(small: true))
      }
    } actions: {}
    .task { if session.accountId != nil, app.providers.accounts == nil { await app.providers.readAccounts() } }
  }

  private func account(_ session: Session) -> String {
    guard let id = session.accountId else { return L("This Mac’s sign-in", "本机登录") }
    guard let found = model.app.providers.accounts?.first(where: { $0.id == id }) else { return "…" }
    return found.isNative ? L("This Mac’s sign-in", "本机登录") : found.name
  }

  private func read() async {
    guard let session = model.session, let client = model.app.store.client else { tokens = nil; task = nil; children = []; return }
    async let linked = client.task(of: session.id)
    async let made = session.kind == .structured ? client.children(of: session.id) : []
    async let used = session.agent == .shell ? nil : client.tokens(of: session.id)
    let found = (try? await linked, try? await made, try? await used)
    guard !Task.isCancelled else { return }
    (task, children, tokens) = (found.0, found.1 ?? [], found.2)
  }

  static func word(_ status: String) -> String {
    switch status {
    case "idle": L("Idle", "空闲")
    case "starting": L("Starting", "启动中")
    case "running", "dispatched": L("Running", "运行中")
    case "waiting_permission": L("Needs approval", "等待审批")
    case "waiting_input": L("Has a question", "等待回答")
    case "completed", "done": L("Done", "已完成")
    case "failed": L("Failed", "失败")
    case "stopped", "cancelled", "exited": L("Stopped", "已停止")
    case "pending": L("Waiting", "等待中")
    case "ready": L("Ready", "就绪")
    case "blocked": L("Blocked", "受阻")
    default: status
    }
  }
}
