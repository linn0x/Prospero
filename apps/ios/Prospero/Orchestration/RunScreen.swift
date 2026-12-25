import ProsperoKit
import SwiftUI

/// One run: how far it is, what it asks, and its tasks.
struct RunScreen: View {
  var computer: Computer
  var run: String
  @Environment(AppModel.self) private var model
  @AppStorage("prospero.runs.flat") private var flat = false
  @State private var launching: RunLaunchSheet.Target?
  @State private var draft: RunDraft?
  @State private var detail: Orchestration.Job?
  @State private var prompt: Prompt?
  @State private var failure: Failure?
  @State private var asking: RunAsk?

  private var feed: RunsFeed { .of(computer) }

  var body: some View {
    let board = feed.board
    Group {
      if let run = board.runs.first(where: { $0.id == run }) { content(run, board.standing(run), board) }
      else if feed.loaded { Empty(title: "这条编排已不存在", symbol: "questionmark.folder") }
      else if let problem = feed.problem { Empty(title: "读不到编排", symbol: "exclamationmark.triangle", text: problem) }
      else { ProgressView() }
    }
    .navigationTitle("编排").navigationBarTitleDisplayMode(.inline)
    .sheet(item: $launching) { RunLaunchSheet(feed: feed, target: $0) }
    .sheet(item: $draft) { RunEditor(feed: feed, draft: $0) }
    .sheet(item: $detail) { RunTaskSheet(feed: feed, task: $0.id) }
    .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    .failure($failure)
    .asking($asking)
    .task { await feed.watch() }
    .onChange(of: computer.orchestration) { _, now in feed.take(now) }
  }

