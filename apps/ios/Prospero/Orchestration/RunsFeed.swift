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
      // Until the first answer it asks again soon: the connection may only just be coming up.
      try? await Task.sleep(for: loaded ? .seconds(5) : .milliseconds(400))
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

  /// Changes need the computer at hand, its support for them, and its leave.
  func can(_ feature: String) -> Bool { !denied && computer.isOnline && computer.has("orchestration.\(feature).v1") }
}

/// A question asked before something that cannot be taken back, or a refusal when `action` is nil.
struct RunAsk: Identifiable {
  var id = UUID()
  var title: String
  var message = ""
  var action: String?
  var cancel = "取消"
  var destructive = true
  var run: @MainActor () -> Void = {}
}

extension View {
  /// The old app asked in the middle of the screen, with the system's alert.
  func asking(_ ask: Binding<RunAsk?>) -> some View {
    alert(ask.wrappedValue?.title ?? "", isPresented: Binding(get: { ask.wrappedValue != nil }, set: { if !$0 { ask.wrappedValue = nil } }), presenting: ask.wrappedValue) { asked in
      if let action = asked.action {
        Button(asked.cancel, role: .cancel) {}
        Button(action, role: asked.destructive ? .destructive : nil) { asked.run() }
      } else { Button("OK", role: .cancel) {} }
    } message: { Text($0.message) }
  }
}

enum RunWords {
  static let workers = ["claude", "codex", "pi", "deepseek", "opencode", "grok", "trae"]

  static func run(_ status: String) -> String {
    switch status { case "active": "进行中"; case "completed": "已完成"; case "abandoned": "已放弃"; default: status }
  }
  static func label(_ run: Orchestration.Run) -> String { run.isManual ? "手工" : "协调者" }
  static func task(_ status: String) -> String {
    switch status {
    case "pending": "待派发"; case "dispatched": "执行中"; case "blocked": "等待决策"; case "done": "已完成"; case "failed": "失败"; case "cancelled": "已取消"
    default: status
    }
  }
  /// The old app colored a task's dot by a table that knew only a failure.
  static func color(_ status: String) -> Color { status == "failed" ? Theme.danger : Theme.textFaint }

  /// The one thing to do next, and the task it is about when a decision waits.
  static func guide(_ run: Orchestration.Run, _ standing: Orchestration.Standing, truncated: Bool = false) -> (text: String, gateTask: String?) {
    if !run.isActive { return (run.status == "completed" ? "此 Run 已完成，只读。" : "此 Run 已放弃，只读。", nil) }
    if let gate = standing.gates.first { return ("先处理 \(standing.gates.count) 个待决 Gate。", gate.taskId) }
    if truncated { return ("执行状态快照不完整，请查询执行详情后再操作。", nil) }
    if let held = standing.heldUp { return (held.words, nil) }
    if standing.failed > 0 { return ("\(standing.failed) 个任务失败，请重试、取消或调整任务图。", nil) }
    if !standing.working.isEmpty { return ("\(standing.working.count) 个 worker 正在运行，等待显式交付。", nil) }
    if run.automation?.isRunning == true { return ("自动执行正在运行，等待下一次调度。", nil) }
    if !standing.ready.isEmpty { return ("\(standing.ready.count) 个任务已就绪，等待\(run.isManual ? "你手工" : "协调者")派发。", nil) }
    if standing.waiting > 0 {
      let status = Dictionary(standing.tasks.map { ($0.id, $0.status) }) { $1 }
      let held = standing.tasks.filter { $0.status == "pending" && !standing.ready.contains($0.id) }
      let cancelled = held.filter { ($0.deps ?? []).contains { status[$0] == "cancelled" } }.count
      if cancelled > 0 { return ("\(cancelled) 个任务的依赖已取消，请调整依赖后再继续。", nil) }
      if standing.blocked > 0 { return ("\(standing.blocked) 个任务被阻塞，等待决策或协调者处理。", nil) }
      return ("\(held.count) 个任务等待前置依赖完成。", nil)
    }
    return (standing.canComplete ? "所有任务已结束，可以标记此 Run 完成。" : "当前没有待处理任务。", nil)
  }

