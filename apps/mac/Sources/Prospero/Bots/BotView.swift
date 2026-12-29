import ProsperoKit
import SwiftUI

final class BotPane: PagePane {
  init(_ room: BotRoom, model: WindowModel, onFocus: @escaping () -> Void) {
    let pane = Bot.pane(room.id)
    super.init(pane, onFocus: onFocus, read: { [weak model] in await room.read(visible: model?.app.isVisible(pane) == true); return room.bot != nil }) { BotView(room: room, model: model, talk: $0) }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
}

struct BotView: View {
  @Bindable var room: BotRoom
  let model: WindowModel
  let talk: (SessionPane) -> Void
  @State private var picking = false
  private static let side: CGFloat = 248, wide: CGFloat = 780
  private var controller: WindowController? { model.app.windows.first { $0.model === model } }

  var body: some View {
    GeometryReader { space in
      if let bot = room.bot {
        // The other conversations are listed only when there are some.
        let listed = room.tab == .chat && (bot.threads.count > 1 || bot.hasReminders), wide = space.size.width >= Self.wide, shown = model.app.preferences.values.botSide
        VStack(spacing: 0) {
          header(bot, narrow: space.size.width < 640, picks: listed && !wide, sides: listed && wide)
          VStack(spacing: 8) { banners(bot) }.padding(.horizontal, 16)
          HStack(spacing: 0) {
            Group {
              switch room.tab {
              case .chat: chat(bot)
              case .tasks: page { BotTasks(room: room, bot: bot, controller: controller) }
              case .memory: page { BotMemoryPage(room: room, bot: bot) }
              case .settings: page { BotSettings(room: room, bot: bot, model: model, controller: controller) }
              }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if listed, wide, shown {
              Rectangle().fill(Color(Theme.hairline)).frame(width: 1)
              BotSide(room: room, bot: bot, controller: controller).frame(width: bot.hasReminders ? 300 : Self.side)
            }
          }
          .overlay(alignment: .topTrailing) {
            if listed, !wide, picking {
              BotSide(room: room, bot: bot, controller: controller, picked: { picking = false }).frame(width: min(310, space.size.width - 24)).frame(maxHeight: 520)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(Theme.popover)).shadow(color: .black.opacity(0.25), radius: 14, y: 6))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(Theme.borderStrong))).padding(10)
            }
          }
          if room.tab == .settings, let draft = room.draft, draft != room.base { SaveBar(room: room, bot: bot, draft: draft) }
        }
      } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
    .foregroundStyle(Color(Theme.text)).tint(Color(Theme.accent))
  }

  private func page(@ViewBuilder _ content: () -> some View) -> some View {
    ScrollView { content().frame(maxWidth: 720, alignment: .leading).padding(24).frame(maxWidth: .infinity) }
  }

  private var headRoom: CGFloat { model.headRoom }
  private func header(_ bot: Bot, narrow: Bool, picks: Bool, sides: Bool) -> some View {
    HStack(spacing: 10) {
      Segments(value: Binding { room.tab } set: { room.tab = $0; picking = false }, options: [(.chat, L("Chat", "对话")), (.tasks, L("Tasks", "任务")), (.memory, L("Memory", "记忆")), (.settings, L("Settings", "设置"))]).frame(width: narrow ? 248 : 300)
      Text(about).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1).layoutPriority(-1)
      Spacer(minLength: 0)
      if room.busy != nil { ProgressView().controlSize(.small) }
      if picks { PlainIcon(icon: "message-square", name: L("Chats", "对话列表")) { picking.toggle() } }
      if sides { PlainIcon(icon: "panel-right", name: L("Show or Hide the List", "显示或隐藏列表")) { model.app.preferences.values.botSide.toggle() } }
      if room.tab == .chat { PlainIcon(icon: "plus", name: L("New Chat", "新对话")) { room.newChat() }.disabled(room.busy != nil) }
    }.padding(.leading, 6).padding(.trailing, 6 + headRoom).frame(height: 40)
  }
  /// Only what neither the tab nor the sidebar says.
  private var about: String { room.tab == .chat ? room.thread.flatMap { $0.isPrimary ? nil : BotWords.title($0) } ?? "" : "" }

  @ViewBuilder private func banners(_ bot: Bot) -> some View {
    if let note = room.note { Notice(kind: note.kind, text: note.text) { room.note = nil }.padding(.top, 10) }
    if let problem = model.app.bots.problem { Notice(kind: .warning, text: L("Showing the last known state. ", "显示的是上一次读到的状态。") + problem).padding(.top, 10) }
    if bot.unreadProactiveCount > 0, let news = bot.latestProactiveNotice {
      let thread = bot.threads.first { $0.id == news.threadId }
      strip("bell", BotText.taskLabel(news.title), BotText.plain(news.summary)) {
        if let thread, thread.sessionId != room.thread?.sessionId || room.tab != .chat { Button(L("View", "查看")) { room.session = thread.sessionId; room.tab = .chat }.buttonStyle(PillStyle(small: true)) }
        Button(L("Got It", "知道了")) { room.act("ack", "notices.ack") }.buttonStyle(PillStyle(small: true))
      }
    }
    TimelineView(.periodic(from: .now, by: 30)) { time in
      if room.tab == .chat, let news = bot.remembered(at: time.date) {
        strip("brain", L("Remembered", "已记住"), news.summary) {
          Button(L("View", "查看")) { room.tab = .memory }.buttonStyle(PillStyle(small: true))
          Button(L("Undo", "撤销")) { room.act("forget", "memory.item.delete", ["itemId": .string(news.itemId)]) }.buttonStyle(PillStyle(small: true)).disabled(room.busy != nil)
        }
      }
    }
  }
  private func strip(_ icon: String, _ title: String, _ text: String, @ViewBuilder _ buttons: () -> some View) -> some View {
    HStack(spacing: 10) {
      Image(nsImage: Icon.image(icon, 15)).foregroundStyle(Color(Theme.accent))
      (Text(title).font(.ui(size: 13, weight: .medium)) + Text("  " + text.replacingOccurrences(of: "\n", with: " ")).font(.ui(size: 13)).foregroundColor(Color(Theme.muted))).lineLimit(1).help(text)
      Spacer(minLength: 8)
      buttons()
    }.padding(.horizontal, 12).frame(height: 40).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(Theme.secondary))).padding(.top, 10)
  }

  @ViewBuilder private func chat(_ bot: Bot) -> some View {
    if let thread = room.thread {
      VStack(spacing: 0) {
        if let session = model.app.store.sessions[thread.sessionId] { MemberTalk(session: session, model: model, shown: talk).id(session.id) }
        else {
          ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity).task(id: thread.sessionId) {
            do { if let session = try await model.app.store.client?.session(thread.sessionId) { model.app.store.adopt(session) } }
            catch let error as DaemonError where error.status == 404 && !thread.isPrimary { room.session = nil; room.act("archive", "thread.archive", ["threadId": .string(thread.id)]) }
            catch { room.note = .init(kind: .error, text: describe(error)) }
          }
        }
        if !thread.isDesktop {
          Text(L("This conversation is held in Feishu. Answer there.", "这是飞书里的对话，请在飞书中回复。")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).frame(maxWidth: .infinity).padding(.vertical, 12)
        }
      }
    } else if room.note?.kind == .error { Empty(icon: "circle-alert", title: L("There is no conversation yet", "还没有对话"), about: "") { Button(L("New Chat", "新对话")) { room.newChat() }.buttonStyle(PillStyle(prominent: true)) }.padding(24) }
    else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
  }
}

