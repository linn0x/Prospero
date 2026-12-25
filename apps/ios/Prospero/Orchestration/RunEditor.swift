import ProsperoKit
import SwiftUI

/// A goal and its tasks while they are drawn, for a new run or one that exists.
struct RunDraft: Identifiable {
  struct Node: Identifiable, Equatable {
    var id = UUID().uuidString.lowercased()
    var title = "", spec = ""
    var deps: [String] = []
  }
  /// Also the operation, so that publishing twice makes one run.
  let id = UUID().uuidString.lowercased()
  var objective = ""
  var nodes: [Node] = [Node(title: "任务 1")]
  var run: String?
  var revision: Int64 = 0
  /// Dispatched or over: shown, and no longer changed.
  private(set) var locked: Set<String> = []
  private(set) var saved: [Node] = []

  init() {}
  init(_ template: RunTemplate) {
    let ids = Dictionary(template.nodes.map { ($0.key, UUID().uuidString.lowercased()) }) { $1 }
    objective = template.objective
    nodes = template.nodes.map { Node(id: ids[$0.key] ?? $0.key, title: $0.title, spec: $0.spec, deps: $0.dependencyKeys.compactMap { ids[$0] }) }
  }
  init(_ run: Orchestration.Run, _ tasks: [Orchestration.Job]) {
    objective = run.objective
    self.run = run.id
    revision = run.graphRevision ?? 0
    saved = tasks.map { Node(id: $0.id, title: $0.title, spec: $0.spec ?? "", deps: $0.deps ?? []) }
    locked = Set(tasks.filter { $0.status != "pending" }.map(\.id))
    nodes = saved.isEmpty ? [Node(title: "任务 1")] : saved
  }

  var open: [Node] { run == nil ? nodes : nodes.filter { !locked.contains($0.id) } }
  var removed: [String] { saved.map(\.id).filter { id in !nodes.contains { $0.id == id } } }
  private static func blank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var cyclic: Bool { Orchestration.hasCycle(Dictionary(nodes.map { ($0.id, $0.deps) }) { $1 }) }
  static func incomplete(_ node: Node) -> Bool { blank(node.title) || blank(node.spec) }

  /// What keeps it from being published.
  var issue: String? {
    if Self.blank(objective) { return "先填写编排目标" }
    if open.isEmpty, removed.isEmpty { return "没有可编辑的待派发任务；可以先添加新任务" }
    if open.contains(where: { Self.blank($0.title) }) { return "每个任务都需要标题" }
    if open.contains(where: { Self.blank($0.spec) }) { return "每个任务都需要交付说明" }
    if cyclic { return "依赖关系不能形成环" }
    if run != nil, nodes == saved { return "尚未修改" }
    return nil
  }
  /// What keeps it from being kept as a template.
  var templateIssue: String? {
    if Self.blank(objective) { return "先填写编排目标" }
    if nodes.isEmpty { return "至少添加一个任务" }
    if nodes.contains(where: { Self.blank($0.title) }) { return "每个任务都需要标题" }
    if nodes.contains(where: { Self.blank($0.spec) }) { return "每个任务都需要交付说明" }
    return cyclic ? "依赖关系不能形成环" : nil
  }

  /// Whether `start` waits, however far back, for `target`.
  func depends(_ start: String, on target: String) -> Bool {
    let known = Dictionary(nodes.map { ($0.id, $0.deps) }) { $1 }
    var seen = Set<String>()
    func visit(_ id: String) -> Bool {
      if id == target { return true }
      guard seen.insert(id).inserted else { return false }
      return (known[id] ?? []).contains(where: visit)
    }
    return visit(start)
  }

  var template: [RunTemplate.Node] {
    let keys = Dictionary(nodes.enumerated().map { ($1.id, "node-\($0 + 1)") }) { $1 }
    return nodes.map { .init(key: keys[$0.id] ?? $0.id, title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines), spec: $0.spec.trimmingCharacters(in: .whitespacesAndNewlines), dependencyKeys: $0.deps.compactMap { keys[$0] }) }
  }
}

