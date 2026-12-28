import ProsperoKit
import SwiftUI

/// The assistants of a computer and what was said to them lately: the old app's "对话" page.
struct BotsHome: View {
  @Environment(AppModel.self) private var model
  @State private var query = ""
  @State private var searching = false
  @State private var problem: String?
  @State private var sheet: BotSheetRoute?
  @FocusState private var typing: Bool

  private struct Link: Identifiable {
    var bot: Bot
    var thread: BotThread?
    var title, preview: String
    var updated: Int64
    var unread: Int
    var id: String { bot.id + "/" + (thread?.id ?? "") }
  }

  var body: some View {
    Group {
      if let computer = model.computer { LinkGate(computer: computer) { content(computer) } } else { Empty(title: "没有电脑", symbol: "desktopcomputer") }
    }
    .background(Theme.bg)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { ToolbarItem(placement: .topBarLeading) { HostButton() } }
    .sheet(item: $sheet) { route in
      if let computer = model.computer {
        BotSheet(desk: BotDesk(computer: computer, id: "master", model: model), route: route, thread: nil) { _ in } selectBot: { model.open(.bot(host: computer.id, bot: $0, thread: nil)) }
      }
    }
    .task(id: model.computer.map { "\($0.id) \($0.isOnline) \($0.has("bots.v1"))" }) { await load() }
  }

  private func load() async {
    guard let computer = model.computer, computer.isOnline, computer.has("bots.v1"), computer.bots == nil else { return }
    do { try await computer.bot("list"); problem = nil } catch { problem = Words.error(error) }
  }

