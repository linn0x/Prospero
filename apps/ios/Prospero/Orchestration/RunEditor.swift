import ProsperoKit
import SwiftUI

/// A goal and its tasks while they are written, for a new run or one that exists.
struct RunDraft: Identifiable {
  struct Node: Identifiable, Equatable {
    var id = UUID().uuidString.lowercased()
    var title = "", spec = ""
    var deps: [String] = []
    /// Dispatched or over: shown, and no longer changed.
    var locked = false
  }
  /// Also the operation, so that publishing twice makes one run.
  let id = UUID().uuidString.lowercased()
  var objective = ""
  var nodes = [Node()]
  var run: String?
  var revision: Int64 = 0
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
    nodes = tasks.map { Node(id: $0.id, title: $0.title, spec: $0.spec ?? "", deps: $0.deps ?? [], locked: $0.status != "pending") }
    saved = nodes
  }

  var open: [Node] { nodes.filter { !$0.locked } }
  var removed: [String] { saved.map(\.id).filter { id in !nodes.contains { $0.id == id } } }
  var isComplete: Bool { !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !nodes.isEmpty && issue(graph: true, changed: false) == nil }

  /// What keeps it from being published.
  func issue(graph: Bool, changed: Bool = true) -> String? {
    func blank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    if blank(objective) { return "先填写编排目标" }
    guard graph else { return nil }
    if open.isEmpty, removed.isEmpty { return run == nil ? "至少添加一个任务" : "没有可编辑的待派发任务；可以先添加新任务" }
    if open.contains(where: { blank($0.title) }) { return "每个任务都需要标题" }
    if open.contains(where: { blank($0.spec) }) { return "每个任务都需要交付说明" }
    if Orchestration.hasCycle(Dictionary(nodes.map { ($0.id, $0.deps) }) { $1 }) { return "依赖关系不能形成环" }
    if changed, run != nil, nodes == saved { return "尚未修改" }
    return nil
  }

  var template: [RunTemplate.Node] {
    let keys = Dictionary(nodes.enumerated().map { ($1.id, "node-\($0 + 1)") }) { $1 }
    return nodes.map { .init(key: keys[$0.id] ?? $0.id, title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines), spec: $0.spec.trimmingCharacters(in: .whitespacesAndNewlines), dependencyKeys: $0.deps.compactMap { keys[$0] }) }
  }
}

/// Writes a run: its goal, its tasks, and what each waits for.
struct RunEditor: View {
  var feed: RunsFeed
  @State var draft: RunDraft
  @Environment(\.dismiss) private var dismiss
  @State private var busy = false
  @State private var failure: Failure?
  @State private var prompt: Prompt?

  /// Without it only the goal can be sent, and tasks are not part of making a run.
  private var graph: Bool { feed.computer.has("orchestration.graph.v1") }

  var body: some View {
    NavigationStack {
      Form {
        Section("目标") {
          TextField("这次编排要达成什么", text: $draft.objective, axis: .vertical).lineLimit(1...5).disabled(draft.run != nil)
        }
        if graph {
          ForEach($draft.nodes) { $node in
            let number = (draft.nodes.firstIndex { $0.id == node.id } ?? 0) + 1
            Section {
              if node.locked {
                LabeledContent(node.title) { Text("只读") }
              } else {
                TextField("任务标题", text: $node.title)
                TextField("交付要求与验收条件", text: $node.spec, axis: .vertical).lineLimit(2...8)
                if draft.nodes.count > 1 { dependencies($node) }
              }
            } header: {
              HStack {
                Text("任务 \(number)")
                Spacer()
                if !node.locked, draft.run != nil || draft.nodes.count > 1 {
                  Button("删除任务", systemImage: "trash", role: .destructive) { remove(node.id) }.labelStyle(.iconOnly).font(.footnote)
                }
              }
            }
          }
          Section {
            Button("添加任务", systemImage: "plus") { draft.nodes.append(.init()) }
            if draft.run == nil { Button("存为模板", systemImage: "square.and.arrow.down", action: keep).disabled(!draft.isComplete) }
          } footer: {
            if let issue = draft.issue(graph: graph) { Text(issue) } else if draft.run != nil { Text("基于第 \(draft.revision) 版编辑。电脑上的任务若已变化，发布会被拒绝。") }
          }
        }
      }
      .navigationTitle(draft.run == nil ? "新建编排" : "编辑任务").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          if busy { ProgressView() } else { Button(draft.run == nil ? "创建" : "发布", action: publish).disabled(draft.issue(graph: graph) != nil || !feed.computer.isOnline) }
        }
      }
      .sheet(item: $prompt) { PromptSheet(prompt: $0) }
      .failure($failure)
    }
    .interactiveDismissDisabled(busy)
  }

  private func dependencies(_ node: Binding<RunDraft.Node>) -> some View {
    let others = draft.nodes.enumerated().filter { $1.id != node.wrappedValue.id }
    func name(_ index: Int, _ other: RunDraft.Node) -> String { other.title.isEmpty ? "任务 \(index + 1)" : other.title }
    let chosen = others.filter { node.wrappedValue.deps.contains($1.id) }.map(name)
    return Menu {
      ForEach(others, id: \.element.id) { index, other in
        Toggle(name(index, other), isOn: Binding(get: { node.wrappedValue.deps.contains(other.id) }, set: { on in
          node.wrappedValue.deps.removeAll { $0 == other.id }
          if on { node.wrappedValue.deps.append(other.id) }
        }))
      }
    } label: {
      LabeledContent("依赖") { Text(chosen.isEmpty ? "无" : chosen.joined(separator: "、")).lineLimit(1) }
    }
    .menuActionDismissBehavior(.disabled)
    .foregroundStyle(.primary)
  }

  private func remove(_ id: String) {
    draft.nodes.removeAll { $0.id == id }
    for index in draft.nodes.indices { draft.nodes[index].deps.removeAll { $0 == id } }
  }

  private func keep() {
    prompt = Prompt(title: "模板名称", message: "模板只保存在这台手机上。", text: String(draft.objective.trimmingCharacters(in: .whitespacesAndNewlines).prefix(30)), action: "保存") { name in
      guard !name.isEmpty, name.count <= 60 else { return "请填写 1 到 60 个字的名称。" }
      RunTemplate.save(RunTemplate.load() + [RunTemplate(name: name, objective: draft.objective.trimmingCharacters(in: .whitespacesAndNewlines), nodes: draft.template)])
      return nil
    }
  }

  private func publish() {
    let objective = draft.objective.trimmingCharacters(in: .whitespacesAndNewlines)
    let nodes = JSON.list(draft.open.map { node in
      .object(["clientId": .string(node.id), "title": .string(node.title.trimmingCharacters(in: .whitespacesAndNewlines)), "spec": .string(node.spec.trimmingCharacters(in: .whitespacesAndNewlines)), "deps": .list(node.deps.map(JSON.string))])
    })
    busy = true
    Task {
      defer { busy = false }
      do {
        if let run = draft.run {
          try await feed.send("graph.apply", ["operationId": .string(draft.id), "runId": .string(run), "baseRevision": .int(draft.revision), "nodes": nodes,
            "deleteTaskIds": draft.removed.isEmpty ? nil : .list(draft.removed.map(JSON.string))])
        } else if graph {
          try await feed.send("graph.create", ["operationId": .string(draft.id), "objective": .string(objective), "nodes": nodes])
        } else {
          try await feed.send("run.create", ["operationId": .string(draft.id), "objective": .string(objective)])
        }
        Haptics.success()
        dismiss()
      } catch { failure = Failure(text: Words.error(error)) }
    }
  }
}