/// Draws a run: its goal, its tasks as a graph, and the chosen task's words and what it waits for.
struct RunGraphEditor: View {
  var feed: RunsFeed
  @State var draft: RunDraft
  var close: () -> Void
  /// A run was sent off; true when it is a new one.
  var published: (Bool) -> Void
  var say: (String) -> Void
  var templatesChanged: () -> Void

  private struct Snapshot { var objective: String; var nodes: [RunDraft.Node] }
  @State private var chosen: String?
  @State private var undo: [Snapshot] = []
  @State private var redo: [Snapshot] = []
  @State private var prompt: Prompt?
  @FocusState private var objectiveFocused: Bool

  private var editing: Bool { draft.run != nil }
  private var selected: RunDraft.Node? { draft.nodes.first { $0.id == chosen } ?? draft.nodes.first }

  var body: some View {
    RunEditorCard(title: editing ? "编辑任务图" : "可视化新建编排", cancel: close) {
      RunTextArea(placeholder: "最终目标，例如：完成协议兼容并发布移动端与桌面端", text: Binding(get: { draft.objective }, set: { if $0 != draft.objective { record(); draft.objective = $0 } }))
        .focused($objectiveFocused).disabled(editing).opacity(editing ? 0.75 : 1)
      if editing { hint("基于 r\(draft.revision) 编辑 · \(draft.locked.count) 个运行中或已结束节点只读") }

      HStack(spacing: Theme.Space.md) {
        VStack(alignment: .leading, spacing: 3) {
          Text("任务依赖图").font(Theme.meta).foregroundStyle(Theme.textDim)
          hint("连线从前置任务指向后续任务")
        }.frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 6) {
          history("撤销", undo.isEmpty) { step(&undo, &redo) }
          history("重做", redo.isEmpty) { step(&redo, &undo) }
          RunPill(title: "任务", symbol: "plus") {
            record()
            let node = RunDraft.Node(title: "任务 \(draft.nodes.count + 1)")
            draft.nodes.append(node); chosen = node.id
          }.accessibilityLabel("添加任务")
        }
      }

      RunTopology(nodes: draft.nodes.map { .init(id: $0.id, title: $0.title, deps: $0.deps, status: nil, incomplete: RunDraft.incomplete($0), locked: draft.locked.contains($0.id)) }, selected: selected?.id) { chosen = $0 }

      if let node = selected { inspector(node) }

      Text(draft.issue ?? (editing ? "将原子更新 \(draft.open.count) 个待派发任务，删除 \(draft.removed.count) 个" : "将一次性创建 \(draft.nodes.count) 个任务"))
        .runLine(12, 17).foregroundStyle(draft.issue == nil ? Theme.success : Theme.warn)
      Button(action: keep) {
        HStack(spacing: Theme.Space.sm) {
          Image(systemName: "square.stack.3d.up").font(.system(size: 15))
          Text("存为本机模板").font(.system(size: 13, weight: .bold))
        }
        .foregroundStyle(Theme.accent).frame(maxWidth: .infinity, minHeight: 42).background(Theme.accentBg, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
      }
      .buttonStyle(PressFade(to: 0.82)).disabled(draft.templateIssue != nil).opacity(draft.templateIssue != nil ? 0.35 : 1)
      .accessibilityLabel("将当前任务图存为编排模板")
      RunPrimaryButton(title: editing ? "保存任务图" : "发布任务图", disabled: draft.issue != nil || !feed.can("graph"), action: publish)
    }
    .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    .onAppear { if !editing { objectiveFocused = true } }
  }