  @ViewBuilder private func content(_ computer: Computer) -> some View {
    if computer.info == nil { BotCenter { ProgressView().tint(BotTheme.accent); Text("正在连接 \(computer.paired.host.name)…").botEmptyTitle(); Text("连接后将自动同步你的个人智能体、记忆与后台任务。").botEmptySub() } }
    else if !computer.has("bots.v1") {
      BotCenter {
        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 28)).foregroundStyle(Theme.warn)
        Text("电脑端暂不支持个人 Bot 模式").botEmptyTitle()
        Text("请先将此电脑上的 Prospero 升级到最新版本。").botEmptySub()
      }
    } else if let bots = computer.bots { list(bots, computer) }
    else if let problem {
      BotCenter {
        Text(problem).botEmptyTitle()
        Button { self.problem = nil; Task { await load() } } label: { BotPrimaryLabel(text: "重试") }.buttonStyle(PressFade(to: 0.72))
      }
    } else { BotCenter { ProgressView().tint(BotTheme.accent); Text("正在加载个人智能体…").botEmptySub() } }
  }

  /// One entry for each assistant, which is its main conversation, and one for every other conversation.
  private func links(_ bots: [Bot]) -> (assistants: [Link], recent: [Link]) {
    var assistants: [Link] = [], recent: [Link] = []
    let needle = query.trimmingCharacters(in: .whitespaces)
    for bot in bots {
      let primary = bot.primary
      for thread in [primary] + bot.threads.filter({ !$0.isPrimary }).map(Optional.some) {
        let main = thread?.id == primary?.id
        let title = main ? bot.name : thread?.chatName ?? thread?.reminder ?? thread?.title ?? bot.name
        let notice = bot.latestProactiveNotice.flatMap { $0.threadId == thread?.id ? $0 : nil }
        let said = (thread?.messageCount ?? 0) > 0
        let preview = notice.map { BotText.plain($0.summary) } ?? (said ? thread.map(BotWords.preview) ?? "" : main ? (bot.description.isEmpty ? "开始对话" : bot.description) : "打开对话")
        guard needle.isEmpty || [title, bot.name, preview].contains(where: { $0.localizedCaseInsensitiveContains(needle) }) else { continue }
        let link = Link(bot: bot, thread: thread, title: title, preview: preview, updated: max(said ? thread?.updatedAt ?? 0 : 0, notice?.createdAt ?? 0), unread: max(thread?.unreadCount ?? 0, notice?.read == false ? 1 : 0))
        if main { assistants.append(link) } else { recent.append(link) }
      }
    }
    assistants.sort { $0.bot.isMaster != $1.bot.isMaster ? $0.bot.isMaster : $0.updated > $1.updated }
    recent.sort { $0.updated > $1.updated }
    return (assistants, recent)
  }

  private func list(_ bots: [Bot], _ computer: Computer) -> some View {
    let found = links(bots), masterFirst = found.assistants.first?.bot.isMaster == true
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        header.padding(.bottom, 16)
        ForEach(Array(found.assistants.enumerated()), id: \.element.id) { index, link in
          row(link, computer, main: true, divider: index > (masterFirst ? 1 : 0))
        }
        if !found.recent.isEmpty {
          Text("最近对话").font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.textDim).padding(.top, 24).padding(.bottom, 5).accessibilityAddTraits(.isHeader)
          ForEach(Array(found.recent.enumerated()), id: \.element.id) { index, link in row(link, computer, main: false, divider: index > 0) }
        }
        if found.assistants.isEmpty, found.recent.isEmpty {
          Text(query.trimmingCharacters(in: .whitespaces).isEmpty ? "暂无对话" : "没有匹配的助理或对话").font(.system(size: 16.5)).foregroundStyle(Theme.textDim).frame(maxWidth: .infinity).padding(.top, 60)
        }
      }
      .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 24)
      .frame(maxWidth: 760).frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.immediately)
    .refreshable { _ = try? await computer.bot("list") }
  }

  private var header: some View {
    HStack(spacing: 0) {
      if searching {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").font(.system(size: 17)).foregroundStyle(Theme.textFaint)
          TextField("搜索助理和对话", text: $query, prompt: Text("搜索助理和对话").foregroundStyle(Theme.textFaint))
            .font(.system(size: 17.5)).foregroundStyle(Theme.text).tint(BotTheme.accent)
            .focused($typing).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
            .frame(minHeight: 46)
        }
        .padding(.horizontal, 12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        Button { query = ""; searching = false } label: {
          Text("取消").font(.system(size: 16.5)).foregroundStyle(Theme.textDim).padding(.leading, 10).frame(minWidth: 46, minHeight: 46)
        }.buttonStyle(PressFade(to: 0.58))
      } else {
        Text("对话").font(.system(size: 30, weight: .bold)).tracking(-0.6).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
        Button { searching = true; typing = true } label: {
          Image(systemName: "magnifyingglass").font(.system(size: 21)).foregroundStyle(Theme.text).frame(width: 46, height: 46)
        }.buttonStyle(PressFade(to: 0.58)).accessibilityLabel("搜索对话")
        Button { sheet = .editor(nil) } label: {
          Image(systemName: "plus").font(.system(size: 19, weight: .semibold)).foregroundStyle(Theme.bg)
            .frame(width: 33, height: 33).background(Theme.text, in: Circle()).frame(width: 46, height: 46)
        }.buttonStyle(PressFade(to: 0.58)).accessibilityLabel("新建助理")
      }
    }
    .frame(minHeight: 48)
  }

  private func row(_ link: Link, _ computer: Computer, main: Bool, divider: Bool) -> some View {
    let session = link.thread.flatMap { computer.sessions[$0.sessionId] }
    let live = session?.needsAttention == true ? "等你确认" : session?.isBusy == true ? "正在回复…" : nil
    let master = main && link.bot.isMaster, reminder = link.thread?.reminder != nil
    let summary = live ?? link.preview.replacingOccurrences(of: "\n", with: " ")
    return Button {
      if let notice = link.bot.latestProactiveNotice, !notice.read, notice.threadId == link.thread?.id {
        Task { _ = try? await computer.bot("notices.ack", ["botId": .string(link.bot.id), "noticeId": .string(notice.id)]) }
      }
      model.open(.bot(host: computer.id, bot: link.bot.id, thread: main ? nil : link.thread?.id))
    } label: {
      HStack(spacing: 13) {
        Group {
          if main { Text(link.bot.avatar).font(.system(size: 24)) }
          else { Image(systemName: reminder ? "bell.fill" : "bubble.left.and.text.bubble.right").resizable().scaledToFit().frame(width: 19, height: 19).foregroundStyle(reminder ? BotTheme.accent : Theme.textDim) }
        }
        .frame(width: master ? 50 : main ? 46 : 40, height: master ? 50 : main ? 46 : 40)
        .background(master ? BotTheme.accentBg : Theme.surface, in: Circle())
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 10) {
            Text(link.title).font(.system(size: master ? 18 : 16, weight: master ? .bold : .semibold)).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if link.updated > 0 { Text(BotWords.dayClock(link.updated)).font(.system(size: 13.5)).monospacedDigit().foregroundStyle(Theme.textFaint) }
          }
          HStack(spacing: 10) {
            Text((!main && !link.bot.isMaster ? link.bot.name + " · " : "") + summary).font(.system(size: 15.5)).foregroundStyle(live == nil ? Theme.textDim : BotTheme.accent).lineLimit(1).frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
            if link.unread > 0 {
              Text(link.unread > 99 ? "99+" : "\(link.unread)").font(.system(size: 12.5, weight: .bold)).foregroundStyle(BotTheme.onAccent)
                .padding(.horizontal, 5).frame(minWidth: 19, minHeight: 19).background(BotTheme.accent, in: Capsule())
            }
          }
        }
        .padding(.vertical, 13).frame(minHeight: 74)
        .overlay(alignment: .top) { if divider { Rectangle().fill(Theme.border).frame(height: Theme.hairline) } }
      }
      .padding(.horizontal, master ? 14 : 4).padding(.vertical, master ? 6 : 0)
      .background(master ? Theme.surface : .clear, in: RoundedRectangle(cornerRadius: master ? 22 : 16, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(PressFade(to: 0.58))
    .padding(.bottom, master ? 6 : 0)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(([link.title] + (main ? [] : [link.bot.name]) + (link.unread > 0 ? ["\(link.unread) 条未读"] : []) + [summary]).joined(separator: "，"))
    .accessibilityAddTraits(.isButton)
  }
}

