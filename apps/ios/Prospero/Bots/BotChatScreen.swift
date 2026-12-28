import ProsperoKit
import SwiftUI

/// An assistant: its conversation, and behind the name at the top its profile, tasks and memory.
/// As in the old app these are pages of one screen; the conversation stays alive under them.
struct BotChatScreen: View {
  var computer: Computer
  var bot: String
  var thread: String?
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var pick: Pick?
  @State private var tab = Tab.chat
  @State private var sheet: BotSheetRoute?
  @State private var tasks = BotTasksPage.Route.list
  @State private var problem: String?
  /// The model chosen for this conversation, once the list of models was asked for.
  @State private var modelId: String?
  @State private var bannerBusy = false

  enum Pick: Equatable { case main, thread(String) }
  enum Tab { case chat, profile, tasks, memory }

  private var live: Bot? { computer.bots?.first { $0.id == bot } }
  private var desk: BotDesk { BotDesk(computer: computer, id: bot, model: model) }
  private func current(_ bot: Bot) -> BotThread? {
    let id: String? = switch pick { case .main: nil; case .thread(let id): id; case nil: thread }
    return id.flatMap { id in bot.threads.first { $0.id == id } } ?? bot.primary
  }

  var body: some View {
    ZStack {
      Theme.bg.ignoresSafeArea()
      if let bot = live {
        let thread = current(bot)
        chat(bot, thread).accessibilityHidden(tab != .chat).allowsHitTesting(tab == .chat)
        if tab != .chat { page(bot, thread).background(Theme.bg).transition(.move(edge: .trailing)).zIndex(1) }
      } else if let problem {
        BotCenter { Text(problem).botEmptyTitle(); Button { dismiss() } label: { BotPrimaryLabel(text: "返回") }.buttonStyle(PressFade(to: 0.72)) }
      } else if computer.bots == nil { BotCenter { ProgressView().tint(BotTheme.accent); Text("正在加载个人智能体…").botEmptySub() } }
      else { BotCenter { Text("这个助理已不存在").botEmptyTitle(); Button { dismiss() } label: { BotPrimaryLabel(text: "返回") }.buttonStyle(PressFade(to: 0.72)) } }
    }
    .toolbar(.hidden, for: .navigationBar)
    .background { if tab == .chat { BotSwipeBack() } }
    .sheet(item: $sheet) { route in
      BotSheet(desk: desk, route: route, thread: live.flatMap(current), modelId: $modelId, resetThread: { pick = .main }) { id in pick = id.map(Pick.thread) ?? .main; go(.chat) } selectBot: { id in
        if id != bot { model.open(.bot(host: computer.id, bot: id, thread: nil)) } else { go(.chat) }
      }
    }
    .task(id: live.map { $0.primary == nil }) { await ensure() }
    .onChange(of: bot) { pick = nil; tab = .chat; modelId = nil }
  }

  private func go(_ next: Tab) {
    guard next != tab else { return }
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    withAnimation(.snappy(duration: 0.26)) { tab = next }
  }

  /// The list never makes a conversation; the main one is made when it is first looked at.
  private func ensure() async {
    do {
      if computer.bots == nil { try await computer.bot("list") }
      if let bot = live, bot.primary == nil { try await computer.bot("thread.ensure_primary", ["botId": .string(bot.id)]) }
      problem = nil
    } catch { problem = Words.error(error); if live != nil { model.say(Words.error(error)) } }
  }

  // MARK: The conversation

