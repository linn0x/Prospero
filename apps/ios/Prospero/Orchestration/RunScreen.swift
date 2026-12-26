import ProsperoKit
import SwiftUI

/// The page of orchestration with one run already chosen, for a link that names it.
struct RunScreen: View {
  var computer: Computer
  var run: String
  var body: some View { RunsPage(feed: .of(computer), requested: run) }
}

/// The chosen run: what it is for, how far it is, what it asks, and its tasks as a graph or a list.
struct RunSection: View {
  var feed: RunsFeed
  var run: Orchestration.Run
  @Binding var form: RunForm?
  @Binding var workerFolder: String
  @Binding var asking: RunAsk?
  var say: (String) -> Void
  var editGraph: ([Orchestration.Job]) -> Void
  /// The run was completed or given up.
  var ended: () -> Void
  var deleted: () -> Void

  @Environment(AppModel.self) private var model
  @State private var listed = false
  @State private var focus: String?
  @State private var answers: [String: String] = [:]
  @State private var automationFolder = ""

  private var computer: Computer { feed.computer }
  private var automationRunning: Bool { run.automation?.isRunning == true }

  var body: some View {
    let board = feed.board, standing = board.standing(run), tasks = standing.tasks
    let worktrees = board.worktrees.filter { $0.runId == run.id && $0.runDeletedAt == nil }
    let chosen = tasks.first { $0.id == focus } ?? tasks.first
    VStack(alignment: .leading, spacing: Theme.Space.md) {
      header(standing)
      state(standing)
      if !standing.gates.isEmpty { gates(standing) }
      if let automation = run.automation { automated(automation) }
      if !worktrees.isEmpty || feed.can("worktrees") { RunWorktrees(feed: feed, assets: worktrees, say: say, asking: $asking) }
      Text(!run.isActive ? "此 Run 已结束，只读。" : run.isManual ? "此 Run 由你手工派发；可编辑任务图并派发 Ready 任务。" : "此 Run 由协调者派发并维护任务图；可在当前页查看 worker 和处理 Gate。")
        .runLine(13, 19).foregroundStyle(Theme.textDim)

      if !tasks.isEmpty {
        HStack(spacing: 0) { view("拓扑", !listed) { listed = false }; view("列表", listed) { listed = true } }
          .padding(3).background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        if !listed {
          RunTopology(nodes: tasks.map { .init(id: $0.id, title: $0.title, deps: $0.deps ?? [], status: $0.status) }, selected: chosen?.id) { focus = $0 }
          Text("点选节点查看说明、派发或打开 worker。").runLine(11.5, 16).foregroundStyle(Theme.textDim)
        }
      }

      switch form {
      case .task: RunTaskEditor(feed: feed, run: run.id, tasks: tasks, close: { form = nil }, say: say)
      case .automation: RunLaunchCard(feed: feed, target: .automation(run), folder: $automationFolder, close: { form = nil }, say: say)
      case .worker(let id):
        if let task = tasks.first(where: { $0.id == id }) { RunLaunchCard(feed: feed, target: .worker(task), folder: $workerFolder, close: { form = nil }, say: say).id(id) }
      default: EmptyView()
      }

      LazyVStack(spacing: Theme.Space.sm) {
        ForEach(listed ? tasks : chosen.map { [$0] } ?? []) { card($0, standing, board) }
        if tasks.isEmpty {
          Text(run.isManual ? "还没有任务。先添加任务，再选择 Agent 派发。" : "协调者还没有创建任务。")
            .runLine(13, 18).foregroundStyle(Theme.textDim).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 28)
        }
      }
    }
  }

  // MARK: The head

  private func header(_ standing: Orchestration.Standing) -> some View {
    let manual = run.isManual && feed.can("manual") && run.isActive
    return HStack(alignment: .top, spacing: Theme.Space.md) {
      VStack(alignment: .leading, spacing: Theme.Space.sm) {
        Flow(spacing: 6) {
          badge(RunWords.label(run), Theme.accent, Theme.accentBg)
          badge(RunWords.run(run.status), Theme.success, Theme.successBg)
          badge("r\(run.graphRevision ?? 0)", Theme.textFaint, .clear)
          if !standing.gates.isEmpty { badge("\(standing.gates.count) 个 Gate", Theme.warn, Theme.warnBg) }
        }
        Text(run.objective).runLine(20, 27, .bold).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
      }.frame(maxWidth: .infinity, alignment: .leading)
      if run.isActive, manual || feed.can("management") || feed.can("run-lifecycle") {
        VStack(alignment: .trailing, spacing: Theme.Space.sm) {
          if manual, feed.can("automation") {
            if automationRunning { RunPill(title: "暂停自动", tint: Theme.warn, fill: Theme.warnBg) { send("automation.pause", ["runId": .string(run.id)], "无法暂停自动执行") } }
            else { RunPill(title: run.automation?.state == "paused" ? "继续自动" : "自动运行") { automationFolder = run.automation?.cwd ?? ""; form = .automation } }
          }
          if manual, !automationRunning {
            if feed.can("graph") { RunPill(title: "编辑图") { editGraph(standing.tasks) } }
            RunPill(title: "任务", symbol: "plus") { form = .task }.accessibilityLabel("添加任务")
          }
          if feed.can("run-lifecycle") {
            HStack(spacing: Theme.Space.sm) {
              RunPill(title: "完成", symbol: "checkmark.circle.fill", tint: Theme.success, fill: Theme.successBg) { complete(standing) }.accessibilityLabel("标记 Goal 已完成")
              RunPill(title: "放弃", tint: Theme.danger, fill: Theme.dangerBg) { abandon(standing) }.accessibilityLabel("放弃 Goal")
            }
          }
          if feed.can("management") {
            Button { remove(standing) } label: {
              Image(systemName: "trash").font(.system(size: 13)).foregroundStyle(Theme.danger).frame(width: 32, height: 32).background(Theme.dangerBg, in: Circle())
            }.buttonStyle(PressFade(to: 0.82)).accessibilityLabel("删除编排")
          }
        }
      }
    }
  }
  private func badge(_ text: String, _ tint: Color, _ fill: Color) -> some View {
    Text(text).font(.system(size: 10, weight: .bold)).foregroundStyle(tint).padding(.horizontal, 7).padding(.vertical, 3).background(fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
  }

  private func state(_ standing: Orchestration.Standing) -> some View {
    let guide = RunWords.guide(run, standing, truncated: feed.board.executionsTruncated)
    return VStack(alignment: .leading, spacing: Theme.Space.sm) {
      HStack(spacing: Theme.Space.sm) {
        Text("进度 \(standing.done)/\(standing.tasks.count) 已完成").font(.system(size: 13, weight: .heavy)).foregroundStyle(Theme.text)
        Spacer(minLength: 0)
        HStack(spacing: 5) {
          if !standing.working.isEmpty { stat("\(standing.working.count) 运行中") }
          if !standing.ready.isEmpty { stat("\(standing.ready.count) Ready") }
          if standing.failed > 0 { stat("\(standing.failed) 失败", Theme.danger, Theme.dangerBg) }
          if standing.blocked > 0 { stat("\(standing.blocked) 阻塞") }
          if !standing.gates.isEmpty { stat("\(standing.gates.count) Gate", Theme.warn, Theme.warnBg) }
        }
      }
      Text(guide.text).runLine(12, 18).foregroundStyle(Theme.textDim)
      if let id = guide.gateTask, standing.tasks.contains(where: { $0.id == id }) { locate("定位关联任务", id) }
    }
    .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }
  private func stat(_ text: String, _ tint: Color = Theme.textDim, _ fill: Color = Theme.surface) -> some View {
    Text(text).font(.system(size: 10, weight: .bold)).foregroundStyle(tint).padding(.horizontal, 6).padding(.vertical, 2).background(fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
  private func locate(_ title: String, _ task: String) -> some View {
    Button { listed = false; focus = task; form = nil } label: {
      HStack(spacing: 6) {
        Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 12))
        Text(title).font(.system(size: 12, weight: .bold)).lineLimit(1)
      }.foregroundStyle(Theme.accent).padding(.horizontal, Theme.Space.md).frame(minHeight: 44)
    }.buttonStyle(PressRow(radius: Theme.Radius.sm, fill: Theme.accentBg))
  }

  private func gates(_ standing: Orchestration.Standing) -> some View {
    let can = run.isActive && computer.isOnline
    return VStack(alignment: .leading, spacing: Theme.Space.sm) {
      Text("待处理 Gate").font(.system(size: 13, weight: .heavy)).foregroundStyle(Theme.warn)
      ForEach(standing.gates) { gate in
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
          Text(gate.question).runLine(13, 19, .bold).foregroundStyle(Theme.text)
          if let task = standing.tasks.first(where: { $0.id == gate.taskId }) { locate("定位任务：\(task.title)", task.id) }
          if let options = gate.options, !options.isEmpty {
            Flow(spacing: Theme.Space.sm) {
              ForEach(options, id: \.self) { option in
                Button { Haptics.medium(); resolve(gate, option) } label: {
                  Text(option).font(.system(size: 12, weight: .heavy)).foregroundStyle(Theme.accent).padding(.horizontal, Theme.Space.md).frame(minHeight: 44)
                }
                .buttonStyle(PressRow(radius: Theme.Radius.sm, fill: Theme.accentDim)).disabled(!can).opacity(can ? 1 : 0.35)
                .accessibilityLabel("回答 Gate：\(option)")
              }
            }
          } else {
            let decision = (answers[gate.id] ?? "").trimmingCharacters(in: .whitespaces)
            HStack(spacing: Theme.Space.sm) {
              TextField("", text: Binding(get: { answers[gate.id] ?? "" }, set: { answers[gate.id] = $0 }), prompt: Text("输入决定").foregroundStyle(Theme.textFaint))
                .font(.system(size: 13)).foregroundStyle(Theme.text).tint(Theme.accent).disabled(!can)
                .padding(.horizontal, Theme.Space.md).frame(minHeight: 44).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                .accessibilityLabel("输入 Gate 决定")
              Button { resolve(gate, decision) } label: {
                Text("确认").font(.system(size: 12, weight: .heavy)).foregroundStyle(Theme.onAccent).padding(.horizontal, Theme.Space.md).frame(minWidth: 44, minHeight: 44)
                  .background(Theme.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
              }
              .buttonStyle(PressFade(to: 0.82)).disabled(!can || decision.isEmpty).opacity(!can || decision.isEmpty ? 0.35 : 1)
              .accessibilityLabel("确认 Gate 决定")
            }
          }
        }
        .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
      }
    }
    .padding(Theme.Space.md).background(Theme.warnBg, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }

  private func automated(_ automation: Orchestration.Automation) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: Theme.Space.sm) {
        Text("自动执行 · \(automation.state)").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.accent)
        Spacer(minLength: 0)
        Text(automation.agent ?? "").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textDim)
      }
      Text("\(automation.workspace == "run" ? "共享 Run worktree" : "当前目录") · \(automation.workspacePath ?? "")").runLine(11.5, 16).foregroundStyle(Theme.textDim).lineLimit(2)
      if let error = automation.lastError, !error.isEmpty { Text(error).runLine(12, 17).foregroundStyle(Theme.warn) }
    }
    .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.accentBg, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }

  private func view(_ title: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
    Button { if !on { Haptics.select(); action() } } label: {
      Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(on ? Theme.text : Theme.textFaint)
        .frame(minWidth: 66, minHeight: 30).background(on ? Theme.surfaceRaised : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(on ? [.isSelected] : [])
  }

  // MARK: A task

  private func card(_ task: Orchestration.Job, _ standing: Orchestration.Standing, _ board: Orchestration) -> some View {
    let execution = board.execution(of: task.id), operation = board.operation(of: task.id)
    let attempt = execution?.identity.attemptId ?? operation?.attemptId
    // With part of the executions missing, a task without one may still have a try the phone was not told of.
    let incomplete = board.executionsTruncated && execution == nil
    let ready = !incomplete && standing.ready.contains(task.id), worker = standing.working[task.id]
    let last = worker ?? board.dispatches.filter { $0.taskId == task.id }.max { ($0.startedAt ?? 0) < ($1.startedAt ?? 0) }
    let names = (task.deps ?? []).map { id in standing.tasks.first { $0.id == id }?.title ?? id }.joined(separator: "、")
    let lifecycle = run.isActive && feed.can("lifecycle")
    return VStack(alignment: .leading, spacing: Theme.Space.sm) {
      HStack(alignment: .top, spacing: Theme.Space.sm) {
        Circle().fill(RunWords.color(task.status)).frame(width: 8, height: 8).padding(.top, 5)
        VStack(alignment: .leading, spacing: 3) {
          Text(task.title).font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
          Text((ready ? "Ready" : RunWords.task(task.status)) + (names.isEmpty ? "" : " · 依赖：\(names)")).font(Theme.meta).foregroundStyle(Theme.textDim)
        }
      }
      if let notice = Orchestration.runtimeStatus(execution, operation) { Text(notice).font(Theme.meta).foregroundStyle(Theme.textDim) }
      if let operation { Text("操作：\(operation.operationId) · \(operation.state)").font(Theme.meta).foregroundStyle(Theme.textDim).textSelection(.enabled) }
      if let execution { Text("执行：\(execution.identity.attemptId) · 代次 \(execution.identity.executionEpoch)").font(Theme.meta).foregroundStyle(Theme.textDim).textSelection(.enabled) }
      if incomplete { Text("执行状态快照不完整，等待查询确认。").font(Theme.meta).foregroundStyle(Theme.textDim) }
      if let spec = task.spec, !spec.isEmpty { Text(spec).runLine(13, 19).foregroundStyle(Theme.textDim) }
      if let result = task.result, !result.isEmpty {
        Text(result).runLine(12, 18).foregroundStyle(Theme.success).textSelection(.enabled)
          .padding(Theme.Space.sm).frame(maxWidth: .infinity, alignment: .leading).background(Theme.successBg, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
      }
      let stop = lifecycle && worker != nil, cancel = lifecycle && worker == nil && ["pending", "blocked"].contains(task.status)
      let retry = lifecycle && task.status == "failed" && execution?.isPending != true && !incomplete, dispatch = run.isActive && run.isManual && !automationRunning && ready && feed.can("manual")
      let detail = attempt != nil && computer.has("executions.query.v1"), receipt = operation != nil && computer.has("operations.query.v1")
      if detail || receipt || stop || cancel || retry || dispatch || last != nil {
        Flow(spacing: Theme.Space.sm) {
          if detail, let attempt { button("执行详情", nil, Theme.accent) { look(execution: attempt) }.accessibilityLabel("查询执行状态") }
          if receipt, let operation { button("查询操作", nil, Theme.accent) { look(operation: operation.operationId) }.accessibilityLabel("查询原操作回执") }
          if stop { button("停止", "stop.circle", Theme.danger, Theme.dangerBg) { self.stop(task) } }
          if cancel { button("取消任务", nil, Theme.danger, Theme.dangerBg) { self.cancel(task) } }
          if retry { button("重试", "arrow.clockwise", Theme.accent) { Haptics.medium(); send("task.retry", ["taskId": .string(task.id)], "无法重试任务") } }
          if dispatch { button("派发", "play.fill", Theme.accent) { form = .worker(task.id) } }
          if let last { button("打开 worker", "bubble.left.and.text.bubble.right", Theme.textDim, weight: .semibold) { model.push(.session(host: computer.id, sid: last.sessionId)) } }
        }
      }
    }
    .padding(Theme.Space.lg).frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }
  private func button(_ title: String, _ symbol: String?, _ tint: Color, _ fill: Color = Theme.surfaceRaised, weight: Font.Weight = .bold, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 5) {
        if let symbol { Image(systemName: symbol).font(.system(size: 10)) }
        Text(title).font(.system(size: 12, weight: weight))
      }.foregroundStyle(tint).padding(.horizontal, Theme.Space.md).frame(minHeight: 32).background(fill, in: Capsule())
    }.buttonStyle(PressFade(to: 0.82)).accessibilityLabel(title)
  }

  // MARK: What is sent

  /// The old page said what failed in its banner, not in an alert.
  private func send(_ type: String, _ fields: [String: JSON?], _ failed: String, operation: Bool = true, seconds: Double = 30, then: (@MainActor () -> Void)? = nil) {
    let feed = feed, say = say
    Task { do { try await feed.send(type, fields, operation: operation, seconds: seconds); then?() } catch { say("\(failed)：\(Words.error(error))") } }
  }
  /// Asks the computer anew what became of one try, and shows it as the old page did.
  private func look(execution attempt: String) {
    let computer = computer
    Task {
      do {
        let reply = try await computer.orchestrate("execution.get", ["attemptId": .string(attempt)], answer: ["orchestration.execution.result"], seconds: 7)
        if let message = reply["error"]?["message"]?.string { say(message); return }
        guard let data = try? JSONEncoder().encode(reply["execution"] ?? .null), let found = try? JSONDecoder().decode(Orchestration.Execution.self, from: data), found.identity.attemptId == attempt else { say("执行回执身份不匹配"); return }
        asking = RunAsk(title: "执行状态", message: "\(Orchestration.runtimeStatus(found) ?? found.state)\n\(found.identity.attemptId)\n代次 \(found.identity.executionEpoch) · \(found.resultState)")
      } catch { say(Words.error(error)) }
    }
  }
  private func look(operation id: String) {
    let computer = computer
    Task {
      do {
        let reply = try await computer.orchestrate("operation.get", ["operationId": .string(id)], answer: ["orchestration.operation.result"], seconds: 7)
        if let message = reply["error"]?["message"]?.string { say(message); return }
        guard let data = try? JSONEncoder().encode(reply["operation"] ?? .null), let found = try? JSONDecoder().decode(Orchestration.Operation.self, from: data), found.operationId == id else { say("操作回执身份不匹配"); return }
        asking = RunAsk(title: "操作回执", message: "\(found.operationId)\n\(found.state) · \(found.effectState ?? "")\n\(found.waitReason ?? "")")
      } catch { say(Words.error(error)) }
    }
  }
  private func resolve(_ gate: Orchestration.Gate, _ decision: String) {
    guard computer.isOnline else { say("连接电脑后才能处理 Gate。"); return }
    send("gate.resolve", ["gateId": .string(gate.id), "decision": .string(decision)], "无法处理 Gate", operation: false)
  }
  private func stop(_ task: Orchestration.Job) {
    asking = RunAsk(title: "停止这个 worker？", message: "请求停止“\(task.title)”。停止确认前仍保留执行占用，确认退出后才能重试。", action: "停止 worker") {
      send("worker.stop", ["taskId": .string(task.id), "reason": "由移动端用户停止 worker"], "无法停止 worker", seconds: 60)
    }
  }
  private func cancel(_ task: Orchestration.Job) {
    asking = RunAsk(title: "取消这个任务？", message: "“\(task.title)”会变为已取消；依赖它的下游任务不会自动放行。", action: "取消任务", cancel: "返回") {
      send("task.cancel", ["taskId": .string(task.id), "reason": "由移动端用户取消"], "无法取消任务")
    }
  }
  private func complete(_ standing: Orchestration.Standing) {
    let open = standing.tasks.filter { $0.status != "done" && $0.status != "cancelled" }.count
    let blockers = [standing.working.isEmpty ? nil : "\(standing.working.count) 个 worker 仍在运行", open > 0 ? "\(open) 个任务尚未结束" : nil,
      standing.gates.isEmpty ? nil : "\(standing.gates.count) 个 Gate 待处理", automationRunning ? "自动执行仍在运行" : nil].compactMap { $0 }
    guard blockers.isEmpty else { asking = RunAsk(title: "暂时不能完成", message: blockers.joined(separator: "；") + "。请先处理后再完成 Goal。"); return }
    asking = RunAsk(title: "标记为已完成？", message: "“\(run.objective)”会进入只读历史，关联会话默认折叠。", action: "完成", destructive: false) {
      send("run.complete", ["runId": .string(run.id)], "无法完成 Goal") { Haptics.success() }
      ended()
    }
  }
  private func abandon(_ standing: Orchestration.Standing) {
    guard standing.working.isEmpty else { asking = RunAsk(title: "暂时不能放弃", message: "还有 \(standing.working.count) 个 worker 正在运行。请先停止它们，避免留下游离工作。"); return }
    asking = RunAsk(title: "放弃这条 Goal？", message: "“\(run.objective)”会进入只读历史；尚未执行的任务和待处理 Gate 会一并取消。", action: "放弃 Goal", cancel: "返回") {
      send("run.abandon", ["runId": .string(run.id)], "无法放弃 Goal")
      ended()
    }
  }
  private func remove(_ standing: Orchestration.Standing) {
    guard standing.working.isEmpty else { asking = RunAsk(title: "暂时不能删除", message: "还有 \(standing.working.count) 个 worker 正在运行。请先完成或停止这些会话，再删除编排。"); return }
    let board = feed.board, all = board.worktrees.filter { $0.runId == run.id && $0.runDeletedAt == nil }, kept = all.filter { $0.state != "cleaned" }
    var notice = ""
    if !kept.isEmpty {
      let places = kept.map { asset in (asset.kind == "run" ? "共享 Run" : "worker：\(board.tasks.first { $0.id == asset.taskId }?.title ?? asset.taskId ?? "已删除任务")") + "\n\(asset.path)" }.joined(separator: "\n\n")
      notice = "\n\n删除编排不会清理全部 \(kept.count) 个关联工作树（其中 \(kept.filter { $0.kind == "worker" }.count) 个 worker 工作树）。它们会保留在主机上：\n\(places)"
    } else if all.isEmpty, run.automation?.workspace == "run", let path = run.automation?.workspacePath, !path.isEmpty {
      notice = "\n\n删除编排不会清理自动 Run 工作树。它会保留在主机上：\n\(path)"
    }
    asking = RunAsk(title: "删除这条编排？", message: "“\(run.objective)”及其任务、消息和 Gate 会从编排列表中删除。\(notice)", action: "删除") {
      send("run.delete", ["runId": .string(run.id)], "无法删除编排")
      deleted()
    }
  }
}