/// One assistant and the requests that change it. A failure is said in a toast, as the old app did.
@MainActor struct BotDesk {
  let computer: Computer
  let id: String
  let model: AppModel
  var bot: Bot? { computer.bots?.first { $0.id == id } }

  @discardableResult func send(_ kind: String, _ fields: [String: JSON?] = [:]) async throws -> BotResult {
    try await computer.bot(kind, (["botId": .string(id)] as [String: JSON?]).merging(fields) { $1 })
  }
  func act(_ kind: String, _ fields: [String: JSON?] = [:], done: @escaping @MainActor (BotResult) -> Void = { _ in }) {
    run { done(try await send(kind, fields)) }
  }
  func run(_ work: @escaping @MainActor () async throws -> Void) {
    Task { do { try await work() } catch { model.say(Words.error(error)) } }
  }
}

/// The assistant mode's accent: orange where coding is blue. The neutral colors stay the theme's.
enum BotTheme {
  static let accent = Theme.assistant
  static let accentBg = Theme.assistantBg
  static let onAccent = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x1F / 255, green: 0x13 / 255, blue: 0, alpha: 1) : .white })
}

enum BotWords {
  /// What an assistant can run on, in the order they are offered, under the names the old app gave them.
  static let agents = ["codex", "claude", "agy", "deepseek", "pi", "opencode"]
  static func agent(_ id: String) -> String {
    switch id {
    case "codex": "Codex"; case "claude": "Claude Code"; case "agy": "Antigravity (AGY)"; case "deepseek": "DeepSeek Harness"; case "pi": "Pi"; case "opencode": "OpenCode"
    default: id
    }
  }
  static let avatars = ["⚡", "🤖", "🔍", "🛠️", "📊", "💬", "🧠", "🚀"]

