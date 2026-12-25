import ProsperoKit
import SwiftUI

/// The runs of the chosen computer.
struct RunsHome: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    if let computer = model.computer { RunsPage(feed: .of(computer), requested: nil).id(computer.id) }
    else { Empty(title: "没有电脑", symbol: "desktopcomputer").navigationTitle("任务编排").navigationBarTitleDisplayMode(.inline) }
  }
}

/// Which form is open in the page.
enum RunForm: Equatable { case graph, run, task, automation, worker(String) }

/// The old app's one page of orchestration: the runs as cards in a strip, the templates, and under them
/// the chosen run with its graph. Forms open in the page, not over it.
struct RunsPage: View {
  var feed: RunsFeed
  /// The run a link asked for.
  var requested: String?
  @State private var selected: String?
  @State private var historyOpen = false
  @State private var orphansOpen = false
  @State private var form: RunForm?
  @State private var draft = RunDraft()
  @State private var banner: String?
  @State private var templates = RunTemplate.load()
  @State private var workerFolder = ""
  @State private var asking: RunAsk?

  private var computer: Computer { feed.computer }

  var body: some View {
    let board = feed.board
    let newest: (Orchestration.Run, Orchestration.Run) -> Bool = { ($0.updatedAt ?? 0) != ($1.updatedAt ?? 0) ? ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) : $0.id < $1.id }
    let active = board.runs.filter(\.isActive).sorted(by: newest), history = board.runs.filter { !$0.isActive }.sorted(by: newest)
    let runs = active + history
    let candidate = runs.first { $0.id == selected }
    let wanted = requested.flatMap { id in runs.first { $0.id == id } }
    let run = candidate.flatMap { $0.isActive || historyOpen ? $0 : nil } ?? wanted ?? active.first ?? (historyOpen ? history.first : nil)
    let ids = Set(runs.map(\.id)), orphans = board.worktrees.filter { $0.runDeletedAt != nil || !ids.contains($0.runId) }
    let snapshots = computer.has("orchestration.snapshot.v1")