  private func hint(_ text: String) -> some View { Text(text).runLine(11.5, 16).foregroundStyle(Theme.textDim) }
  private func history(_ title: String, _ off: Bool, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textDim).padding(.horizontal, 8).frame(minHeight: 34) }
      .buttonStyle(PressFade()).disabled(off).opacity(off ? 0.35 : 1)
  }

  private func inspector(_ node: RunDraft.Node) -> some View {
    let locked = draft.locked.contains(node.id), fixed = locked || (!editing && draft.nodes.count <= 1)
    return VStack(alignment: .leading, spacing: Theme.Space.md) {
      HStack(spacing: Theme.Space.sm) {
        Text("任务设置").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
        if locked {
          Text("只读").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.textFaint).padding(.horizontal, 7).padding(.vertical, 3).background(Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        Spacer()
        Button { remove(node.id) } label: { Image(systemName: "trash").font(.system(size: 15)).foregroundStyle(Theme.danger).frame(width: 18, height: 18).contentShape(Rectangle().inset(by: -10)) }
          .buttonStyle(PressFade()).disabled(fixed).opacity(fixed ? 0.35 : 1).accessibilityLabel("删除任务")
      }
      TextField("", text: field(node.id, \.title), prompt: Text("任务标题").foregroundStyle(Theme.textFaint)).disabled(locked).runInput().accessibilityLabel("任务标题")
      RunTextArea(placeholder: "交付说明与验收条件", text: field(node.id, \.spec)).disabled(locked)
      if draft.nodes.count > 1 {
        RunField(label: "前置依赖（可多选）") {
          Flow(spacing: Theme.Space.sm) {
            ForEach(draft.nodes.filter { $0.id != node.id }) { other in
              let on = node.deps.contains(other.id)
              // One that already waits for this task cannot come before it.
              let cycle = !on && draft.depends(other.id, on: node.id)
              let name = other.title.trimmingCharacters(in: .whitespaces)
              RunChoice(title: name.isEmpty ? "未命名任务" : name, on: on, disabled: locked || cycle) {
                change(node.id) { $0.deps = on ? $0.deps.filter { $0 != other.id } : $0.deps + [other.id] }
              }
            }
          }
        }
      }
    }
    .padding(Theme.Space.md).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }

  private func field(_ id: String, _ path: WritableKeyPath<RunDraft.Node, String>) -> Binding<String> {
    Binding(get: { draft.nodes.first { $0.id == id }?[keyPath: path] ?? "" }, set: { text in
      guard draft.nodes.first(where: { $0.id == id })?[keyPath: path] != text else { return }
      change(id) { $0[keyPath: path] = text }
    })
  }
  private func change(_ id: String, _ edit: (inout RunDraft.Node) -> Void) {
    guard !draft.locked.contains(id), let index = draft.nodes.firstIndex(where: { $0.id == id }) else { return }
    record()
    edit(&draft.nodes[index])
  }
  private func record() {
    undo.append(Snapshot(objective: draft.objective, nodes: draft.nodes))
    if undo.count > 80 { undo.removeFirst(undo.count - 80) }
    redo = []
  }
  private func step(_ from: inout [Snapshot], _ to: inout [Snapshot]) {
    guard let last = from.popLast() else { return }
    to.append(Snapshot(objective: draft.objective, nodes: draft.nodes))
    if to.count > 80 { to.removeFirst(to.count - 80) }
    draft.objective = last.objective; draft.nodes = last.nodes
  }
  private func remove(_ id: String) {
    guard !draft.locked.contains(id), editing || draft.nodes.count > 1 else { return }
    record()
    draft.nodes.removeAll { $0.id == id }
    for index in draft.nodes.indices { draft.nodes[index].deps.removeAll { $0 == id } }
    chosen = draft.nodes.first?.id
  }

  private func keep() {
    let objective = draft.objective.trimmingCharacters(in: .whitespacesAndNewlines), nodes = draft.template
    prompt = Prompt(title: "保存编排模板", message: "模板保存在本机；同名模板会更新为当前任务图。", text: String(objective.prefix(48)), action: "保存") { name in
      if name.isEmpty { return "请输入模板名称" }
      if name.count > 60 { return "模板名称不能超过 60 个字符" }
      RunTemplate.keep(RunTemplate(name: name, objective: objective, nodes: nodes))
      templatesChanged()
      say("编排模板“\(name)”已保存到本机。")
      return nil
    }
  }

  private func publish() {
    guard draft.issue == nil else { return }
    let draft = draft, feed = feed, say = say
    let nodes = JSON.list(draft.open.map { node in
      .object(["clientId": .string(node.id), "title": .string(node.title.trimmingCharacters(in: .whitespacesAndNewlines)), "spec": .string(node.spec.trimmingCharacters(in: .whitespacesAndNewlines)), "deps": .list(node.deps.map(JSON.string))])
    })
    // The old page shut the form at once and said later what went wrong.
    Task {
      do {
        if let run = draft.run {
          try await feed.send("graph.apply", ["operationId": .string(draft.id), "runId": .string(run), "baseRevision": .int(draft.revision), "nodes": nodes, "deleteTaskIds": .list(draft.removed.map(JSON.string))])
        } else {
          try await feed.send("graph.create", ["operationId": .string(draft.id), "objective": .string(draft.objective.trimmingCharacters(in: .whitespacesAndNewlines)), "nodes": nodes])
        }
        Haptics.success()
      } catch { say("无法发布任务图：\(Words.error(error))") }
    }
    published(draft.run == nil)
  }
}