  enum Tone { case muted, warning, success, danger }
  static func worktree(_ asset: Orchestration.Worktree) -> (label: String, detail: String, tone: Tone) {
    switch asset.standing {
    case "dirty": ("有未提交改动", "请先提交、暂存或保留", .warning)
    case "unmerged": ("未合并", "分支仍有未合并提交", .warning)
    case "equivalent": ("已合并", "与目标 ref 等价，可安全清理", .success)
    case "safe_to_clean": ("可清理", "服务端已确认没有待保留改动", .success)
    case "cleaned": ("已清理", "目录已移除；分支默认保留", .muted)
    case "missing": ("路径已丢失", "服务端不会尝试删除", .danger)
    case "unknown": ("无法确认", "请查看摘要并处理检查错误", .danger)
    default: ("待检查", "尚未获得安全结论", .muted)
    }
  }
  static func summary(_ asset: Orchestration.Worktree) -> String {
    var lines: [String] = []
    if let found = asset.lastInspection {
      lines += ["状态：\(worktree(asset).label)", "目标：\(found.targetRef ?? "")", "分支：\(found.branch ?? asset.branch ?? "detached")"]
      if let count = found.aheadCommitCount { lines.append("待合并提交：\(count)") }
      if let count = found.equivalentCommitCount { lines.append("等价提交：\(count)") }
      if let message = found.message, !message.isEmpty { lines.append("说明：\(message)") }
    } else {
      lines.append("尚未检查。点“检查”可让主机只读核验工作树状态。")
      if let error = asset.lastError, !error.isEmpty { lines.append("诊断：\(error)") }
    }
    return "路径：\(asset.path)\n\n" + lines.joined(separator: "\n")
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
  /// The newest first; one of the same name is replaced.
  static func keep(_ template: RunTemplate) { save([template] + load().filter { $0.name != template.name }) }
}

// MARK: The old page's small controls

/// A pill for an action beside a title: tinted words on a tinted ground, 34 high.
struct RunPill: View {
  var title: String
  var symbol: String?
  var tint = Theme.accent
  var fill = Theme.accentBg
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if let symbol { Image(systemName: symbol).font(.system(size: 13.5, weight: .semibold)) }
        Text(title).font(.system(size: 13.5, weight: .bold))
      }
      .foregroundStyle(tint).padding(.horizontal, Theme.Space.md).frame(minHeight: 34).background(fill, in: Capsule())
    }.buttonStyle(PressFade(to: 0.82))
  }
}

/// One of several choices that wrap: a capsule, tinted when chosen.
struct RunChoice: View {
  var title: String
  var on: Bool
  var agent: String?
  var disabled = false
  var action: () -> Void
  var body: some View {
    Button { Haptics.select(); action() } label: {
      HStack(spacing: 5) {
        if let agent { AgentGlyph(agent: agent, size: 14) }
        Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(on ? Theme.text : Theme.textDim).lineLimit(1)
      }
      .padding(.horizontal, Theme.Space.md).frame(minHeight: 34).background(on ? Theme.accentDim : Theme.surfaceRaised, in: Capsule()).contentShape(Capsule())
    }
    .buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.35 : 1).accessibilityAddTraits(on ? [.isSelected] : [])
  }
}

/// A name over what it names, in a form.
struct RunField<Content: View>: View {
  var label: String
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.sm) {
      Text(label).font(Theme.meta).foregroundStyle(Theme.textDim)
      content
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct RunPrimaryButton: View {
  var title: String
  var disabled = false
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 15.5, weight: .heavy)).foregroundStyle(Theme.onAccent)
        .padding(.horizontal, Theme.Space.lg).frame(maxWidth: .infinity, minHeight: 46).background(Theme.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        // Only the old 35% fade shows that it is off; the system's own dimming would add to it.
        .environment(\.isEnabled, true)
    }.buttonStyle(PressFade(to: 0.82)).disabled(disabled).opacity(disabled ? 0.35 : 1)
  }
}

/// A form drawn in the page itself: its title, 取消, and what it asks.
struct RunEditorCard<Content: View>: View {
  var title: String
  var cancel: () -> Void
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.md) {
      HStack {
        Text(title).font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.text).lineLimit(2)
        Spacer(minLength: Theme.Space.sm)
        Button(action: cancel) { Text("取消").font(.system(size: 14.5)).foregroundStyle(Theme.accent) }.buttonStyle(PressFade()).padding(8).padding(-8)
      }
      content
    }
    .padding(Theme.Space.lg).background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
  }
}

/// A count in a small round badge.
struct RunCount: View {
  var count: Int
  var fill = Theme.surface
  var body: some View {
    Text("\(count)").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textDim)
      .padding(.horizontal, 6).padding(.vertical, 2).frame(minWidth: 24).background(fill, in: Capsule())
  }
}

/// Several lines of text in the grey field. Its hint wraps, which a text field's own prompt does not.
struct RunTextArea: View {
  var placeholder: String
  @Binding var text: String
  var body: some View {
    TextField("", text: $text, axis: .vertical).lineSpacing(3)
      .background(alignment: .topLeading) {
        if text.isEmpty { Text(placeholder).font(.system(size: 15.5)).lineSpacing(3).foregroundStyle(Theme.textFaint).fixedSize(horizontal: false, vertical: true).allowsHitTesting(false).accessibilityHidden(true) }
      }
      .runInput(lines: true).accessibilityLabel(placeholder)
  }
}

extension View {
  /// Text of a size on lines of a fixed height, as the old app set it: one line is as tall as each of many.
  func runLine(_ size: Double, _ height: Double, _ weight: Font.Weight = .regular) -> some View {
    let extra = max(0, height - size * 1.193)
    return font(.system(size: size, weight: weight)).lineSpacing(extra).padding(.vertical, extra / 2)
  }
  /// The grey field of the old forms: one line 46 high, or several from 92.
  func runInput(lines: Bool = false) -> some View {
    font(.system(size: 15.5)).foregroundStyle(Theme.text).tint(Theme.accent)
      .padding(.horizontal, Theme.Space.md).padding(.vertical, lines ? Theme.Space.md : 0)
      .frame(maxWidth: .infinity, minHeight: lines ? 92 : 46, alignment: lines ? .topLeading : .leading)
      .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }
}
