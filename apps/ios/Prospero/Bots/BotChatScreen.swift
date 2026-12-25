import ProsperoKit
import SwiftUI

/// The conversation with an assistant: one of its threads, shown as the session it is.
struct BotChatScreen: View {
  var computer: Computer
  var bot: String
  var thread: String?
  @State private var pick: Pick?
  @State private var sheet: Shown?
  @State private var failure: Failure?
  @State private var problem: String?

  enum Pick: Equatable { case main, thread(String) }
  struct Shown: Identifiable { var id = UUID(); var path: [BotPage] }

  private var live: Bot? { computer.bots?.first { $0.id == bot } }
  private func current(_ bot: Bot) -> BotThread? {
    let id: String? = switch pick { case .main: nil; case .thread(let id): id; case nil: thread }
    return id.flatMap { id in bot.threads.first { $0.id == id } } ?? bot.primary
  }

  var body: some View {
    Group {
      if let bot = live {
        if let thread = current(bot) { chat(bot, thread) }
        else if let problem {
          ContentUnavailableView { Label("未能建立主对话流，请重试", systemImage: "exclamationmark.bubble") } description: { Text(problem) } actions: {
            Button("重试") { self.problem = nil; Task { await ensure() } }.buttonStyle(.glassProminent)
          }
        } else { ProgressView().navigationTitle(bot.name) }
      } else if let problem { Empty(title: "加载失败", symbol: "exclamationmark.triangle", text: problem) }
      else if computer.bots == nil { ProgressView() }
      else { Empty(title: "这个助理已不存在", symbol: "sparkles") }
    }
    .navigationBarTitleDisplayMode(.inline)
    .sheet(item: $sheet) { shown in
      BotProfileSheet(computer: computer, bot: bot, path: shown.path, thread: live.flatMap(current)) { pick = $0.map(Pick.thread) ?? .main }
    }
    .failure($failure)
    .task(id: live.map { $0.primary == nil }) { await ensure() }
  }

  /// The list never makes a conversation; the main one is made when it is first looked at.
  private func ensure() async {
    do {
      if computer.bots == nil { try await computer.bot("list") }
      if let bot = live, bot.primary == nil { try await computer.bot("thread.ensure_primary", ["botId": .string(bot.id)]) }
    } catch { problem = Words.error(error) }
  }