  private func content(_ run: Orchestration.Run, _ standing: Orchestration.Standing, _ board: Orchestration) -> some View {
    let worktrees = board.worktrees.filter { $0.runId == run.id && $0.runDeletedAt == nil }
    let tasks = flat ? standing.tasks.map { (task: $0, depth: 0) } : Orchestration.ordered(standing.tasks)
    return List {
      Section {
        Text(run.objective)
        if !standing.tasks.isEmpty {
          VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: standing.progress)
            Text(RunWords.counts(standing)).font(.footnote).foregroundStyle(.secondary)
          }
        }
        if let automation = run.automation {
          LabeledContent(automation.isRunning ? "自动运行中" : automation.state == "paused" ? "自动运行已暂停" : "自动运行已完成") {
            Text([automation.agent.map(Agents.name), automation.workspace == "run" ? "Run worktree" : "当前目录"].compactMap { $0 }.joined(separator: " · "))
          }
          if let error = automation.lastError, !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red) }
        }
      } footer: { Text(feed.denied ? "这台手机只能查看。要在这里操作，请在电脑上为它开启编排权限。" : RunWords.guide(run, standing)) }

      ForEach(standing.gates) { gate in
        Section("待决策") {
          VStack(alignment: .leading, spacing: 3) {
            Text(gate.question)
            if let task = standing.tasks.first(where: { $0.id == gate.taskId }) { Text(task.title).font(.footnote).foregroundStyle(.secondary) }
          }
          ForEach(gate.options ?? [], id: \.self) { option in Button(option) { Haptics.medium(); resolve(gate, option) } }
          Button("其他回答…") {
            prompt = Prompt(title: "回答", placeholder: "你的决定", action: "提交") { text in
              guard !text.isEmpty else { return "请填写回答。" }
              do { try await feed.send("gate.resolve", ["gateId": .string(gate.id), "decision": .string(text)], operation: false); return nil } catch { return Words.error(error) }
            }
          }
        }
      }

      if !tasks.isEmpty {
        Section("任务") { ForEach(tasks, id: \.task.id) { row($0.task, $0.depth, run, standing, board) } }
      }
      if !worktrees.isEmpty {
        Section("工作树") { ForEach(worktrees) { RunWorktreeRow(feed: feed, asset: $0, failure: $failure, asking: $asking) } }
      }
    }
    .listStyle(.insetGrouped)
    .refreshable { await feed.refresh() }
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        if run.isActive, run.isManual, feed.can("automation") {
          if run.automation?.isRunning == true { Button("暂停", systemImage: "pause.fill") { act { try await feed.send("automation.pause", ["runId": .string(run.id)]) } } }
          else if !standing.tasks.isEmpty { Button(run.automation?.state == "paused" ? "继续" : "自动运行", systemImage: "play.fill") { launching = .automation(run) } }
        }
        menu(run, standing)
      }
    }
  }

  private func menu(_ run: Orchestration.Run, _ standing: Orchestration.Standing) -> some View {
    Menu("更多", systemImage: "ellipsis") {
      Picker("任务排列", selection: $flat) { Text("拓扑").tag(false); Text("列表").tag(true) }
      if let sid = run.coordinatorSessionId { Button("协调者会话", systemImage: "bubble.left") { model.push(.session(host: computer.id, sid: sid)) } }
      if run.isActive {
        if feed.can("graph"), run.automation?.isRunning != true { Button("编辑任务", systemImage: "pencil") { draft = RunDraft(run, standing.tasks) } }
        if feed.can("run-lifecycle") {
          Divider()
          Button("完成", systemImage: "checkmark.circle") { complete(run, standing) }
          Button("放弃", systemImage: "xmark.circle", role: .destructive) { abandon(run, standing) }
        }
      }
      if feed.can("management") { Button("删除", systemImage: "trash", role: .destructive) { remove(run) } }
    }
  }

  private func row(_ task: Orchestration.Job, _ depth: Int, _ run: Orchestration.Run, _ standing: Orchestration.Standing, _ board: Orchestration) -> some View {
    let mark = RunWords.task(task.status, ready: standing.ready.contains(task.id))
    return Button { detail = task } label: {
      HStack(spacing: 10) {
        Image(systemName: mark.symbol).foregroundStyle(mark.color)
        VStack(alignment: .leading, spacing: 2) {
          Text(task.title).foregroundStyle(.primary).lineLimit(2)
          Text(mark.text).font(.footnote).foregroundStyle(.secondary)
        }
        Spacer(minLength: 4)
        if standing.working[task.id] != nil { ProgressView().controlSize(.mini) }
      }
      // What a task waits for is above it and less indented.
      .padding(.leading, CGFloat(min(depth, 6)) * 16)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .swipeActions(edge: .trailing) { actions(task, run, standing, board, swipe: true) }
    .contextMenu { actions(task, run, standing, board, swipe: false) }
  }

  @ViewBuilder private func actions(_ task: Orchestration.Job, _ run: Orchestration.Run, _ standing: Orchestration.Standing, _ board: Orchestration, swipe: Bool) -> some View {
    let worker = standing.working[task.id]
    let last = worker ?? board.dispatches.filter { $0.taskId == task.id }.max { ($0.startedAt ?? 0) < ($1.startedAt ?? 0) }
    if run.isActive {
      if worker != nil {
        if feed.can("lifecycle") { Button("停止", systemImage: "stop.circle") { stop(task) }.tint(.red) }
      } else {
        if task.status == "pending", standing.ready.contains(task.id), feed.can("manual"), run.automation?.isRunning != true {
          Button("派发", systemImage: "paperplane") { launching = .worker(task) }.tint(.accent)
        }
        if ["failed", "cancelled"].contains(task.status), feed.can("lifecycle") {
          Button("重试", systemImage: "arrow.clockwise") { Haptics.medium(); act { try await feed.send("task.retry", ["taskId": .string(task.id)]) } }.tint(.orange)
        }
        if ["pending", "blocked", "failed"].contains(task.status), feed.can("lifecycle") { Button("取消", systemImage: "minus.circle") { cancel(task) }.tint(.gray) }
      }
    }
    if let last { Button("打开会话", systemImage: "bubble.left") { model.push(.session(host: computer.id, sid: last.sessionId)) }.tint(.indigo) }
    if !swipe { Button("详情", systemImage: "info.circle") { detail = task } }
  }

  private func act(_ work: @escaping () async throws -> Void) { Task { do { try await work() } catch { failure = Failure(text: Words.error(error)) } } }

  private func resolve(_ gate: Orchestration.Gate, _ decision: String) {
    act { try await feed.send("gate.resolve", ["gateId": .string(gate.id), "decision": .string(decision)], operation: false) }
  }
  private func stop(_ task: Orchestration.Job) {
    asking = RunAsk(title: "停止这个 worker？", message: "请求停止“\(task.title)”。确认退出后才能重试。", action: "停止 worker") {
      act { try await feed.send("worker.stop", ["taskId": .string(task.id), "reason": "由移动端用户停止 worker"], seconds: 60) }
    }
  }
  private func cancel(_ task: Orchestration.Job) {
    asking = RunAsk(title: "取消这个任务？", message: "“\(task.title)”会变为已取消；依赖它的任务不会自动放行。", action: "取消任务") {
      act { try await feed.send("task.cancel", ["taskId": .string(task.id), "reason": "由移动端用户取消"]) }
    }
  }
  private func complete(_ run: Orchestration.Run, _ standing: Orchestration.Standing) {
    guard standing.canComplete else {
      let open = standing.tasks.filter { $0.status != "done" && $0.status != "cancelled" }.count
      let blockers = [standing.working.isEmpty ? nil : "\(standing.working.count) 个 worker 仍在运行", open > 0 ? "\(open) 个任务尚未结束" : nil,
        standing.gates.isEmpty ? nil : "\(standing.gates.count) 个待决策", run.automation?.isRunning == true ? "自动运行仍在进行" : nil].compactMap { $0 }
      failure = Failure(text: "暂时不能完成：" + blockers.joined(separator: "；") + "。")
      return
    }
    asking = RunAsk(title: "标记为已完成？", message: "这条编排会进入只读的历史。", action: "完成") { act { try await feed.send("run.complete", ["runId": .string(run.id)]); Haptics.success() } }
  }
  private func abandon(_ run: Orchestration.Run, _ standing: Orchestration.Standing) {
    guard standing.working.isEmpty else { failure = Failure(text: "还有 \(standing.working.count) 个 worker 正在运行。请先停止它们。"); return }
    asking = RunAsk(title: "放弃这条编排？", message: "它会进入只读的历史；尚未执行的任务和待决策会一并取消。", action: "放弃") { act { try await feed.send("run.abandon", ["runId": .string(run.id)]) } }
  }
  private func remove(_ run: Orchestration.Run) {
    let check = feed.removal(run)
    if let refusal = check.refusal { failure = Failure(text: refusal); return }
    asking = RunAsk(title: "删除这条编排？", message: check.message, action: "删除") {
      act {
        try await feed.send("run.delete", ["runId": .string(run.id)])
        if model.path.last == .run(host: computer.id, run: run.id) { model.path.removeLast() }
      }
    }
  }
}

