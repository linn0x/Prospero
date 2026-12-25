import ProsperoKit
import SwiftUI

/// The runs of the chosen computer.
struct RunsHome: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    Group {
      if let computer = model.computer { LinkGate(computer: computer) { RunsList(feed: .of(computer)).id(computer.id) } } else { Empty(title: "没有电脑", symbol: "desktopcomputer") }
    }
    .navigationTitle("编排")
    .toolbar { ToolbarItem(placement: .topBarLeading) { HostButton() } }
  }
}

private struct RunsList: View {
  var feed: RunsFeed
  @Environment(AppModel.self) private var model
  @State private var draft: RunDraft?
  @State private var templates = RunTemplate.load()
  @State private var showEnded = false
  @State private var showLeft = false
  @State private var failure: Failure?
  @State private var asking: RunAsk?

  private var computer: Computer { feed.computer }
  private var canCreate: Bool { feed.can("graph") || feed.can("manual") }

  var body: some View {
    Group {
      if !computer.has("orchestration.snapshot.v1") {
        Empty(title: "需要升级电脑端", symbol: "arrow.up.circle", text: "电脑上的 Prospero 还不支持编排。升级后配对会保留。")
      } else if !feed.loaded {
        if let problem = feed.problem { Empty(title: "读不到编排", symbol: "exclamationmark.triangle", text: problem) } else { ProgressView() }
      } else { list }
    }
    .toolbar { ToolbarItem(placement: .topBarTrailing) { if canCreate { Button("新建编排", systemImage: "plus") { draft = RunDraft() } } } }
    .sheet(item: $draft, onDismiss: { templates = RunTemplate.load() }) { RunEditor(feed: feed, draft: $0) }
    .failure($failure)
    .asking($asking)
    .task { await feed.watch() }
    .onChange(of: computer.orchestration) { _, now in feed.take(now) }
  }

  private var list: some View {
    let board = feed.board
    let runs = board.runs.sorted { ($0.updatedAt ?? 0, $1.id) > ($1.updatedAt ?? 0, $0.id) }
    let active = runs.filter(\.isActive), ended = runs.filter { !$0.isActive }
    let ids = Set(runs.map(\.id)), left = board.worktrees.filter { $0.runDeletedAt != nil || !ids.contains($0.runId) }
    return List {
      if feed.denied { Section { Label("这台手机只能查看。要在这里操作，请在电脑上为它开启编排权限。", systemImage: "lock").font(.footnote).foregroundStyle(.secondary) } }
      if !active.isEmpty { Section("进行中") { ForEach(active) { row($0, board) } } }
      if !ended.isEmpty { Section { if showEnded { ForEach(ended) { row($0, board) } } } header: { fold("已结束 \(ended.count)", $showEnded) } }
      if canCreate, !templates.isEmpty {
        Section("模板") {
          ForEach(templates) { template in
            Button { draft = RunDraft(template) } label: {
              LabeledContent { Text("\(template.nodes.count) 个任务") } label: { Text(template.name).foregroundStyle(.primary).lineLimit(1) }
            }
            .swipeActions {
              Button("删除", systemImage: "trash") {
                asking = RunAsk(title: "删除模板“\(template.name.prefix(40))”？", action: "删除") { templates.removeAll { $0.id == template.id }; RunTemplate.save(templates) }
              }.tint(.red)
            }
          }
        }
      }
      if !left.isEmpty {
        Section { if showLeft { ForEach(left) { RunWorktreeRow(feed: feed, asset: $0, failure: $failure, asking: $asking) } } } header: { fold("已删除编排留下的工作树 \(left.count)", $showLeft) }
      }
      if runs.isEmpty {
        ContentUnavailableView { Label("还没有编排", systemImage: "point.3.connected.trianglepath.dotted") } description: { Text("把一个目标拆成有先后的任务，交给几个 agent 去做。") } actions: {
          if canCreate { Button("新建编排") { draft = RunDraft() }.buttonStyle(.glassProminent) }
        }.listRowBackground(Color.clear)
      }
    }
    .listStyle(.insetGrouped)
    .refreshable { await feed.refresh() }
  }

  private func fold(_ title: String, _ open: Binding<Bool>) -> some View {
    Button { withAnimation { open.wrappedValue.toggle() } } label: {
      HStack { Text(title); Spacer(); Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").font(.caption) }.contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

  private func row(_ run: Orchestration.Run, _ board: Orchestration) -> some View {
    let standing = board.standing(run)
    return Button { model.open(.run(host: computer.id, run: run.id)) } label: {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 3) {
          Text(run.objective).foregroundStyle(.primary).lineLimit(2)
          Text([RunWords.counts(standing), run.isManual ? "手工" : "协调者", run.updatedAt.map { Words.ago($0) }].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 4)
        if !run.isActive { Text(RunWords.run(run.status)).font(.caption).foregroundStyle(.secondary) }
        else if !standing.gates.isEmpty { Text("待决策 \(standing.gates.count)").font(.caption.weight(.medium)).foregroundStyle(.orange) }
        else if !standing.working.isEmpty || run.automation?.isRunning == true { ProgressView().controlSize(.mini) }
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .swipeActions {
      if feed.can("management") { Button("删除", systemImage: "trash") { remove(run) }.tint(.red) }
    }
  }

  private func remove(_ run: Orchestration.Run) {
    let check = feed.removal(run)
    if let refusal = check.refusal { failure = Failure(text: refusal); return }
    asking = RunAsk(title: "删除“\(run.objective.prefix(40))”？", message: check.message, action: "删除") {
      Task { do { try await feed.send("run.delete", ["runId": .string(run.id)]) } catch { failure = Failure(text: Words.error(error)) } }
    }
  }
}