  private func chat(_ bot: Bot, _ thread: BotThread) -> some View {
    SessionScreen(computer: computer, sid: thread.sessionId, agent: nil, readOnly: !thread.isDesktop).id(thread.sessionId)
      .safeAreaInset(edge: .top, spacing: 0) { banners(bot, thread) }
      .toolbar {
        ToolbarItem(placement: .principal) {
          Button { sheet = Shown(path: []) } label: {
            VStack(spacing: 0) {
              Text(bot.avatar + " " + bot.name).font(.subheadline.weight(.semibold)).lineLimit(1)
              Text(BotWords.title(thread)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
          }.buttonStyle(.plain).accessibilityLabel("\(bot.name) 的资料：任务、记忆与设置")
        }
        ToolbarItem(placement: .topBarTrailing) { threads(bot, thread) }
      }
      .task(id: "\(thread.id) \(thread.unreadCount > 0)") {
        if thread.unreadCount > 0 { _ = try? await computer.bot("thread.mark_read", ["botId": .string(bot.id), "threadId": .string(thread.id)]) }
      }
  }

  private func threads(_ bot: Bot, _ thread: BotThread) -> some View {
    Menu("历史对话", systemImage: "clock.arrow.circlepath") {
      Button("新建对话", systemImage: "plus") {
        act {
          let made = try await computer.bot("thread.create", ["botId": .string(bot.id)])
          if let id = made.thread?.id ?? live?.threads.first(where: { $0.sessionId == made.sessionId })?.id { pick = .thread(id) }
        }
      }
      Picker("对话", selection: Binding(get: { thread.id }, set: { pick = .thread($0) })) {
        ForEach(bot.conversations.prefix(12)) { Text(BotWords.title($0) + ($0.unreadCount > 0 ? "（\($0.unreadCount) 未读）" : "")).tag($0.id) }
      }
      Button("全部对话", systemImage: "list.bullet") { sheet = Shown(path: [.threads]) }
    }
  }

  @ViewBuilder private func banners(_ bot: Bot, _ thread: BotThread) -> some View {
    VStack(spacing: 0) {
      if bot.unreadProactiveCount > 0, let news = bot.latestProactiveNotice {
        strip("bell", BotText.taskLabel(news.title), BotText.plain(news.summary)) {
          if news.threadId != thread.id, bot.threads.contains(where: { $0.id == news.threadId }) { Button("查看") { pick = .thread(news.threadId) } }
          Button("知道了") { act { try await computer.bot("notices.ack", ["botId": .string(bot.id)]) } }
        }
      }
      // What it remembered by itself can be taken back for ten minutes.
      TimelineView(.periodic(from: .now, by: 30)) { time in
        if let news = bot.remembered(at: time.date) {
          strip("brain", "已记住：", news.summary) { Button("撤销") { act { try await computer.bot("memory.item.delete", ["botId": .string(bot.id), "itemId": .string(news.itemId)]) } } }
        }
      }
    }
  }
  private func strip(_ symbol: String, _ title: String, _ text: String, @ViewBuilder _ buttons: () -> some View) -> some View {
    HStack(spacing: 8) {
      Image(systemName: symbol).foregroundStyle(.tint)
      Text("\(Text(title).fontWeight(.medium)) \(Text(text.replacingOccurrences(of: "\n", with: " ")).foregroundStyle(.secondary))").lineLimit(2)
      Spacer(minLength: 4)
      buttons()
    }
    .font(.footnote).buttonStyle(.bordered).controlSize(.small)
    .padding(.horizontal, 16).padding(.vertical, 8).background(.bar)
  }

  private func act(_ work: @escaping () async throws -> Void) { Task { do { try await work() } catch { failure = Failure(text: Words.error(error)) } } }
}

enum BotPage: Hashable { case tasks, memory, threads, settings }

/// Everything about an assistant but the conversation: what is due, its tasks, memory, conversations and settings.
struct BotProfileSheet: View {
  @State private var desk: BotDesk
  @State private var path: [BotPage]
  private let thread: BotThread?
  /// Shows a thread, or the main one for nil.
  private let select: (String?) -> Void
  @Environment(\.dismiss) private var dismiss

  init(computer: Computer, bot: String, path: [BotPage], thread: BotThread?, select: @escaping (String?) -> Void) {
    _desk = State(initialValue: BotDesk(computer, bot)); _path = State(initialValue: path)
    self.thread = thread; self.select = select
  }

  var body: some View {
    NavigationStack(path: $path) {
      Group { if let bot = desk.bot { profile(bot) } else { Empty(title: "这个助理已不存在", symbol: "sparkles") } }
        .navigationTitle("资料").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        .navigationDestination(for: BotPage.self) { page in
          if let bot = desk.bot {
            switch page {
            case .tasks: BotTasksPage(desk: desk, bot: bot)
            case .memory: BotMemoryPage(desk: desk, bot: bot)
            case .threads: BotThreadsPage(desk: desk, bot: bot, current: thread?.id, open: open)
            case .settings: BotSettingsPage(desk: desk, bot: bot, session: thread?.sessionId, open: open) { dismiss() }
            }
          }
        }
    }
    .failure($desk.failure)
  }
  private func open(_ thread: BotThread?) { select(thread.flatMap { $0.isPrimary ? nil : $0.id }); dismiss() }

  private func profile(_ bot: Bot) -> some View {
    let now = Date(), stamp = Int64(now.timeIntervalSince1970 * 1000)
    let end = Int64((Calendar.current.dateInterval(of: .day, for: now)?.end ?? now).timeIntervalSince1970 * 1000)
    func due(_ task: BotTask) -> Int64 { task.nextRunAt ?? task.runAt ?? stamp }
    let reminders = bot.tasks.filter { $0.kind == "one_shot" && $0.status == "enabled" && ($0.nextRunAt ?? $0.runAt).map { $0 < end } == true }.sorted { due($0) < due($1) }
    let news = (bot.notices ?? []).filter { !$0.read || stamp - $0.createdAt <= 48 * 3_600_000 }.sorted { $0.read != $1.read ? !$0.read : $0.createdAt > $1.createdAt }.prefix(6)
    let waiting = bot.threads.filter { desk.computer.sessions[$0.sessionId]?.needsAttention == true }
    let routines = bot.tasks.filter { $0.kind != "one_shot" && $0.status != "completed" }
    let memories = bot.memoryItems.filter { !$0.archived }
    return List {
      Section {
        HStack(spacing: 12) {
          Text(bot.avatar).font(.largeTitle)
          VStack(alignment: .leading, spacing: 2) {
            Text(bot.name).font(.headline)
            if !bot.description.isEmpty { Text(bot.description).font(.footnote).foregroundStyle(.secondary) }
          }
        }
      }
      if !reminders.isEmpty {
        Section("提醒") {
          ForEach(reminders) { task in
            HStack(spacing: 12) {
              Button { desk.act("task.update", ["taskId": .string(task.id), "input": ["status": "completed"]]) } label: { Image(systemName: "circle").font(.title3) }.accessibilityLabel("完成提醒 \(task.name)")
              VStack(alignment: .leading, spacing: 2) {
                Text(task.name)
                Text(BotWords.clock(due(task)) + " · " + BotWords.next(due(task), now)).font(.footnote).foregroundStyle(.secondary)
              }
              Spacer(minLength: 4)
              Button("推迟") { desk.act("task.update", ["taskId": .string(task.id), "input": ["runAt": .int(max(stamp, due(task)) + 3_600_000)]]) }.font(.footnote).accessibilityLabel("将提醒 \(task.name) 推迟 1 小时")
            }.buttonStyle(.borderless)
          }
        }
      }
      if !news.isEmpty {
        Section("最近更新") {
          ForEach(Array(news)) { notice in
            Button {
              if !notice.read { desk.act("notices.ack", ["noticeId": .string(notice.id)]) }
              open(bot.threads.first { $0.id == notice.threadId })
            } label: {
              VStack(alignment: .leading, spacing: 2) {
                Text(BotText.taskLabel(notice.title)).fontWeight(notice.read ? .regular : .semibold).foregroundStyle(.primary)
                Text(BotText.plain(notice.summary)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
              }
            }
          }
        }
      }
      if !waiting.isEmpty {
        Section("等你回应") {
          ForEach(waiting) { thread in
            Button { open(thread) } label: {
              LabeledContent(BotWords.title(thread), value: desk.computer.sessions[thread.sessionId]?.needsApproval == true ? "待确认" : "待回复").foregroundStyle(.primary)
            }
          }
        }
      }
      Section("定时安排") {
        ForEach(routines.prefix(4)) { task in
          Toggle(isOn: Binding(get: { task.status == "enabled" }, set: { desk.act($0 ? "task.resume" : "task.pause", ["taskId": .string(task.id)]) })) {
            Text(BotText.taskLabel(task.name))
            Text(BotWords.schedule(task) + (task.status == "enabled" && task.nextRunAt != nil ? " · " + BotWords.next(task.nextRunAt, now) : ""))
          }.accessibilityLabel("\(task.name) 是否启用")
        }
        NavigationLink(value: BotPage.tasks) { LabeledContent(bot.tasks.isEmpty ? "添加定时安排" : "全部任务", value: bot.tasks.isEmpty ? "" : "\(bot.tasks.count)") }
      }
      Section("记忆") {
        ForEach(memories.prefix(3)) { Text($0.content).font(.subheadline).lineLimit(2) }
        NavigationLink(value: BotPage.memory) { LabeledContent("全部记忆", value: "\(memories.count)") }
      }
      Section {
        NavigationLink(value: BotPage.threads) { LabeledContent("历史对话", value: "\(bot.threads.count)") }
        NavigationLink(value: BotPage.settings) { LabeledContent("设置", value: BotWords.harness(bot)) }
      }
    }
  }
}

/// The conversations of one assistant.
struct BotThreadsPage: View {
  var desk: BotDesk
  var bot: Bot
  var current: String?
  var open: (BotThread?) -> Void
  @State private var removing: BotThread?

  var body: some View {
    List(bot.conversations) { thread in
      Button { open(thread) } label: {
        HStack {
          VStack(alignment: .leading, spacing: 3) {
            Text(BotWords.title(thread)).foregroundStyle(.primary).lineLimit(1)
            Text(BotWords.preview(thread).replacingOccurrences(of: "\n", with: " ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 4)
          if thread.id == current { Image(systemName: "checkmark").foregroundStyle(.tint) }
        }.contentShape(Rectangle())
      }
      .buttonStyle(.plain).badge(BotWords.badge(thread.unreadCount))
      .swipeActions { if !thread.isPrimary { Button("删除", systemImage: "trash") { removing = thread }.tint(.red) } }
    }
    .navigationTitle("历史对话")
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("新建对话", systemImage: "plus") { desk.act("thread.create") { made in open(made.thread ?? desk.bot?.threads.first { $0.sessionId == made.sessionId }) } }.disabled(desk.busy)
      }
    }
    .confirmationDialog("确定删除「\(removing.map(BotWords.title) ?? "")」吗？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
      Button("删除对话", role: .destructive) { if let removing { desk.act("thread.archive", ["threadId": .string(removing.id)]) } }
    }
  }
}