/// The conversations of a Bot, and the to-dos that its reminders brought.
struct BotSide: View {
  let room: BotRoom
  let bot: Bot
  let controller: WindowController?
  var picked: () -> Void = {}
  @State private var chats = false
  var body: some View {
    VStack(spacing: 0) {
      if bot.hasReminders {
        Segments(value: $chats, options: [(false, L("To Do", "待办") + (room.todos.mine > 0 ? " \(room.todos.mine)" : "")), (true, L("Chats", "对话"))]).padding(10)
      }
      if bot.hasReminders, !chats { BotTodoList(room: room, bot: bot, controller: controller) } else { BotThreads(room: room, bot: bot, controller: controller, picked: picked) }
      let next = bot.tasks.filter { $0.status == "enabled" }.sorted { $0.nextRunAt ?? .max < $1.nextRunAt ?? .max }.prefix(3)
      if !next.isEmpty {
        Rectangle().fill(Color(Theme.hairline)).frame(height: 1)
        VStack(alignment: .leading, spacing: 0) {
          Button(L("Next Tasks", "接下来的任务")) { room.task = nil; room.tab = .tasks }.buttonStyle(.plain).font(.ui(size: 11, weight: .medium)).foregroundStyle(Color(Theme.muted)).padding(.bottom, 2)
          ForEach(next) { task in
            Button { room.task = task.id; room.tab = .tasks } label: {
              HStack { Text(BotText.taskLabel(task.name)).lineLimit(1); Spacer(minLength: 8); Text(BotWords.next(task.nextRunAt, Date())).foregroundStyle(Color(Theme.muted)).lineLimit(1) }.font(.ui(size: 12)).frame(height: 24).contentShape(Rectangle())
            }.buttonStyle(.plain)
          }
        }.padding(.horizontal, 16).padding(.vertical, 10)
      }
    }
  }
}

