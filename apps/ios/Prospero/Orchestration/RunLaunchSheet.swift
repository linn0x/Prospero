import ProsperoKit
import SwiftUI

/// Who works and where, asked in the page itself: for one task, or for the whole run on its own.
struct RunLaunchCard: View {
  enum Target: Equatable { case worker(Orchestration.Job), automation(Orchestration.Run) }
  var feed: RunsFeed
  var target: Target
  /// The folder typed for a worker stays for the next one.
  @Binding var folder: String
  var close: () -> Void
  var say: (String) -> Void

  @State private var agent = "codex"
  @State private var auth = NewSessionSheet.Auth.standard
  @State private var bySource = false
  @State private var policy = "standard"
  @State private var isolated = true
  @State private var accounts: [Account] = []
  @State private var sources: [ModelSource] = []
  @State private var picking = false
  /// The same for every try from this card, so that a second tap starts no second worker.
  @State private var operation = UUID().uuidString.lowercased()

  private var computer: Computer { feed.computer }
  private var automation: Orchestration.Automation? { if case .automation(let run) = target { run.automation } else { nil } }
  private var isWorker: Bool { if case .worker = target { true } else { false } }
  private var agents: [String] { RunWords.workers.filter { $0 != "deepseek" || computer.has("agent.deepseek-harness.v1") } }
  private var logins: [Account] { ["claude", "codex", "agy", "opencode", "pi"].contains(agent) ? accounts.subscriptions.filter { $0.agent.rawValue == agent } : [] }
  private var routes: [(source: ModelSource, route: ModelSource.Route, tag: NewSessionSheet.Auth)] {
    guard ["claude", "codex", "agy", "opencode", "pi"].contains(agent) else { return [] }
    let kind = Agents.chat.contains(agent) ? "structured" : "pty"
    return sources.flatMap { source in source.routes(for: agent, kind).compactMap { route in route.id.map { (source, route, NewSessionSheet.Auth.route(source: source.id, route: $0)) } } }
  }
  private var title: String {
    switch target {
    case .worker(let task): "派发：\(task.title)"
    case .automation: automation?.state == "paused" ? "继续自动执行" : "一键运行任务图"
    }
  }