/// All of one task: what was asked, what came of it, who worked on it.
private struct RunTaskSheet: View {
  var feed: RunsFeed
  var task: String
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let board = feed.board
    NavigationStack {
      List {
        if let task = board.tasks.first(where: { $0.id == task }) {
          let deps = (task.deps ?? []).compactMap { id in board.tasks.first { $0.id == id } }
          let tries = board.dispatches.filter { $0.taskId == task.id }.sorted { ($0.startedAt ?? 0) > ($1.startedAt ?? 0) }
          Section {
            Text(task.title).font(.headline)
            if let spec = task.spec, !spec.isEmpty { Text(spec).textSelection(.enabled) }
          }
          if let result = task.result, !result.isEmpty { Section("结果") { Text(result).textSelection(.enabled) } }
          if !deps.isEmpty {
            Section("依赖") { ForEach(deps) { dep in LabeledContent(dep.title) { Text(RunWords.task(dep.status, ready: true).text) } } }
          }
          if !tries.isEmpty {
            Section("派发记录") {
              ForEach(tries) { attempt in
                Button { dismiss(); model.push(.session(host: feed.computer.id, sid: attempt.sessionId)) } label: {
                  VStack(alignment: .leading, spacing: 3) {
                    Text([RunWords.dispatch(attempt.state), attempt.startedAt.map { Words.ago($0) }].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.primary)
                    if let outcome = attempt.outcome, !outcome.isEmpty { Text(outcome).font(.footnote).foregroundStyle(.secondary).lineLimit(4) }
                    if let path = attempt.worktreePath, !path.isEmpty { Text(Words.short(path)).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head) }
                  }
                }
              }
            }
          }
        }
      }
      .navigationTitle(board.tasks.first { $0.id == task }.map { RunWords.task($0.status, ready: true).text } ?? "任务").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
    .presentationDetents([.medium, .large])
  }
}
