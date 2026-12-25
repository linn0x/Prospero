import ProsperoKit
import SwiftUI

/// The runs of one computer, read again while someone looks at them.
@MainActor @Observable final class RunsFeed {
  private static var feeds: [String: RunsFeed] = [:]
  static func of(_ computer: Computer) -> RunsFeed {
    if let feed = feeds[computer.id], feed.computer === computer { return feed }
    let feed = RunsFeed(computer)
    feeds[computer.id] = feed
    return feed
  }

  let computer: Computer
  private(set) var board = Orchestration()
  private(set) var loaded = false
  private(set) var problem: String?
  /// The computer refused a change: this phone may look and not touch.
  private(set) var denied = false
  @ObservationIgnored private var seen: JSON?
  @ObservationIgnored private var reading = false
  @ObservationIgnored private var sending = 0

  private init(_ computer: Computer) { self.computer = computer; take(computer.orchestration) }

  func take(_ snapshot: JSON?) {
    guard let snapshot, snapshot != seen else { return }
    seen = snapshot
    board = Orchestration(snapshot)
    loaded = true
  }

  /// Every five seconds for as long as the view that awaits this is shown.
  func watch() async {
    while !Task.isCancelled {
      await refresh()
      try? await Task.sleep(for: .seconds(5))
    }
  }

  func refresh() async {
    // An answer names no question, so a read never runs beside another request.
    guard !reading, sending == 0, computer.isOnline, computer.has("orchestration.snapshot.v1") else { return }
    reading = true
    defer { reading = false }
    do { take(try await computer.orchestrating()); problem = nil }
    catch RemoteProblem.cancelled {}
    catch { if !loaded { problem = Words.error(error) } }
  }

  /// `type` without "orchestration." before it. Changes carry an operationId, so that one sent twice counts once.
  func send(_ type: String, _ fields: [String: JSON?] = [:], operation: Bool = true, seconds: Double = 30) async throws {
    var fields = fields
    if operation, fields["operationId"] == nil { fields["operationId"] = .string(UUID().uuidString.lowercased()) }
    sending += 1
    defer { sending -= 1 }
    do { take(try await computer.orchestrating(type, fields, seconds: seconds)) }
    // A later request took the answer; its snapshot shows this change too.
    catch RemoteProblem.cancelled {}
    catch {
      if Words.error(error).contains("编排权限") { denied = true }
      throw error
    }
  }

  func can(_ feature: String) -> Bool { !denied && computer.has("orchestration.\(feature).v1") }

  /// Why a run cannot be deleted now, or what to say before deleting it.
  func removal(_ run: Orchestration.Run) -> (refusal: String?, message: String) {
    let working = board.standing(run).working.count
    if working > 0 { return ("还有 \(working) 个 worker 正在运行。请先完成或停止它们，再删除编排。", "") }
    let kept = board.worktrees.filter { $0.runId == run.id && $0.standing != "cleaned" }.count
    return (nil, "任务、消息和待决策会一并删除。" + (kept > 0 ? "关联的 \(kept) 个工作树会保留在电脑上。" : ""))
  }
}

/// A question asked before something that cannot be taken back.
struct RunAsk: Identifiable {
  var id = UUID()
  var title: String
  var message = ""
  var action: String
  var run: @MainActor () -> Void
}

extension View {
  func asking(_ ask: Binding<RunAsk?>) -> some View {
    confirmationDialog(ask.wrappedValue?.title ?? "", isPresented: Binding(get: { ask.wrappedValue != nil }, set: { if !$0 { ask.wrappedValue = nil } }), titleVisibility: .visible, presenting: ask.wrappedValue) { asked in
      Button(asked.action, role: .destructive) { asked.run() }
    } message: { Text($0.message) }
  }
}

enum RunWords {
  static let workers = ["claude", "codex", "pi", "deepseek", "opencode", "grok", "trae"]

