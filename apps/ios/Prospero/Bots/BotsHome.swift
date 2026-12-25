import ProsperoKit
import SwiftUI

/// The assistants of a computer and what was said to them lately.
struct BotsHome: View {
  @Environment(AppModel.self) private var model
  @State private var search = ""
  @State private var problem: String?
  @State private var creating = false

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
    .navigationTitle("助理")
    .toolbar {
      ToolbarItem(placement: .topBarLeading) { HostButton() }
      ToolbarItem(placement: .topBarTrailing) { Button("新建助理", systemImage: "plus") { creating = true }.disabled(model.computer?.bots == nil) }
    }
    .searchable(text: $search, prompt: "搜索助理和对话")
    .sheet(isPresented: $creating) {
      if let computer = model.computer { BotEditor(computer: computer, bot: nil) { model.open(.bot(host: computer.id, bot: $0, thread: nil)) } }
    }
    .task(id: model.computer.map { "\($0.id) \($0.isOnline) \($0.has("bots.v1"))" }) { await load() }
  }

  private func load() async {
    guard let computer = model.computer, computer.isOnline, computer.has("bots.v1"), computer.bots == nil else { return }
    do { try await computer.bot("list"); problem = nil } catch { problem = Words.error(error) }
  }

  @ViewBuilder private func content(_ computer: Computer) -> some View {
    if computer.info == nil { ProgressView() }
    else if !computer.has("bots.v1") { ContentUnavailableView("电脑端暂不支持个人 Bot 模式", systemImage: "sparkles", description: Text("请先将此电脑上的 Prospero 升级到最新版本。")) }
    else if let bots = computer.bots { list(bots, computer) }
    else if let problem {
      ContentUnavailableView { Label("加载失败", systemImage: "exclamationmark.triangle") } description: { Text(problem) } actions: {
        Button("重试") { self.problem = nil; Task { await load() } }.buttonStyle(.glassProminent)
      }
    } else { VStack(spacing: 12) { ProgressView(); Text("正在加载个人智能体…").foregroundStyle(.secondary) } }
  }

  /// One entry for each assistant, which is its main conversation, and one for every other conversation.
  private func links(_ bots: [Bot]) -> (assistants: [Link], recent: [Link]) {
    var assistants: [Link] = [], recent: [Link] = []
    for bot in bots {
      let primary = bot.primary
      for thread in [primary] + bot.threads.filter({ !$0.isPrimary }).map(Optional.some) {
        let main = thread?.id == primary?.id
        let title = main ? bot.name : thread?.chatName ?? thread?.reminder ?? thread?.title ?? bot.name
        let notice = bot.latestProactiveNotice.flatMap { $0.threadId == thread?.id ? $0 : nil }
        let said = (thread?.messageCount ?? 0) > 0
        let preview = notice.map { BotText.plain($0.summary) } ?? (said ? thread.map(BotWords.preview) ?? "" : main ? (bot.description.isEmpty ? "开始对话" : bot.description) : "打开对话")
        guard search.isEmpty || [title, bot.name, preview].contains(where: { $0.localizedCaseInsensitiveContains(search) }) else { continue }
        let link = Link(bot: bot, thread: thread, title: title, preview: preview, updated: max(said ? thread?.updatedAt ?? 0 : 0, notice?.createdAt ?? 0), unread: max(thread?.unreadCount ?? 0, notice?.read == false ? 1 : 0))
        if main { assistants.append(link) } else { recent.append(link) }
      }
    }
    assistants.sort { $0.bot.isMaster != $1.bot.isMaster ? $0.bot.isMaster : $0.updated > $1.updated }
    recent.sort { $0.updated > $1.updated }
    return (assistants, recent)
  }

  private func list(_ bots: [Bot], _ computer: Computer) -> some View {
    let found = links(bots)
    return List {
      Section { ForEach(found.assistants) { row($0, computer, main: true) } }
      if !found.recent.isEmpty { Section("最近对话") { ForEach(found.recent) { row($0, computer, main: false) } } }
      if found.assistants.isEmpty, found.recent.isEmpty { Text(search.isEmpty ? "还没有助理" : "没有找到").foregroundStyle(.secondary) }
    }
    .listStyle(.insetGrouped)
    .refreshable { _ = try? await computer.bot("list") }
  }

  private func row(_ link: Link, _ computer: Computer, main: Bool) -> some View {
    let session = link.thread.flatMap { computer.sessions[$0.sessionId] }
    let live = session?.needsAttention == true ? "等你确认" : session?.isBusy == true ? "正在回复…" : nil
    return Button { model.open(.bot(host: computer.id, bot: link.bot.id, thread: main ? nil : link.thread?.id)) } label: {
      HStack(spacing: 12) {
        if main { Text(link.bot.avatar).font(.title2).frame(width: 30) }
        else { Image(systemName: link.thread?.reminder != nil ? "bell" : "bubble.left.and.text.bubble.right").foregroundStyle(.secondary).frame(width: 30) }
        VStack(alignment: .leading, spacing: 3) {
          Text(link.title).font(.body).foregroundStyle(.primary).lineLimit(1)
          Text((!main && !link.bot.isMaster ? link.bot.name + " · " : "") + (live ?? link.preview.replacingOccurrences(of: "\n", with: " "))).font(.footnote).foregroundStyle(live == nil ? Color.secondary : Color.accent).lineLimit(1)
        }
        Spacer(minLength: 4)
        if link.unread == 0, link.updated > 0 { Text(Words.ago(link.updated)).font(.caption).foregroundStyle(.tertiary) }
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain).badge(BotWords.badge(link.unread)).badgeProminence(.increased)
  }
}

