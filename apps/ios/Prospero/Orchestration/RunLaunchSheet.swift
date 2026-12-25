import ProsperoKit
import SwiftUI

/// Who works and where: for one task, or for the whole run on its own.
struct RunLaunchSheet: View {
  enum Target: Identifiable {
    case worker(Orchestration.Job), automation(Orchestration.Run)
    var id: String { switch self { case .worker(let task): "w" + task.id; case .automation(let run): "a" + run.id } }
  }
  var feed: RunsFeed
  var target: Target
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var agent = "codex"
  @State private var auth = NewSessionSheet.Auth.standard
  @State private var policy = "standard"
  @State private var folder = ""
  @State private var isolated = true
  @State private var accounts: [Account] = []
  @State private var sources: [ModelSource] = []
  @State private var picking = false
  @State private var confirmYolo = false
  @State private var busy = false
  @State private var failure: Failure?
  /// The same for every try from this sheet, so that a second tap starts no second worker.
  @State private var operation = UUID().uuidString.lowercased()

  private var computer: Computer { feed.computer }
  private var automation: Orchestration.Automation? { if case .automation(let run) = target { run.automation } else { nil } }
  private var isWorker: Bool { if case .worker = target { true } else { false } }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          ChipRow(title: "Agent") { Chips(options: RunWords.workers, selection: $agent) { name in HStack(spacing: 6) { AgentGlyph(agent: name, size: 15); Text(Agents.name(name)) } } }
          let logins: [NewSessionSheet.Auth] = [.standard] + accounts.subscriptions.filter { $0.agent.rawValue == agent }.map { NewSessionSheet.Auth.account($0.id) } + routes.map(\.tag)
          if logins.count > 1 {
            ChipRow(title: "登录") {
              Chips(logins, selection: $auth) { login in
                switch login {
                case .standard: "默认"
                case .account(let id): accounts.subscriptions.first { $0.id == id }?.name ?? "订阅"
                default: routes.first { $0.tag == login }.map { "\($0.source.name) · \($0.route.name)" } ?? "API"
                }
              }
            }
          }
          ChipRow(title: "审批") {
            Chips(["strict", "standard", "yolo"], selection: Binding(get: { policy }, set: { if $0 == "yolo" { confirmYolo = true } else { policy = $0 } })) { ["strict": "严格", "standard": "标准", "yolo": "YOLO"][$0] ?? $0 }
          }
        } footer: {
          if !isWorker { Text("电脑会按依赖逐个派发；只有 worker 交付后才启动下游任务。") }
        }
        Section {
          Menu {
            ForEach(known, id: \.self) { path in Button(Words.short(path)) { folder = path } }
            Divider()
            Button("浏览电脑上的文件夹…", systemImage: "folder") { picking = true }
          } label: {
            HStack {
              Image(systemName: "folder").foregroundStyle(.tint)
              Text(folder.isEmpty ? "选择文件夹" : Words.short(folder)).foregroundStyle(folder.isEmpty ? .secondary : .primary).lineLimit(1).truncationMode(.head)
              Spacer()
              Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(.tertiary)
            }
          }
          ChipRow(title: "工作目录") { Chips([true, false], selection: $isolated) { $0 ? (isWorker ? "新 worktree（隔离）" : "Run worktree") : "当前目录" } }
        } header: { Text("工作区") } footer: {
          Text(isWorker ? "新 worktree 让这个 worker 在自己的分支里改动；当前目录会直接修改原工作区。" : "Run worktree 隔离整张编排，但所有任务共享它；当前目录会直接修改原工作区。")
        }
      }
      .navigationTitle(isWorker ? "派发任务" : automation?.state == "paused" ? "继续自动运行" : "自动运行").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          if busy { ProgressView() } else { Button(isWorker ? "派发" : "开始", action: start).disabled(folder.isEmpty || !computer.isOnline) }
        }
      }
      .sheet(isPresented: $picking) { FolderPicker(computer: computer) { folder = $0 } }
      .confirmationDialog("YOLO 模式", isPresented: $confirmYolo, titleVisibility: .visible) {
        Button("不再询问，直接执行", role: .destructive) { policy = "yolo" }
      } message: { Text("agent 会不经询问地执行命令和改文件。只在你信任这个文件夹里的内容时使用。") }
      .failure($failure)
    }
    .interactiveDismissDisabled(busy)
    .task {
      if let automation {
        if let old = automation.agent, RunWords.workers.contains(old) { agent = old }
        if let account = automation.accountId { auth = .account(account) }
        policy = automation.approvalPolicy ?? policy
        isolated = automation.workspace != "current"
      }
      folder = automation?.cwd ?? known.first ?? ""
      accounts = (try? await computer.account("agent.accounts.list").accounts) ?? []
      sources = (try? await computer.sources(.list).sources) ?? []
    }
    .onChange(of: agent) { auth = .standard }
  }

  /// Folders used before on this computer, the latest first.
  private var known: [String] {
    let prefs = model.prefs(computer.id)
    var seen = Set<String>()
    return (computer.sessions.values.sorted { $0.createdAt > $1.createdAt }.map(\.cwd) + prefs.workspaces).filter { !prefs.hidden.contains($0) && seen.insert($0).inserted }.prefix(12).map { $0 }
  }
  private var routes: [(source: ModelSource, route: ModelSource.Route, tag: NewSessionSheet.Auth)] {
    let kind = Agents.chat.contains(agent) ? "structured" : "pty"
    return sources.flatMap { source in source.routes(for: agent, kind).compactMap { route in route.id.map { (source, route, NewSessionSheet.Auth.route(source: source.id, route: $0)) } } }
  }

  private func start() {
    busy = true
    Task {
      defer { busy = false }
      do {
        var account: String?
        switch auth {
        case .standard: break
        case .account(let id): account = id
        case .route(let sourceId, let routeId):
          if let source = sources.first(where: { $0.id == sourceId }) { account = try await computer.sources(.bind(source, route: routeId, key: nil, agent: agent)).accountId }
        }
        var fields: [String: JSON?] = ["operationId": .string(operation), "agent": .string(agent), "accountId": account.map(JSON.string), "approvalPolicy": .string(policy), "cwd": .string(folder)]
        switch target {
        case .worker(let task):
          fields["taskId"] = .string(task.id); fields["worktree"] = isolated ? "new" : "none"
          try await feed.send("worker.start", fields, seconds: 200)
        case .automation(let run):
          fields["runId"] = .string(run.id); fields["workspace"] = isolated ? "run" : "current"
          try await feed.send("automation.start", fields, seconds: 200)
        }
        Haptics.success()
        dismiss()
      } catch { failure = Failure(text: Words.error(error)) }
    }
  }
}