private struct BotThreads: View {
  let room: BotRoom
  let bot: Bot
  let controller: WindowController?
  let picked: () -> Void
  @State private var query = ""
  @State private var channel = ""

  var body: some View {
    let all = bot.conversations, feishu = all.contains { !$0.isDesktop }
    let shown = all.filter { (channel.isEmpty || $0.channel == channel) && matches($0) }
    VStack(spacing: 8) {
      // Archiving a search result can take the list back below the threshold.
      if all.count > 8 || !query.isEmpty { Field(name: L("Search chats", "搜索对话"), text: $query, prompt: L("Search", "搜索"), clears: true).padding(.horizontal, 10) }
      if feishu || bot.feishu.enabled { Segments(value: $channel, options: [("", L("All", "全部")), ("desktop", L("App", "桌面")), ("feishu_group", L("Groups", "群聊")), ("feishu_p2p", L("Direct", "私聊"))].map { kind in (kind.0, "\(kind.1) \(all.count { kind.0.isEmpty || $0.channel == kind.0 })") }).padding(.horizontal, 10) }
      ScrollView {
        LazyVStack(spacing: 2) {
          ForEach(shown) { thread in
            BotThreadRow(room: room, thread: thread, running: running(thread), chosen: room.thread?.id == thread.id, admin: bot.feishu.adminUsers.contains { $0.openId == thread.lastSenderId }, archive: {
              room.app.confirm(L("Archive “\(BotWords.title(thread))”?", "归档「\(BotWords.title(thread))」？"), L("The conversation ends. Requests that still run in it are stopped.", "对话会结束，其中仍在进行的任务会停止。"), L("Archive", "归档"), in: controller?.window) {
                room.act("archive", "thread.archive", ["threadId": .string(thread.id)]) { _ in if room.session == thread.sessionId { room.session = nil } }
              }
            }) { room.session = thread.sessionId; picked() }
          }
          if shown.isEmpty { Text(L("No matching chats", "没有匹配的对话")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).padding(.top, 24) }
        }.padding(.horizontal, 8).padding(.bottom, 10)
      }
    }.padding(.top, 10)
  }
  private func running(_ thread: BotThread) -> Bool {
    let app = room.app
    return app.store.sessions[thread.sessionId]?.status == .running || app.bots.work?.jobs.contains { $0.parent == thread.sessionId && $0.isActive } == true
  }
  private func matches(_ thread: BotThread) -> Bool {
    let words = query.trimmingCharacters(in: .whitespaces)
    return words.isEmpty || [BotWords.title(thread), thread.title, thread.lastSenderName, thread.lastSenderId, thread.feishuChatId, thread.lastMessagePreview.map(BotText.plain)].contains { $0?.localizedCaseInsensitiveContains(words) == true }
  }
}