/// Only a goal, for a computer that cannot take a graph at once.
struct RunObjectiveEditor: View {
  var feed: RunsFeed
  var close: () -> Void
  var say: (String) -> Void
  @State private var objective = ""
  @State private var operation = UUID().uuidString.lowercased()
  @FocusState private var focused: Bool
  var body: some View {
    let value = objective.trimmingCharacters(in: .whitespacesAndNewlines)
    RunEditorCard(title: "新建手工 Run", cancel: close) {
      RunTextArea(placeholder: "写下最终目标，例如：完成协议兼容并发布 iOS", text: $objective).focused($focused)
      RunPrimaryButton(title: "创建 Run", disabled: value.isEmpty || !feed.can("manual")) {
        let feed = feed, say = say, operation = operation
        Task { do { try await feed.send("run.create", ["operationId": .string(operation), "objective": .string(value)]) } catch { say("daemon 还不支持人工编排，或这台设备没有权限。") } }
        close()
      }
    }.onAppear { focused = true }
  }
}

/// One more task for a run that is under way.
struct RunTaskEditor: View {
  var feed: RunsFeed
  var run: String
  var tasks: [Orchestration.Job]
  var close: () -> Void
  var say: (String) -> Void
  @State private var title = ""
  @State private var spec = ""
  @State private var deps: [String] = []
  @FocusState private var focused: Bool
  var body: some View {
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines), words = spec.trimmingCharacters(in: .whitespacesAndNewlines)
    RunEditorCard(title: "添加任务", cancel: close) {
      TextField("", text: $title, prompt: Text("任务标题").foregroundStyle(Theme.textFaint)).focused($focused).runInput()
      RunTextArea(placeholder: "交付要求与验收条件", text: $spec)
      if !tasks.isEmpty {
        RunField(label: "前置依赖（可多选）") {
          Flow(spacing: Theme.Space.sm) {
            ForEach(tasks) { task in
              let on = deps.contains(task.id)
              RunChoice(title: task.title, on: on) { if on { deps.removeAll { $0 == task.id } } else { deps.append(task.id) } }
            }
          }
        }
      }
      RunPrimaryButton(title: "添加到任务图", disabled: name.isEmpty || words.isEmpty) {
        let feed = feed, say = say, run = run, deps = deps
        Task {
          do { try await feed.send("task.create", ["runId": .string(run), "title": .string(name), "spec": .string(words), "deps": deps.isEmpty ? nil : .list(deps.map(JSON.string))]) }
          catch { say("无法创建任务：\(Words.error(error))") }
        }
        close()
      }
    }.onAppear { focused = true }
  }
}

/// Tasks as boxes in columns, each to the right of what it waits for, with arrows between them.
struct RunTopology: View {
  struct Node: Identifiable, Equatable {
    var id, title: String
    var deps: [String]
    var status: String?
    var incomplete = false
    var locked = false
  }
  var nodes: [Node]
  var selected: String?
  var select: (String) -> Void

  private static let width = 148.0, height = 68.0, columnGap = 50.0, rowGap = 18.0, padding = 14.0