    VStack(spacing: 0) {
      if let banner {
        Button { self.banner = nil } label: {
          Text("\(banner)（点击关闭）").runLine(12, 17).foregroundStyle(Theme.warn).multilineTextAlignment(.leading)
            .padding(.horizontal, Theme.Space.lg).padding(.vertical, Theme.Space.sm).frame(maxWidth: .infinity, alignment: .leading).background(Theme.warnBg, ignoresSafeAreaEdges: [])
        }.buttonStyle(.plain)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
          notices(snapshots)
          if !active.isEmpty { strip(active, chosen: run?.id, word: { $0.status }) }
          if !history.isEmpty { past(history, active, run) }
          if form != .graph, !templates.isEmpty { templateCards }

          if form == .graph {
            RunGraphEditor(feed: feed, draft: draft, close: { form = nil }, published: { new in if new { selected = nil }; form = nil }, say: { banner = $0 }, templatesChanged: { templates = RunTemplate.load() }).id(draft.id)
          }
          if form == .run { RunObjectiveEditor(feed: feed, close: { selected = nil; form = nil }, say: { banner = $0 }) }
          if runs.isEmpty, form != .run, form != .graph, snapshots, feed.loaded { empty }
          if let run {
            RunSection(feed: feed, run: run, form: $form, workerFolder: $workerFolder, asking: $asking, say: { banner = $0 },
              editGraph: { tasks in draft = RunDraft(run, tasks); form = .graph }, ended: { historyOpen = true; form = nil }, deleted: { form = nil; selected = nil })
              .id(run.id)
          }
          if !orphans.isEmpty { left(orphans) }
        }
        .padding(Theme.Space.lg).padding(.bottom, 48 - Theme.Space.lg)
        .frame(maxWidth: 720).frame(maxWidth: .infinity)
      }
      .scrollDismissesKeyboard(.interactively)
      .refreshable { await feed.refresh() }
    }
    .background(Theme.bg)
    .navigationTitle("任务编排").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        if feed.can("manual") {
          Button(action: create) { Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accent) }
            .accessibilityLabel(feed.can("graph") ? "可视化新建编排" : "新建手工 Run")
        }
      }
    }
    .asking($asking)
    .task { await feed.watch() }
    .onChange(of: computer.orchestration) { _, now in feed.take(now) }
  }

  private func create() {
    if feed.can("graph") { draft = RunDraft(); form = .graph } else { form = .run }
  }
  private func choose(_ run: Orchestration.Run) { Haptics.select(); selected = run.id; form = nil }

  // MARK: What is said above the runs

  @ViewBuilder private func notices(_ snapshots: Bool) -> some View {
    let name = computer.paired.host.name
    switch computer.state {
    case .online:
      if !snapshots { notice("电脑端 daemon 版本过旧，升级后现有配对会自动保留。") }
    case .idle: notice("\(name) 尚未连接", text: Theme.textDim, fill: Theme.surfaceRaised)
    case .connecting: notice("正在连接 \(name)…")
    case .reconnecting: notice("正在重连 \(name)…")
    case .failed(let problem):
      VStack(alignment: .leading, spacing: Theme.Space.sm) {
        Text("连接失败：\(Words.trouble(computer) ?? Words.problem(problem))").runLine(12, 18).foregroundStyle(Theme.danger)
        Button { computer.connect() } label: {
          Text("重试连接").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.accent).padding(.horizontal, Theme.Space.md).frame(minHeight: 36).background(Theme.surface, in: Capsule())
        }.buttonStyle(PressFade(to: 0.82)).accessibilityLabel("重试连接 \(name)")
      }
      .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading).background(Theme.dangerBg, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    }
    if snapshots, feed.denied || !computer.has("orchestration.manual.v1") { notice("当前只能查看编排和处理 Gate。请升级 daemon，或为该设备开启人工编排权限。") }
    if !feed.loaded, let problem = feed.problem { notice(problem) }
  }
  private func notice(_ words: String, text: Color = Theme.warn, fill: Color = Theme.warnBg) -> some View {
    Text(words).runLine(12, 18).foregroundStyle(text)
      .padding(Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading).background(fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }

  // MARK: The runs

  private func strip(_ runs: [Orchestration.Run], chosen: String?, word: @escaping (Orchestration.Run) -> String) -> some View {
    ScrollView(.horizontal) {
      LazyHStack(spacing: Theme.Space.sm) {
        ForEach(runs) { run in
          let on = run.id == chosen
          Button { choose(run) } label: {
            VStack(alignment: .leading, spacing: 4) {
              Text(run.objective).font(.system(size: 13, weight: .semibold)).foregroundStyle(on ? Theme.text : Theme.textDim).lineLimit(1)
              Text("\(RunWords.label(run)) · \(word(run))").font(Theme.meta).foregroundStyle(Theme.textFaint).lineLimit(1)
            }
            .padding(Theme.Space.md).frame(width: 180, alignment: .leading)
            .background(on ? Theme.accentBg : Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain).accessibilityAddTraits(on ? [.isSelected] : [])
        }
      }.padding(.trailing, Theme.Space.lg)
    }
    .scrollIndicators(.hidden).scrollClipDisabled()
  }

  private func past(_ history: [Orchestration.Run], _ active: [Orchestration.Run], _ run: Orchestration.Run?) -> some View {
    VStack(spacing: 0) {
      Button {
        historyOpen.toggle()
        if !historyOpen, run?.isActive != true { selected = active.first?.id; form = nil }
      } label: {
        HStack(spacing: Theme.Space.sm) {
          Image(systemName: historyOpen ? "chevron.down" : "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.textDim).frame(width: 13)
          Text("已结束的 Goal 编排").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textDim).frame(maxWidth: .infinity, alignment: .leading)
          RunCount(count: history.count)
        }
        .padding(.horizontal, Theme.Space.md).frame(minHeight: 46)
      }
      .buttonStyle(PressRow())
      .accessibilityLabel("\(historyOpen ? "折叠" : "展开")已结束的 Goal 编排")
      if historyOpen {
        strip(history, chosen: run?.id, word: { RunWords.run($0.status) }).padding(.horizontal, Theme.Space.sm).padding(.bottom, Theme.Space.sm)
      }
    }
    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }

  private var templateCards: some View {
    VStack(alignment: .leading, spacing: Theme.Space.md) {
      HStack(spacing: Theme.Space.sm) {
        Image(systemName: "square.stack.3d.up").font(.system(size: 15)).foregroundStyle(Theme.accent)
          .frame(width: 32, height: 32).background(Theme.accentBg, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        VStack(alignment: .leading, spacing: 2) {
          Text("编排模板").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.text)
          Text("本机保存，可跨设备复用").font(.system(size: 11)).foregroundStyle(Theme.textDim)
        }.frame(maxWidth: .infinity, alignment: .leading)
        RunCount(count: templates.count, fill: Theme.surfaceRaised)
      }
      ScrollView(.horizontal) {
        LazyHStack(spacing: Theme.Space.sm) {
          ForEach(templates) { template in
            VStack(alignment: .leading, spacing: 5) {
              Text(template.name).font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
              Text(template.objective).runLine(12, 17).foregroundStyle(Theme.textDim).lineLimit(2).frame(maxHeight: .infinity, alignment: .top)
              Text("\(template.nodes.count) 个任务 · 本机模板").font(.system(size: 10)).foregroundStyle(Theme.textFaint)
              HStack(spacing: Theme.Space.sm) {
                Button {
                  guard feed.can("graph") else { banner = "连接支持任务图编排的设备后，才能使用模板创建新的 Run。"; return }
                  draft = RunDraft(template); form = .graph
                } label: {
                  Text("使用模板").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.accent).frame(maxWidth: .infinity, minHeight: 34).background(Theme.accentBg, in: Capsule())
                }
                .buttonStyle(PressFade(to: 0.82)).opacity(feed.can("graph") ? 1 : 0.35).accessibilityLabel("使用编排模板 \(template.name)")
                Button {
                  asking = RunAsk(title: "删除编排模板？", message: "“\(template.name)”只会从这台移动设备删除，不会影响已经发布的 Run。", action: "删除") {
                    templates.removeAll { $0.id == template.id }; RunTemplate.save(templates)
                  }
                } label: {
                  Image(systemName: "trash").font(.system(size: 13)).foregroundStyle(Theme.textFaint).frame(width: 34, height: 34).background(Theme.surface, in: Circle())
                }.buttonStyle(PressFade(to: 0.82)).accessibilityLabel("删除编排模板 \(template.name)")
              }
            }
            .padding(Theme.Space.md).frame(width: 220, alignment: .leading).frame(minHeight: 138)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
          }
        }.padding(.trailing, Theme.Space.sm)
      }.scrollIndicators(.hidden)
    }
    .padding(Theme.Space.md).background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
  }

  private var empty: some View {
    VStack(spacing: Theme.Space.sm) {
      Image(systemName: "square.stack.3d.up").font(.system(size: 24)).foregroundStyle(Theme.textFaint).frame(height: 24)
      Text("还没有编排 Run").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
      Text("添加任务与依赖，一次性发布任务图。").runLine(13, 19).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
      if feed.can("manual") {
        RunPrimaryButton(title: feed.can("graph") ? "可视化新建" : "新建手工 Run", action: create).fixedSize()
      }
    }
    .padding(.horizontal, Theme.Space.xl).padding(.vertical, 36).frame(maxWidth: .infinity)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
  }

  private func left(_ assets: [Orchestration.Worktree]) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.sm) {
      Button { orphansOpen.toggle() } label: {
        HStack(spacing: Theme.Space.sm) {
          Image(systemName: orphansOpen ? "chevron.down" : "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.textDim).frame(width: 13)
          VStack(alignment: .leading, spacing: 2) {
            Text("已删除编排遗留工作树").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.text)
            Text("删除或缺失 Run 的工作树仍可检查和安全清理").font(.system(size: 10)).foregroundStyle(Theme.textFaint)
          }.frame(maxWidth: .infinity, alignment: .leading)
          RunCount(count: assets.count, fill: Theme.surfaceRaised)
        }.frame(minHeight: 44).contentShape(Rectangle())
      }
      .buttonStyle(PressFade())
      .accessibilityLabel("\(orphansOpen ? "折叠" : "展开")已删除编排遗留工作树")
      if orphansOpen { RunWorktrees(feed: feed, assets: assets, say: { banner = $0 }, asking: $asking) }
    }
    .padding(Theme.Space.md).background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }
}