  @ViewBuilder private func chat(_ bot: Bot, _ thread: BotThread?) -> some View {
    if let thread {
      SessionScreen(computer: computer, sid: thread.sessionId, agent: nil, readOnly: !thread.isDesktop, assistant: BotChat(name: bot.name, title: thread.isDesktop ? thread.title : nil, quick: thread.messageCount == 0)).id(thread.sessionId)
        .safeAreaInset(edge: .top, spacing: 0) { VStack(spacing: 0) { topBar(bot, thread); banners(bot) } }
        .task(id: "\(thread.id) \(thread.unreadCount > 0)") {
          if thread.unreadCount > 0 { _ = try? await computer.bot("thread.mark_read", ["botId": .string(bot.id), "threadId": .string(thread.id)]) }
        }
    } else {
      ScrollView {
        VStack(spacing: 12) {
          Text(bot.avatar).font(.system(size: 38))
          Text(bot.name).font(.system(size: 19, weight: .bold)).foregroundStyle(Theme.text)
          Text(bot.description.isEmpty ? "有什么可以帮你？" : bot.description).font(.system(size: 14.5)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
        }.padding(24).frame(maxWidth: .infinity)
      }
      .safeAreaInset(edge: .top, spacing: 0) { VStack(spacing: 0) { topBar(bot, nil); banners(bot) } }
    }
  }

  private func topBar(_ bot: Bot, _ thread: BotThread?) -> some View {
    let status = thread.flatMap { $0.isPrimary ? nil : $0.chatName ?? $0.reminder ?? $0.title } ?? "主对话"
    // Under a page the bar is covered: its buttons are taken away so that they are not read aloud or found there.
    return HStack(spacing: 0) {
      if tab != .chat { Color.clear.frame(height: 46) } else {
      Button { dismiss() } label: {
        Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundStyle(BotTheme.accent).frame(width: 44, height: 44).contentShape(Rectangle())
      }.buttonStyle(PressFade(to: 0.72)).accessibilityLabel("返回对话列表")
      Button { go(.profile) } label: {
        HStack(spacing: 10) {
          Text(bot.avatar).font(.system(size: 21)).frame(width: 40, height: 40).background(Theme.surface, in: Circle())
            .overlay(alignment: .topTrailing) { if bot.unreadProactiveCount > 0 { unreadDot.offset(x: -4, y: 4) } }
          VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
              Text(bot.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
              Image(systemName: "chevron.right").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.textFaint)
            }
            Text(status).font(.system(size: 14.5)).foregroundStyle(Theme.textFaint).lineLimit(1)
          }
        }
        .padding(.vertical, 3).padding(.trailing, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(PressFade(to: 0.72)).accessibilityLabel("\(bot.name) 的资料：任务、记忆与设置")
      Button { sheet = .threads } label: {
        Image(systemName: "clock.fill").font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 44, height: 44).background(Theme.surface, in: Circle())
      }.buttonStyle(PressFade(to: 0.72)).accessibilityLabel("历史对话")
      }
    }
    .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 8).background(Theme.bg)
  }
  private var unreadDot: some View {
    Circle().fill(Theme.danger).frame(width: 6.5, height: 6.5).overlay { Circle().strokeBorder(Theme.bg, lineWidth: 1.5).padding(-1.5) }
  }

  @ViewBuilder private func banners(_ bot: Bot) -> some View {
    if bot.unreadProactiveCount > 0, let news = bot.latestProactiveNotice {
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text("⏰ " + BotText.taskLabel(news.title)).font(.system(size: 14.5, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
          Text(BotText.plain(news.summary)).font(.system(size: 13.5)).foregroundStyle(Theme.textDim).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading)
        Button { banner { try await computer.bot("notices.ack", ["botId": .string(bot.id), "noticeId": .string(news.id)]) } } label: {
          Text("知道了").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(BotTheme.onAccent).padding(.horizontal, 10).padding(.vertical, 6).background(BotTheme.accent, in: Capsule())
        }.buttonStyle(PressFade(to: 0.72)).disabled(bannerBusy)
      }
      .padding(.horizontal, 14).padding(.vertical, 9).background(Theme.surfaceRaised)
      .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
    }
    // What it remembered by itself can be taken back for ten minutes.
    TimelineView(.periodic(from: .now, by: 60)) { time in
      if let news = bot.remembered(at: time.date) {
        HStack(spacing: 8) {
          Text("🧠 已记住：" + news.summary).font(.system(size: 13.5)).foregroundStyle(Theme.textDim).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          Button { banner { try await computer.bot("memory.item.delete", ["botId": .string(bot.id), "itemId": .string(news.itemId)]) } } label: {
            Text("撤销").font(.system(size: 13.5, weight: .bold)).foregroundStyle(BotTheme.accent)
          }.buttonStyle(PressFade(to: 0.72)).disabled(bannerBusy)
        }
        .padding(.horizontal, 14).padding(.vertical, 7).background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
      }
    }
  }
  private func banner(_ work: @escaping () async throws -> Void) {
    guard !bannerBusy else { return }
    bannerBusy = true
    Task { do { try await work() } catch { model.say(Words.error(error)) }; bannerBusy = false }
  }

  // MARK: The pages behind the name

  @ViewBuilder private func page(_ bot: Bot, _ thread: BotThread?) -> some View {
    let desk = desk
    Group {
      switch tab {
      case .tasks: BotTasksPage(desk: desk, bot: bot, route: $tasks) { go(.profile) }
      case .memory: BotMemoryPage(desk: desk, bot: bot) { go(.profile) }
      default:
        BotProfilePage(desk: desk, bot: bot, modelLabel: modelId ?? bot.model ?? "默认", back: { go(.chat) }, openTasks: { tasks = $0; go(.tasks) }, openMemory: { go(.memory) },
          openSheet: { sheet = $0 }, openThread: { pick = $0.isPrimary ? .main : .thread($0.id); go(.chat) })
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // A drag from the left edge goes back a page, as a pushed page would.
    .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
      guard drag.startLocation.x < 28, drag.translation.width > 70, abs(drag.translation.height) < 80 else { return }
      if tab == .profile { go(.chat) } else if tab == .memory || tasks == .list { go(.profile) }
    })
  }
}