  var body: some View {
    let logins = logins, routes = routes
    RunEditorCard(title: title, cancel: close) {
      if !isWorker {
        Text("daemon 会按依赖逐个派发；只有 worker 显式交付后才启动下游任务。整张 Run 共用一个工作区，确保下游能看到上游改动。")
          .runLine(13, 19).foregroundStyle(Theme.textDim)
      }
      RunField(label: isWorker ? "Agent" : "默认 Agent") {
        Flow(spacing: Theme.Space.sm) {
          ForEach(agents, id: \.self) { name in RunChoice(title: name, on: agent == name, agent: name) { agent = name; bySource = false; settle() } }
        }
      }
      if !logins.isEmpty || !routes.isEmpty {
        RunField(label: "模型与认证来源") {
          if !routes.isEmpty {
            Flow(spacing: Theme.Space.sm) {
              RunChoice(title: "订阅登录态 (\(logins.count))", on: !bySource) { bySource = false; settle() }
              RunChoice(title: "API 模型源 (\(routes.count))", on: bySource) { bySource = true }
            }
          }
          Flow(spacing: Theme.Space.sm) {
            if bySource, !routes.isEmpty {
              ForEach(routes, id: \.tag) { item in RunChoice(title: "\(item.source.name) / \(item.route.name)", on: auth == item.tag) { auth = item.tag } }
            } else {
              ForEach(logins) { account in RunChoice(title: account.name, on: auth == .account(account.id)) { auth = .account(account.id) } }
            }
          }
          if !isWorker { hint("认证来源独立；整张任务图仍在下方选择的同一个工作区中运行。") }
        }
      }
      HStack(spacing: Theme.Space.sm) {
        TextField("", text: $folder, prompt: Text("电脑上的项目完整路径").foregroundStyle(Theme.textFaint))
          .autocorrectionDisabled().textInputAutocapitalization(.never).runInput()
        Button { picking = true } label: {
          Text("浏览").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
            .padding(.horizontal, Theme.Space.md).frame(minHeight: 46).background(Theme.accentBg, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }.buttonStyle(PressFade(to: 0.82))
      }
      if isWorker {
        RunField(label: "工作目录") {
          Flow(spacing: Theme.Space.sm) {
            RunChoice(title: "新 worktree（隔离）", on: isolated) { isolated = true }
            RunChoice(title: "当前目录", on: !isolated) { isolated = false }
          }
        }
      } else {
        RunField(label: "整张图的工作区") {
          Flow(spacing: Theme.Space.sm) {
            RunChoice(title: "Run worktree（推荐）", on: isolated) { isolated = true }
            RunChoice(title: "当前目录", on: !isolated) { isolated = false }
          }
          hint("Run worktree 隔离整张编排，但所有节点共享它；当前目录会直接修改原工作区。")
        }
      }
      RunField(label: "审批策略") {
        Flow(spacing: Theme.Space.sm) { ForEach(["strict", "standard", "yolo"], id: \.self) { name in RunChoice(title: name, on: policy == name) { policy = name } } }
      }
      RunPrimaryButton(title: isWorker ? "启动 worker" : automation?.state == "paused" ? "继续执行" : "开始自动执行", disabled: folder.trimmingCharacters(in: .whitespaces).isEmpty, action: start)
    }
    .sheet(isPresented: $picking) { FolderPicker(computer: computer) { folder = $0 } }
    .task {
      if let automation {
        if let old = automation.agent, RunWords.workers.contains(old) { agent = old }
        policy = automation.approvalPolicy ?? policy
        isolated = automation.workspace != "current"
      }
      accounts = (try? await computer.account("agent.accounts.list").accounts) ?? []
      sources = (try? await computer.sources(.list).sources) ?? []
      if let account = automation?.accountId { auth = .account(account) } else { settle() }
    }
  }

  private func hint(_ text: String) -> some View { Text(text).runLine(11.5, 16).foregroundStyle(Theme.textDim) }
  /// The agent's default sign-in, or its first.
  private func settle() { auth = (logins.first(where: \.isDefault) ?? logins.first).map { .account($0.id) } ?? .standard }

  private func start() {
    let cwd = folder.trimmingCharacters(in: .whitespaces)
    guard !cwd.isEmpty else { return }
    let feed = feed, say = say, target = target, auth = auth, agent = agent, sources = sources, policy = policy, isolated = isolated, operation = operation
    // The old page shut the form at once and said later what went wrong.
    Task {
      do {
        var account: String?
        switch auth {
        case .standard: break
        case .account(let id): account = id
        case .route(let sourceId, let routeId):
          if let source = sources.first(where: { $0.id == sourceId }) { account = try await feed.computer.sources(.bind(source, route: routeId, key: nil, agent: agent)).accountId }
        }
        var fields: [String: JSON?] = ["operationId": .string(operation), "agent": .string(agent), "accountId": account.map(JSON.string), "approvalPolicy": .string(policy), "cwd": .string(cwd)]
        switch target {
        case .worker(let task):
          fields["taskId"] = .string(task.id); fields["worktree"] = isolated ? "new" : "none"
          try await feed.send("worker.start", fields, seconds: 200)
        case .automation(let run):
          fields["runId"] = .string(run.id); fields["workspace"] = isolated ? "run" : "current"
          try await feed.send("automation.start", fields, seconds: 200)
        }
        Haptics.success()
      } catch {
        if case .worker = target { say("无法派发 worker：\(Words.error(error))") } else { say("无法启动自动执行：\(Words.error(error))") }
      }
    }
    close()
  }
}

/// The worktrees a run, or runs since deleted, left on the computer: what Git says of each and what can be done.
struct RunWorktrees: View {
  var feed: RunsFeed
  var assets: [Orchestration.Worktree]
  var say: (String) -> Void
  @Binding var asking: RunAsk?
  @Environment(AppModel.self) private var model