  private struct Plan { var at: [String: CGPoint] = [:]; var size = CGSize.zero }
  private var plan: Plan {
    let known = Dictionary(nodes.map { ($0.id, $0) }) { $1 }
    var memo: [String: Int] = [:]
    func level(_ id: String, _ path: Set<String>) -> Int {
      if let found = memo[id] { return found }
      guard !path.contains(id), let node = known[id] else { return 0 }
      let value = node.deps.isEmpty ? 0 : (node.deps.map { level($0, path.union([id])) }.max() ?? -1) + 1
      memo[id] = value
      return value
    }
    var rows: [Int: Int] = [:], plan = Plan()
    for node in nodes {
      let column = level(node.id, []), row = rows[column, default: 0]
      rows[column] = row + 1
      plan.at[node.id] = CGPoint(x: Self.padding + Self.width / 2 + Double(column) * (Self.width + Self.columnGap), y: Self.padding + Self.height / 2 + Double(row) * (Self.height + Self.rowGap))
    }
    let columns = Double(max(1, (memo.values.max() ?? 0) + 1)), most = Double(max(1, rows.values.max() ?? 1))
    plan.size = CGSize(width: Self.padding * 2 + columns * Self.width + (columns - 1) * Self.columnGap, height: Self.padding * 2 + most * Self.height + (most - 1) * Self.rowGap)
    return plan
  }

  var body: some View {
    let plan = plan
    ScrollView(.horizontal) {
      ZStack(alignment: .topLeading) {
        Arrows(nodes: nodes, at: plan.at).allowsHitTesting(false)
        ForEach(nodes) { node in
          if let point = plan.at[node.id] { box(node).position(point) }
        }
      }
      .frame(width: plan.size.width, height: plan.size.height)
    }
    .scrollIndicators(.hidden)
    .frame(maxWidth: .infinity, minHeight: Self.height + Self.padding * 2, alignment: .leading)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }

  private func box(_ node: Node) -> some View {
    let on = node.id == selected, title = node.title.trimmingCharacters(in: .whitespaces)
    let dot = node.locked ? Theme.textFaint : node.incomplete ? Theme.warn : node.status.map(RunWords.color) ?? Theme.accent
    let state = node.locked ? "只读" : node.status.map(RunWords.task) ?? (node.incomplete ? "待完善" : "草稿")
    return Button { Haptics.select(); select(node.id) } label: {
      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 7) {
          Circle().fill(dot).frame(width: 7, height: 7)
          Text(title.isEmpty ? "未命名任务" : title).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
        }
        Text("\(state) · \(node.deps.count) 个依赖").font(.system(size: 10)).foregroundStyle(Theme.textFaint).lineLimit(1)
      }
      .padding(.horizontal, Theme.Space.md).frame(width: Self.width, height: Self.height, alignment: .leading)
      .background(on ? Theme.accentBg : Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
      .overlay { RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(on ? Theme.accent : Theme.border, lineWidth: on ? 2 : 1) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("任务 \(title.isEmpty ? "未命名" : title)，\(node.deps.count) 个依赖\(node.locked ? "，只读" : "")")
    .accessibilityAddTraits(on ? [.isSelected] : [])
  }

  /// Every arrow in one drawing, so that a large graph is two shapes and not hundreds of views.
  private struct Arrows: View {
    var nodes: [Node]
    var at: [String: CGPoint]
    var body: some View {
      Canvas { context, _ in
        var lines = Path(), heads = Path()
        for node in nodes {
          guard let end = at[node.id] else { continue }
          for dep in node.deps {
            guard let start = at[dep] else { continue }
            let from = start.x + RunTopology.width / 2, to = end.x - RunTopology.width / 2, bend = (from + to) / 2
            lines.move(to: CGPoint(x: from, y: start.y))
            lines.addCurve(to: CGPoint(x: to, y: end.y), control1: CGPoint(x: bend, y: start.y), control2: CGPoint(x: bend, y: end.y))
            heads.move(to: CGPoint(x: to, y: end.y))
            heads.addLine(to: CGPoint(x: to - 7, y: end.y - 4))
            heads.addLine(to: CGPoint(x: to - 7, y: end.y + 4))
            heads.closeSubpath()
          }
        }
        context.stroke(lines, with: .color(Theme.textFaint), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        context.fill(heads, with: .color(Theme.textFaint))
      }
    }
  }
}