/// Everything about an assistant but the conversation: what is due, its tasks, memory, conversations and settings.
struct BotProfilePage: View {
  var desk: BotDesk
  var bot: Bot
  var modelLabel: String
  var back: () -> Void
  var openTasks: (BotTasksPage.Route) -> Void
  var openMemory: () -> Void
  var openSheet: (BotSheetRoute) -> Void
  var openThread: (BotThread) -> Void

  var body: some View {
    let now = Date(), stamp = Int64(now.timeIntervalSince1970 * 1000)
    let end = Int64((Calendar.current.dateInterval(of: .day, for: now)?.end ?? now).timeIntervalSince1970 * 1000)
    let reminders = bot.tasks.filter { $0.kind == "one_shot" && $0.status == "enabled" && ($0.nextRunAt ?? $0.runAt).map { $0 <= end } == true }.sorted { ($0.nextRunAt ?? $0.runAt ?? 0) < ($1.nextRunAt ?? $1.runAt ?? 0) }
    let news = Array((bot.notices ?? []).filter { !$0.read || stamp - $0.createdAt <= 48 * 3_600_000 }.sorted { $0.read != $1.read ? !$0.read : $0.createdAt > $1.createdAt }.prefix(6))
    let waiting = bot.threads.filter { desk.computer.sessions[$0.sessionId]?.needsAttention == true }
    let routines = bot.tasks.filter { $0.kind != "one_shot" && $0.status != "completed" }
    let memories = bot.memoryItems.filter { !$0.archived }
    let side = bot.threads.count { !$0.isPrimary }, bots = desk.computer.bots?.count ?? 1
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        Button(action: back) {
          HStack(spacing: 3) {
            Image(systemName: "chevron.left").font(.system(size: 16.5, weight: .semibold))
            Text("对话").font(.system(size: 17))
          }.foregroundStyle(BotTheme.accent).frame(minHeight: 44).contentShape(Rectangle().inset(by: -8))
        }.buttonStyle(PressFade(to: 0.5)).accessibilityLabel("返回对话")

        HStack(spacing: 14) {
          Text(bot.avatar).font(.system(size: 30)).frame(width: 60, height: 60).background(Theme.surface, in: Circle())
          VStack(alignment: .leading, spacing: 4) {
            Text(bot.name).font(.system(size: 21, weight: .bold)).foregroundStyle(Theme.text)
            if !bot.description.isEmpty { Text(bot.description).lines(15, 20).foregroundStyle(Theme.textDim) }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.bottom, 4)

        if !reminders.isEmpty {
          BotGroup(title: "提醒") {
            ForEach(Array(reminders.enumerated()), id: \.element.id) { index, task in
              let due = task.nextRunAt ?? task.runAt ?? stamp
              BotRow(first: index == 0, action: { openTasks(.action(task.id)) }) {
                Button { desk.act("task.update", ["taskId": .string(task.id), "input": ["status": "completed"]]) { _ in desk.model.say("已标记完成") } } label: {
                  Image(systemName: "circle").font(.system(size: 22)).foregroundStyle(Theme.textFaint).contentShape(Rectangle().inset(by: -10))
                }.buttonStyle(PressFade(to: 0.5)).accessibilityLabel("完成提醒 \(task.name)")
                VStack(alignment: .leading, spacing: 2) {
                  BotRowTitle(text: BotText.taskLabel(task.name), lines: 2)
                  Text(BotWords.clock(due) + " · " + BotWords.next(due, now)).font(.system(size: 16.5)).monospacedDigit().foregroundStyle(BotTheme.accent)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button { desk.act("task.update", ["taskId": .string(task.id), "input": ["runAt": .int(max(stamp, due) + 3_600_000)]]) { _ in desk.model.say("已推迟 1 小时") } } label: {
                  Text("推迟").font(.system(size: 17)).foregroundStyle(BotTheme.accent).contentShape(Rectangle().inset(by: -8))
                }.buttonStyle(PressFade(to: 0.5)).accessibilityLabel("将提醒 \(task.name) 推迟 1 小时")
              }
            }
          }
        }
        if !news.isEmpty {
          BotGroup(title: "最近更新") {
            ForEach(Array(news.enumerated()), id: \.element.id) { index, notice in
              BotRow(first: index == 0, action: {
                if !notice.read { desk.act("notices.ack", ["noticeId": .string(notice.id)]) }
                if let thread = bot.threads.first(where: { $0.id == notice.threadId }) { openThread(thread) }
              }) {
                Circle().fill(BotTheme.accent).frame(width: 10, height: 10).padding(.horizontal, 7).opacity(notice.read ? 0 : 1)
                VStack(alignment: .leading, spacing: 2) {
                  HStack(alignment: .firstTextBaseline, spacing: 8) {
                    BotRowTitle(text: BotText.taskLabel(notice.title)).frame(maxWidth: .infinity, alignment: .leading)
                    Text(BotWords.dayClock(notice.createdAt)).font(.system(size: 16.5)).monospacedDigit().foregroundStyle(Theme.textFaint)
                  }
                  Text(BotText.plain(notice.summary)).font(.system(size: 16.5)).foregroundStyle(Theme.textDim).lineLimit(2).multilineTextAlignment(.leading)
                }.frame(maxWidth: .infinity, alignment: .leading)
                BotChevron()
              }
            }
          }
        }
        if !waiting.isEmpty {
          BotGroup(title: "等你回应") {
            ForEach(Array(waiting.enumerated()), id: \.element.id) { index, thread in
              BotRow(first: index == 0, action: { openThread(thread) }) {
                BotTile(symbol: "bubble.left.and.text.bubble.right")
                VStack(alignment: .leading, spacing: 2) {
                  HStack(alignment: .firstTextBaseline, spacing: 8) {
                    BotRowTitle(text: BotWords.title(thread)).frame(maxWidth: .infinity, alignment: .leading)
                    Text(desk.computer.sessions[thread.sessionId]?.needsApproval == true ? "待确认" : "待回复").font(.system(size: 16.5)).foregroundStyle(Theme.textFaint)
                  }
                  Text(BotWords.preview(thread).replacingOccurrences(of: "\n", with: " ")).font(.system(size: 16.5)).foregroundStyle(Theme.textDim).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                BotChevron()
              }
            }
          }
        }

        BotGroup(title: "定时安排") {
          ForEach(Array(routines.prefix(4).enumerated()), id: \.element.id) { index, task in
            BotRow(first: index == 0, label: "定时安排：\(task.name)", action: { openTasks(.action(task.id)) }) {
              BotTile(symbol: "clock.fill")
              VStack(alignment: .leading, spacing: 2) {
                BotRowTitle(text: BotText.taskLabel(task.name))
                Text(BotWords.schedule(task) + (task.status == "enabled" && task.nextRunAt != nil ? " · " + BotWords.next(task.nextRunAt, now) : "")).font(.system(size: 16.5)).foregroundStyle(Theme.textDim).lineLimit(1).frame(minHeight: 20)
              }.frame(maxWidth: .infinity, alignment: .leading)
              Toggle("\(task.name) 是否启用", isOn: Binding(get: { task.status == "enabled" }, set: { desk.act($0 ? "task.resume" : "task.pause", ["taskId": .string(task.id)]) })).labelsHidden().tint(Theme.success)
            }
          }
          if routines.count > 4 || bot.tasks.count > routines.count {
            BotRow(first: routines.isEmpty, action: { openTasks(.list) }) {
              BotRowTitle(text: "管理定时安排").frame(maxWidth: .infinity, alignment: .leading)
              BotRowValue(text: "\(bot.tasks.count)")
              BotChevron()
            }
          }
          BotRow(first: bot.tasks.isEmpty, action: { openTasks(.editor(nil)) }) { BotRowTitle(text: "添加定时安排", color: BotTheme.accent).frame(maxWidth: .infinity, alignment: .leading) }
        }

        BotGroup(title: "记忆") {
          ForEach(Array(memories.prefix(3).enumerated()), id: \.element.id) { index, item in
            BotRow(first: index == 0, action: openMemory) {
              VStack(alignment: .leading, spacing: 2) {
                BotRowTitle(text: item.content, lines: 2)
                Text(BotWords.category(item.category)).font(.system(size: 16.5)).foregroundStyle(Theme.textDim).frame(minHeight: 20)
              }.frame(maxWidth: .infinity, alignment: .leading)
            }
          }
          BotRow(first: memories.isEmpty, action: openMemory) {
            BotRowTitle(text: memories.isEmpty ? "还没有记忆" : "全部记忆").frame(maxWidth: .infinity, alignment: .leading)
            BotRowValue(text: memories.isEmpty ? "" : "\(memories.count)")
            BotChevron()
          }
        }

        BotGroup {
          BotRow(first: true, action: { openSheet(.threads) }) {
            BotTile(symbol: "arrow.triangle.branch")
            BotRowTitle(text: "历史对话").frame(maxWidth: .infinity, alignment: .leading)
            BotRowValue(text: side > 0 ? "\(side)" : "")
            BotChevron()
          }
        }

        BotGroup(title: "设置") {
          BotRow(first: true, action: { openSheet(.harness) }) {
            BotTile(symbol: "arrow.up.arrow.down")
            BotRowTitle(text: "运行环境").layoutPriority(1)
            Spacer(minLength: 0)
            BotRowValue(text: BotWords.harness(bot))
            BotChevron()
          }
          BotRow(first: false, action: { openSheet(.models) }) {
            BotTile(symbol: "command")
            BotRowTitle(text: "模型").layoutPriority(1)
            Spacer(minLength: 0)
            BotRowValue(text: modelLabel)
            BotChevron()
          }
          BotRow(first: false, action: { openSheet(.capabilities) }) {
            BotTile(symbol: "sparkles")
            BotRowTitle(text: "能力与人设").frame(maxWidth: .infinity, alignment: .leading)
            BotChevron()
          }
          BotRow(first: false, action: { openSheet(.bots) }) {
            BotTile(symbol: "square.stack.3d.up")
            BotRowTitle(text: "切换或新建助理").frame(maxWidth: .infinity, alignment: .leading)
            BotRowValue(text: bots > 1 ? "\(bots)" : "")
            BotChevron()
          }
        }
      }
      .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 44)
      .frame(maxWidth: 760).frame(maxWidth: .infinity)
    }
    .scrollIndicators(.hidden)
  }
}