  private var canManage: Bool { feed.can("worktrees") }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.sm) {
      HStack(spacing: Theme.Space.sm) {
        VStack(alignment: .leading, spacing: 2) {
          Text("工作树").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.text)
          Text("检查结果由主机 Git 只读核验").font(.system(size: 10)).foregroundStyle(Theme.textFaint)
        }
        Spacer()
        RunCount(count: assets.count, fill: Theme.surfaceRaised)
      }
      if assets.isEmpty { Text("这个 Run 尚未登记独立工作树。").font(Theme.meta).foregroundStyle(Theme.textDim).padding(.vertical, Theme.Space.xs) }
      ForEach(assets) { card($0) }
    }
    .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }

  private func card(_ asset: Orchestration.Worktree) -> some View {
    let task = feed.board.tasks.first { $0.id == asset.taskId }
    let owner = asset.kind == "run" ? "共享 Run 工作树" : task?.title ?? "worker · \(asset.taskId ?? "已删除任务")"
    let shown = RunWords.worktree(asset), session = session(asset)
    let tone: (Color, Color) = switch shown.tone {
    case .success: (Theme.success, Theme.successBg); case .warning: (Theme.warn, Theme.warnBg); case .danger: (Theme.danger, Theme.dangerBg); case .muted: (Theme.textFaint, Theme.surface)
    }
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: Theme.Space.sm) {
        Text(owner).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        Text(shown.label).font(.system(size: 10, weight: .bold)).foregroundStyle(tone.0).padding(.horizontal, 6).padding(.vertical, 2).background(tone.1, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
      Text("分支 · \(asset.branch ?? "detached")").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textDim).lineLimit(1)
      Text(asset.path).runLine(10, 14).foregroundStyle(Theme.textFaint).lineLimit(2).textSelection(.enabled)
      Text(shown.detail).runLine(10, 14).foregroundStyle(Theme.textDim)
      Flow(spacing: 6) {
        action(session == nil ? "复制路径" : "浏览路径") {
          if let session { model.push(.files(host: feed.computer.id, sid: session, path: "")) } else { UIPasteboard.general.string = asset.path; say("工作树路径已复制到剪贴板。") }
        }
        action("查看摘要") { asking = RunAsk(title: "工作树摘要", message: RunWords.summary(asset), action: "重新检查", cancel: "关闭", destructive: false) { inspect(asset) } }
          .accessibilityLabel("查看工作树摘要：\(owner)")
        action("检查") { inspect(asset) }.disabled(!canManage).opacity(canManage ? 1 : 0.35).accessibilityLabel("检查工作树：\(owner)")
        if canManage, asset.canClean { action("清理", tint: Theme.danger, fill: Theme.dangerBg) { clean(asset) }.accessibilityLabel("清理工作树：\(owner)") }
      }.padding(.top, 2)
    }
    .padding(Theme.Space.sm).frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
  }

  private func action(_ title: String, tint: Color = Theme.accent, fill: Color = Theme.surface, _ run: @escaping () -> Void) -> some View {
    Button(action: run) {
      Text(title).font(.system(size: 11, weight: .bold)).foregroundStyle(tint)
        .padding(.horizontal, Theme.Space.sm).frame(minWidth: 44, minHeight: 44).background(fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }.buttonStyle(PressFade(to: 0.82))
  }

  /// The worker's session, to look at the files through.
  private func session(_ asset: Orchestration.Worktree) -> String? {
    let dispatches = feed.board.dispatches
    return (asset.dispatchId != nil ? dispatches.first { $0.id == asset.dispatchId } : dispatches.first { $0.runId == asset.runId && $0.worktreePath == asset.path })?.sessionId
  }
  private func inspect(_ asset: Orchestration.Worktree) {
    guard canManage else { return }
    let feed = feed, say = say
    Task { do { try await feed.send("worktree.inspect", ["assetId": .string(asset.id)], operation: false, seconds: 60) } catch { say("无法检查工作树：\(Words.error(error))") } }
  }
  private func clean(_ asset: Orchestration.Worktree) {
    let feed = feed, say = say
    asking = RunAsk(title: "清理这个工作树？", message: "将移除主机上的工作树目录：\n\(asset.path)\n\n服务端会在删除前再次检查。分支会保留，方便恢复。", action: "清理工作树") {
      Task { do { try await feed.send("worktree.cleanup", ["assetId": .string(asset.id), "confirm": true], seconds: 60); Haptics.success() } catch { say("无法清理工作树：\(Words.error(error))") } }
    }
  }
}