  static func run(_ status: String) -> String {
    switch status { case "active": "进行中"; case "completed": "已完成"; case "abandoned": "已放弃"; default: status }
  }
  static func task(_ status: String, ready: Bool) -> (text: String, symbol: String, color: Color) {
    switch status {
    case "pending": ready ? ("待派发", "circle", .accent) : ("等待依赖", "circle.dotted", .secondary)
    case "dispatched": ("执行中", "circle.lefthalf.filled", .green)
    case "blocked": ("等待决策", "pause.circle", .orange)
    case "done": ("已完成", "checkmark.circle.fill", .green)
    case "failed": ("失败", "xmark.circle.fill", .red)
    case "cancelled": ("已取消", "minus.circle", .secondary)
    default: (status, "circle", .secondary)
    }
  }
  static func dispatch(_ state: String) -> String {
    switch state { case "starting": "启动中"; case "running": "运行中"; case "succeeded": "已交付"; case "failed": "失败"; case "abandoned": "已放弃"; default: state }
  }
  static func policy(_ policy: String) -> String {
    switch policy { case "strict": "严格"; case "standard": "标准"; case "yolo": "YOLO"; default: policy }
  }

  static func counts(_ standing: Orchestration.Standing) -> String {
    var parts = ["\(standing.done)/\(standing.tasks.count) 完成"]
    for (count, word) in [(standing.working.count, "运行中"), (standing.ready.count, "待派发"), (standing.failed, "失败"), (standing.waiting, "等待"), (standing.cancelled, "已取消")] where count > 0 { parts.append("\(count) \(word)") }
    return parts.joined(separator: " · ")
  }

  /// The one thing to do next.
  static func guide(_ run: Orchestration.Run, _ standing: Orchestration.Standing) -> String {
    if !run.isActive { return run.status == "completed" ? "这条编排已完成，只读。" : "这条编排已放弃，只读。" }
    if !standing.gates.isEmpty { return "先处理 \(standing.gates.count) 个待决策。" }
    if standing.failed > 0 { return "\(standing.failed) 个任务失败，请重试、取消或调整任务。" }
    if !standing.working.isEmpty { return "\(standing.working.count) 个 worker 正在运行，等待交付。" }
    if run.automation?.isRunning == true { return "自动运行中，等待下一次调度。" }
    if !standing.ready.isEmpty { return "\(standing.ready.count) 个任务已就绪，等待\(run.isManual ? "你" : "协调者")派发。" }
    if standing.waiting > 0 { return "\(standing.waiting) 个任务在等待依赖或决策。" }
    return standing.canComplete ? "所有任务已结束，可以标记完成。" : "当前没有待处理任务。"
  }

  static func worktree(_ asset: Orchestration.Worktree) -> (text: String, color: Color) {
    switch asset.standing {
    case "dirty": ("有未提交改动", .orange)
    case "unmerged": ("未合并", .orange)
    case "equivalent": ("已合并", .green)
    case "safe_to_clean": ("可清理", .green)
    case "cleaned": ("已清理", .secondary)
    case "missing": ("路径已丢失", .red)
    case "unknown": ("无法确认", .red)
    default: ("待检查", .secondary)
    }
  }
  static func summary(_ asset: Orchestration.Worktree) -> String {
    var lines = ["路径：\(asset.path)"]
    if let found = asset.lastInspection {
      lines += ["状态：\(worktree(asset).text)", "目标：\(found.targetRef ?? "")", "分支：\(found.branch ?? asset.branch ?? "detached")"]
      if let count = found.aheadCommitCount { lines.append("待合并提交：\(count)") }
      if let count = found.equivalentCommitCount { lines.append("等价提交：\(count)") }
      if let message = found.message, !message.isEmpty { lines.append("说明：\(message)") }
    } else {
      lines.append("尚未检查。检查只读取 Git 状态，不改动工作树。")
      if let error = asset.lastError, !error.isEmpty { lines.append("诊断：\(error)") }
    }
    if let warning = asset.cleanup?.warning, !warning.isEmpty { lines.append("清理提示：\(warning)") }
    return lines.joined(separator: "\n")
  }
}

/// A goal and its tasks kept on the phone, to start the same run again.
struct RunTemplate: Codable, Identifiable, Equatable {
  struct Node: Codable, Equatable { var key, title, spec: String; var dependencyKeys: [String] }
  var id = UUID().uuidString
  var name, objective: String
  var nodes: [Node]
  var updatedAt = Date().timeIntervalSince1970

  private static let key = "prospero.runTemplates.v1"
  static func load() -> [RunTemplate] { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([RunTemplate].self, from: $0) } ?? [] }
  static func save(_ all: [RunTemplate]) { if let data = try? JSONEncoder().encode(all) { UserDefaults.standard.set(data, forKey: key) } }
}
