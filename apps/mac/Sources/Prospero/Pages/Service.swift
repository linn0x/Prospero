import ProsperoKit
import SwiftUI

/// The background service, what it can do and what it printed.
struct ServicePage: View {
  let app: AppModel
  @State private var health: DaemonHealth?
  @State private var log = ""
  @State private var problem: String?
  @State private var outdated = false

  var body: some View {
    let online = app.store.link == .online
    PageHeader(title: L("Service", "后台服务"), about: L("Keeps your sessions running, also while Prospero is closed.", "保存和运行会话，关闭窗口后也继续工作。"))
    if let problem { Notice(kind: .error, text: problem) { self.problem = nil }.padding(.bottom, 16) }
    Section(about: L("Terminals keep running while the service restarts.", "重启服务时，正在运行的终端不会中断。")) {
      SettingRow(title: app.daemonStatus, about: app.daemonProblem ?? (online ? health.map { L("\($0.activeRuntimeSessions.of("running session"))", "\($0.activeRuntimeSessions) 个运行中的会话") } ?? "" : "")) {
        HStack(spacing: 8) {
          if online, app.ownsDaemon { Button(L("Stop", "停止")) { app.stopDaemon() }.buttonStyle(PillStyle()) }
          Button(online ? L("Restart", "重启") : L("Start", "启动")) { if online { app.restartDaemon() } else { app.startDaemon() } }.buttonStyle(PillStyle(prominent: !online))
        }.disabled(app.daemonState == .starting)
      }
      if online, outdated { Row { Notice(kind: .warning, text: L("Another version of the service is running. Restart it to update; a conversation that is answering is interrupted.", "正在运行的是另一个版本的服务。重启后会更新，正在回答的对话会被打断。")) } }
      if online, let health {
        SettingRow(title: L("Version", "版本")) { Text("\(health.daemonVersion) (\(String(health.buildId.prefix(12))))").font(.system(size: 12, design: .monospaced)).foregroundStyle(Color(Theme.muted)).textSelection(.enabled) }
        if let address = app.endpoint() {
          SettingRow(title: L("Process", "进程")) { Text((address.pid.map { "PID \($0) · " } ?? "") + (address.baseUrl.components(separatedBy: "://").last ?? "")).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color(Theme.muted)).textSelection(.enabled) }
        }
        let able = Set(health.capabilities ?? []), lacks = [("terminal.pty", L("terminals", "终端")), ("session.timeline", L("conversations", "对话")), ("relay.host.v1", L("relay", "中继"))].filter { !able.contains($0.0) }.map(\.1)
        if !lacks.isEmpty { Row { Notice(kind: .warning, text: L("This version has no support for: ", "此版本不支持：") + lacks.joined(separator: "、") + L(". Update the service.", "。请更新后台服务。")) } }
      }
    }
    .task {
      while !Task.isCancelled {
        let next = app.daemonLog()
        if next != log { log = next }
        outdated = app.daemonIsOutdated
        if let client = app.store.client { health = try? await client.health() }
        try? await Task.sleep(for: .seconds(2))
      }
    }
    Section(title: L("Log", "日志"), about: L("Tokens and keys are hidden.", "令牌与密钥已遮盖。")) {
      LogView(text: log.isEmpty ? L("Nothing was printed since the service started.", "服务启动后还没有输出。") : log).frame(height: log.isEmpty ? 60 : 300)
    } actions: {
      if !log.isEmpty {
        PlainIcon(icon: "copy", name: L("Copy the log", "复制日志"), size: 14) { Clipboard.set(log) }
        PlainIcon(icon: "trash-2", name: L("Clear the log", "清空日志"), size: 14) { clear() }
      }
    }
  }

  private func clear() {
    app.confirm(L("Clear the log?", "清空日志？"), L("What the service printed until now is deleted.", "服务到目前为止的输出会被删除。"), L("Clear", "清空")) {
      do { try app.clearDaemonLog(); log = ""; problem = nil } catch { problem = error.localizedDescription }
    }
  }
}

private struct LogView: NSViewRepresentable {
  let text: String
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    guard let view = scroll.documentView as? NSTextView else { return scroll }
    view.isEditable = false
    view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    view.textColor = NSColor(white: 0.8, alpha: 1)
    view.backgroundColor = Theme.terminal
    view.textContainerInset = NSSize(width: 8, height: 10)
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
    let clip = scroll.contentView, end = clip.bounds.maxY >= view.frame.maxY - 40
    view.string = text
    if end { view.scrollToEndOfDocument(nil) }
  }
}