/// One assistant and the changes made to it, one after another, from the pages of its sheet.
@MainActor @Observable final class BotDesk {
  let computer: Computer
  let id: String
  var failure: Failure?
  private(set) var busy = false
  init(_ computer: Computer, _ id: String) { self.computer = computer; self.id = id }
  var bot: Bot? { computer.bots?.first { $0.id == id } }

  @discardableResult func send(_ kind: String, _ fields: [String: JSON?] = [:]) async throws -> BotResult {
    try await computer.bot(kind, (["botId": .string(id)] as [String: JSON?]).merging(fields) { $1 })
  }
  func act(_ kind: String, _ fields: [String: JSON?] = [:], done: @escaping @MainActor (BotResult) -> Void = { _ in }) {
    run { done(try await self.send(kind, fields)) }
  }
  func run(_ work: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    Task {
      do { try await work(); Haptics.success() } catch { failure = Failure(text: Words.error(error)) }
      busy = false
    }
  }
}

enum BotWords {
  /// What an assistant can run on, in the order they are offered.
  static let agents = ["codex", "claude", "agy", "deepseek", "pi", "opencode"]
  static let avatars = ["⚡", "🤖", "🔍", "🛠️", "📊", "💬", "🧠", "🚀"]

  static func badge(_ count: Int) -> Text? { count > 99 ? Text("99+") : count > 0 ? Text("\(count)") : nil }
  static func title(_ thread: BotThread) -> String { thread.isPrimary ? "主对话" : thread.chatName ?? thread.reminder ?? thread.title }
  static func preview(_ thread: BotThread) -> String {
    let count = "\(thread.messageCount) 条消息"
    guard let raw = thread.lastMessagePreview?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return count }
    if BotText.instruction(raw, in: thread.title) != nil { return "查看提醒" }
    let body = BotText.said(raw).body
    return body.isEmpty ? count : body
  }
  static func harness(_ bot: Bot) -> String {
    guard bot.sourceBinding != nil else { return Agents.name(bot.agent) }
    return Agents.name(bot.agent) + " · " + (bot.model.map { Words.name($0) } ?? "API 模型源")
  }
  static func category(_ name: String) -> String {
    switch name {
    case "profile": "个人画像"; case "preference": "偏好设置"; case "habit": "日常习惯"; case "project": "长期项目"; case "rule": "行为规则"; case "fact": "重要事实"
    default: name
    }
  }
  static func scope(_ scope: String) -> String {
    switch scope { case "global": "全局"; case "chat": "群聊"; case "user": "个人"; case "member": "群成员"; default: scope }
  }
  static func feishu(_ state: String) -> String {
    switch state { case "connected": "已连接"; case "connecting": "正在连接…"; case "reconnecting": "正在重新连接…"; case "error": "出错"; default: "未启用" }
  }
  static func day(_ name: String) -> String { BotSchedule.days.firstIndex(of: name).map { ["一", "二", "三", "四", "五", "六", "日"][$0] } ?? name }
  static func clock(_ stamp: Int64) -> String {
    let date = Date(timeIntervalSince1970: Double(stamp) / 1000), format = DateFormatter()
    format.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M/d HH:mm"
    return format.string(from: date)
  }
  static func schedule(_ task: BotTask) -> String {
    if task.kind == "one_shot" { return "一次性" + (task.runAt.map { " · " + clock($0) } ?? "") }
    func time(_ hour: Int?, _ minute: Int) -> String { hour.map { String(format: " %02d:%02d", $0, minute) } ?? "" }
    switch BotSchedule(task.rrule ?? "") {
    case .minutely(let every): return every == 1 ? "每分钟" : "每 \(every) 分钟"
    case .hourly(let every): return every == 1 ? "每小时" : "每 \(every) 小时"
    case .daily(let every, let hour, let minute): return (every == 1 ? "每天" : "每 \(every) 天") + time(hour, minute)
    case .weekly(let every, let days, let hour, let minute): return (every == 1 ? "每周" : "每 \(every) 周") + days.map(day).joined(separator: "、") + time(hour, minute)
    case .other(let rule): return rule.isEmpty ? "周期任务" : rule
    }
  }
  static func next(_ stamp: Int64?, _ now: Date = Date()) -> String {
    guard let stamp else { return "未排期" }
    let minutes = Int((Double(stamp) / 1000 - now.timeIntervalSince1970) / 60 + 0.5)
    if minutes <= 0 { return "即将执行" }
    return minutes < 60 ? "\(minutes) 分钟后" : minutes < 1440 ? "\(minutes / 60) 小时后" : "\(minutes / 1440) 天后"
  }
}