private struct BotThreadRow: View {
  let room: BotRoom
  let thread: BotThread
  let running, chosen, admin: Bool
  let archive, open: () -> Void
  @State private var hovering = false
  private var icon: String { thread.isPrimary ? "pin" : thread.reminder != nil ? "bell" : thread.isGroup ? "users" : thread.isDesktop ? "message-square" : "user-round" }
  private var preview: String {
    guard let raw = thread.lastMessagePreview else { return "" }
    if BotText.instruction(raw, in: thread.title) != nil || raw.hasPrefix("[后台任务:") { return L("Preparing the reminder…", "正在准备提醒…") }
    let said = BotText.said(raw)
    let who = thread.isDesktop ? nil : thread.lastSenderName ?? thread.lastSenderId.map(BotText.short)
    return (who.map { $0 + ": " } ?? "") + said.body.replacingOccurrences(of: "\n", with: " ")
  }
  var body: some View {
    let title = BotWords.title(thread), preview = preview
    HStack(spacing: 8) {
      Button(action: open) {
        HStack(alignment: .top, spacing: 8) {
          Image(nsImage: Icon.image(icon, 14)).foregroundStyle(Color(Theme.muted)).padding(.top, 2)
          VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.ui(size: 13, weight: chosen || thread.unreadCount > 0 ? .medium : .regular)).lineLimit(1)
            if !thread.isDesktop {
              HStack(spacing: 4) {
                Text(thread.isGroup ? L("Group", "群聊") : L("Direct", "私聊")); Text("· " + L("\(thread.messageCount.of("message"))", "\(thread.messageCount) 条消息"))
                if admin { Image(nsImage: Icon.image("shield-check", 11)).help(L("From an admin", "来自管理员")) }
              }.font(.ui(size: 11)).foregroundStyle(Color(Theme.muted))
            }
            if !preview.isEmpty, preview != title { Text(preview).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1) }
          }
          Spacer(minLength: 0)
          if !hovering || thread.isPrimary {
            if running { Circle().fill(Color(Theme.green)).frame(width: 7, height: 7).padding(.top, 5) }
            else if thread.unreadCount > 0 { Text(String(thread.unreadCount)).font(.ui(size: 11, weight: .medium)).foregroundStyle(Color(Theme.onAccent)).padding(.horizontal, 6).frame(height: 16).background(Capsule().fill(Color(Theme.accent))) }
            else { Text(BotWords.ago(thread.updatedAt)).font(.ui(size: 11)).foregroundStyle(Color(Theme.muted)).padding(.top, 2) }
          }
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(preview).accessibilityAddTraits(chosen ? .isSelected : [])
      if hovering, !thread.isPrimary { PlainIcon(icon: "archive", name: L("Archive Chat", "归档对话"), size: 13, action: archive).frame(width: 22, height: 22) }
    }
    .padding(.horizontal, 10).padding(.vertical, 8).frame(minHeight: 38)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(chosen ? Theme.strong : hovering ? Theme.hover : .clear)))
    .onHover { hovering = $0 }
    .contextMenu { if !thread.isPrimary { Button(L("Archive…", "归档…"), action: archive) } }
    .accessibilityAction(named: L("Archive", "归档")) { if !thread.isPrimary { archive() } }
  }
}