/// A worktree a run or a worker left on the computer.
struct RunWorktreeRow: View {
  var feed: RunsFeed
  var asset: Orchestration.Worktree
  var failure: Binding<Failure?>
  var asking: Binding<RunAsk?>
  @Environment(AppModel.self) private var model
  @State private var summary = false

  /// The worker's session, when it is still known here, to look at the files through.
  private var session: String? {
    feed.board.dispatches.first { $0.id == asset.dispatchId }.map(\.sessionId).flatMap { feed.computer.sessions[$0] == nil ? nil : $0 }
  }
  private var owner: String {
    if asset.kind == "run" { return "共享 Run 工作树" }
    return "worker：" + (feed.board.tasks.first { $0.id == asset.taskId }?.title ?? "已删除任务")
  }
  private var canAct: Bool { feed.can("worktrees") && asset.standing != "cleaned" }

  var body: some View {
    let state = RunWords.worktree(asset)
    Button { summary = true } label: {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text(owner).foregroundStyle(.primary).lineLimit(1)
          Text([Words.short(asset.path), asset.branch].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
        }
        Spacer(minLength: 4)
        Text(state.text).font(.caption.weight(.medium)).foregroundStyle(state.color)
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .swipeActions(edge: .trailing) {
      if canAct {
        if asset.canClean { Button("清理", systemImage: "trash", action: clean).tint(.red) }
        Button("检查", systemImage: "checkmark.shield", action: inspect).tint(.indigo)
      }
    }
    .contextMenu {
      if canAct { Button("检查", systemImage: "checkmark.shield", action: inspect) }
      Button("摘要", systemImage: "doc.text") { summary = true }
      if let session { Button("浏览文件", systemImage: "folder") { model.push(.files(host: feed.computer.id, sid: session, path: "")) } }
      Button("复制路径", systemImage: "doc.on.doc") { UIPasteboard.general.string = asset.path; model.say("已复制路径") }
      if canAct, asset.canClean { Button("清理", systemImage: "trash", role: .destructive, action: clean) }
    }
    .alert("工作树摘要", isPresented: $summary) {
      if canAct { Button("重新检查", action: inspect) }
      Button("关闭", role: .cancel) {}
    } message: { Text(RunWords.summary(asset)) }
  }

  private func inspect() {
    Task {
      do { try await feed.send("worktree.inspect", ["assetId": .string(asset.id)], operation: false, seconds: 60); model.say(RunWords.worktree(feed.board.worktrees.first { $0.id == asset.id } ?? asset).text) }
      catch { failure.wrappedValue = Failure(text: Words.error(error)) }
    }
  }
  private func clean() {
    asking.wrappedValue = RunAsk(title: "清理这个工作树？", message: "电脑会在删除前再检查一遍。目录会被移除，分支保留。", action: "清理") {
      Task {
        do { try await feed.send("worktree.cleanup", ["assetId": .string(asset.id), "confirm": true], seconds: 60); Haptics.success() }
        catch { failure.wrappedValue = Failure(text: Words.error(error)) }
      }
    }
  }
}