  static func title(_ thread: BotThread) -> String { thread.isPrimary ? "主对话" : thread.chatName ?? thread.reminder ?? thread.title }
  static func channel(_ thread: BotThread) -> String { thread.isPrimary ? "主对话" : thread.channel == "feishu_group" ? "飞书群" : thread.channel == "feishu_p2p" ? "飞书私聊" : "话题" }
  static func preview(_ thread: BotThread) -> String {
    let count = "\(thread.messageCount) 条消息"
    guard let raw = thread.lastMessagePreview?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return count }
    if BotText.instruction(raw, in: thread.title) != nil { return "查看提醒" }
    let body = BotText.said(raw).body
    return body.isEmpty ? count : body
  }
  static func harness(_ bot: Bot) -> String {
    guard bot.sourceBinding != nil else { return agent(bot.agent) }
    return agent(bot.agent) + " · " + (bot.model.map { String($0.split(separator: "/").last ?? Substring($0)) } ?? "API 模型源")
  }
  static func category(_ name: String) -> String {
    switch name {
    case "profile": "个人画像"; case "preference": "偏好设置"; case "habit": "日常习惯"; case "project": "长期项目"; case "rule": "行为规则"; case "fact": "重要事实"
    default: name
    }
  }
  static func clock(_ stamp: Int64) -> String {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: Double(stamp) / 1000))
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
  }
  /// The time for today, "昨天" for yesterday, the date before that.
  static func dayClock(_ stamp: Int64, now: Date = Date()) -> String {
    let start = Calendar.current.startOfDay(for: now).timeIntervalSince1970 * 1000, time = Double(stamp)
    if time >= start { return clock(stamp) }
    if time >= start - 86_400_000 { return "昨天" }
    let parts = Calendar.current.dateComponents([.month, .day], from: Date(timeIntervalSince1970: time / 1000))
    return "\(parts.month ?? 1)/\(parts.day ?? 1)"
  }
  static func schedule(kind: String, rule: String?, runAt: Int64?) -> String {
    if kind == "one_shot" {
      guard let runAt else { return "一次性提醒" }
      let parts = Calendar.current.dateComponents([.month, .day], from: Date(timeIntervalSince1970: Double(runAt) / 1000))
      return "一次性 · \(parts.month ?? 1)/\(parts.day ?? 1) " + clock(runAt)
    }
    let raw = (rule ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    if raw.isEmpty { return "周期调度" }
    var parts: [String: String] = [:]
    for piece in raw.split(separator: ";") { let pair = piece.split(separator: "=", maxSplits: 1); if pair.count == 2 { parts[String(pair[0])] = String(pair[1]) } }
    let every = max(1, Int(parts["INTERVAL"] ?? "1") ?? 1)
    func pad(_ text: String) -> String { text.count < 2 ? "0" + text : text }
    let time = parts["BYHOUR"].map { " " + pad($0) + ":" + pad(parts["BYMINUTE"] ?? "00") } ?? ""
    switch parts["FREQ"] {
    case "DAILY": return (every == 1 ? "每天" : "每 \(every) 天") + time
    case "HOURLY": return every == 1 ? "每小时" : "每 \(every) 小时"
    case "MINUTELY": return "每 \(every) 分钟"
    case "WEEKLY": return (every == 1 ? "每周" : "每 \(every) 周") + (parts["BYDAY"].map { " (\($0))" } ?? "") + time
    default: return raw
    }
  }
  static func schedule(_ task: BotTask) -> String { schedule(kind: task.kind, rule: task.rrule, runAt: task.runAt) }
  static func next(_ stamp: Int64?, _ now: Date = Date()) -> String {
    guard let stamp, stamp > 0 else { return "未排期" }
    let minutes = Int(((Double(stamp) / 1000 - now.timeIntervalSince1970) / 60).rounded())
    if minutes <= 0 { return "即将执行" }
    return minutes < 60 ? "\(minutes) 分钟后" : minutes < 1440 ? "\(minutes / 60) 小时后" : "\(minutes / 1440) 天后"
  }
}
