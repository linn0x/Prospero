import AppKit
import ProsperoKit

/// The Bots of this Mac, read all the time: they may speak up on their own.
@MainActor @Observable
final class Bots {
  @ObservationIgnored private unowned let app: AppModel
  private(set) var items: [Bot] = []
  private(set) var loaded = false
  private(set) var problem: String?
  /// All requests, without their answers.
  private(set) var work: BotWork?
  private(set) var workProblem: String?
  private var workers: Set<String> = []
  /// Which Bot and thread a session belongs to.
  @ObservationIgnored private var places: [String: (bot: String, thread: String)] = [:]
  @ObservationIgnored private var rooms: [String: BotRoom] = [:]
  @ObservationIgnored private var talks: [String: BotTalk] = [:]
  @ObservationIgnored private var told: Set<String>?
  @ObservationIgnored private var reader: Task<Void, Never>?
  @ObservationIgnored private var changes = 0
  @ObservationIgnored private var workChanges = 0

  init(_ app: AppModel) { self.app = app }

  func start() {
    reader = Task { [weak self] in
      while !Task.isCancelled, let self {
        await read()
        let busy = work?.jobs.contains { $0.isActive || $0.state == "queued" } == true
        try? await Task.sleep(for: .seconds(!loaded ? 0.5 : busy ? 2 : 4))
      }
    }
  }

  func read() async {
    guard app.store.link == .online, let client = app.store.client else { return }
    let before = changes
    do {
      let next = try await client.bots()
      // What the user changed meanwhile is newer than this answer.
      if before == changes { take(next) }
      if problem != nil { problem = nil }
    } catch { problem = describe(error) }
    let version = workChanges
    do {
      let next = try await client.work()
      if version == workChanges { take(next) }
      if workProblem != nil { workProblem = nil }
    } catch { workProblem = describe(error) }
    if !loaded, problem == nil { loaded = true }
  }
  private func take(_ next: [Bot]) {
    if next != items {
      places = Dictionary(next.flatMap { bot in bot.threads.map { ($0.sessionId, (bot.id, $0.id)) } }) { a, _ in a }
      items = next
    }
    let known = Set(next.map(\.id))
    for window in app.windows { for pane in window.model.layout.sessions { if let id = Bot.parse(pane), !known.contains(id) { window.model.close(pane) } } }
    rooms = rooms.filter { known.contains($0.key) }
    announce()
  }
  private func take(_ next: BotWork) {
    let now = Set(next.workers)
    if now != workers { workers = now }
    if next != work { work = next }
  }

  /// Tells the user of what came since the app was started.
  private func announce() {
    let news = items.compactMap { bot in bot.unreadProactiveCount > 0 && bot.proactiveNotifications ? bot.latestProactiveNotice.flatMap { $0.read ? nil : (bot: bot, notice: $0) } : nil }
    defer { told = (told ?? []).union(news.map(\.notice.id)) }
    guard let told else { return }
    let fresh = news.filter { !told.contains($0.notice.id) && !app.isVisible($0.bot.pane) }
    if !fresh.isEmpty { app.attention?.post(fresh) }
  }

  @discardableResult
  func act(_ kind: String, _ bot: String? = nil, _ fields: [String: JSON?] = [:]) async throws -> BotResult {
    guard let client = app.store.client else { throw DaemonError(status: 0, code: "offline", message: L("The background service is not running.", "后台服务没有运行。"), retryable: true) }
    changes += 1
    let result = try await client.bot(kind, ["botId": bot.map(JSON.string)].merging(fields) { $1 })
    changes += 1
    if let bots = result.bots { take(bots) }
    else if let bot = result.bot, let place = items.firstIndex(where: { $0.id == bot.id }) { var next = items; next[place] = bot; take(next) }
    return result
  }
  func changed(_ next: BotWork, in parent: String) {
    workChanges += 1
    take(next.overview(in: parent, previous: work))
  }

  /// As the daemon has it now: another device may just have changed it.
  func fresh(_ id: String) async throws -> Bot {
    guard let client = app.store.client else { throw DaemonError(status: 0, code: "offline", message: L("The background service is not running.", "后台服务没有运行。"), retryable: true) }
    guard let bot = try await client.bots().first(where: { $0.id == id }) else { throw FeatureError(code: "", message: L("This Bot does not exist any more.", "这个 Bot 已不存在。")) }
    return bot
  }

  subscript(id: String) -> Bot? { items.first { $0.id == id } }
  func pane(_ pane: String) -> Bot? { Bot.parse(pane).flatMap { self[$0] } }
  func room(_ id: String) -> BotRoom { rooms[id] ?? { let new = BotRoom(id, app); rooms[id] = new; return new }() }
  func talk(_ session: String) -> BotTalk { talks[session] ?? { let new = BotTalk(session, app); talks[session] = new; return new }() }

  // MARK: Whose session it is

  func thread(_ session: String) -> (bot: Bot, thread: BotThread)? {
    let all = items
    guard let place = places[session], let bot = all.first(where: { $0.id == place.bot }), let thread = bot.threads.first(where: { $0.id == place.thread }) else { return nil }
    return (bot, thread)
  }
  /// The conversation that a session is, or works for.
  func of(_ session: String) -> (bot: Bot, thread: BotThread?)? {
    if let found = thread(session) { return (found.bot, found.thread) }
    guard workers.contains(session), let master = items.first(where: \.isMaster) else { return nil }
    let parent = work?.jobs.first { $0.worker == session }?.parent
    return (master, parent.flatMap { parent in master.threads.first { $0.sessionId == parent } })
  }
  /// Known before the lists are: the daemon names and places these sessions so.
  func owns(_ session: Session) -> Bool { let known = !items.isEmpty; return session.title.hasPrefix("[Bot] ") || keeps(session.workspace) || workers.contains(session.id) || known && places[session.id] != nil }
  @ObservationIgnored private lazy var folders = {
    // The daemon names folders by their real path; Foundation shortens some of those.
    let real = realpath(app.home.path, nil), home = real.map { String(cString: $0) } ?? app.home.path
    free(real)
    return ["bots", "bot-work"].map { "\(home)/daemon/\($0)/" }
  }()
  func keeps(_ workspace: String) -> Bool { folders.contains(where: workspace.hasPrefix) }
  func words(_ session: Session) -> (name: String, group: String)? {
    // A worker is seen before it is known whose it is.
    guard let place = of(session.id) else { return owns(session) ? (items.first(where: \.isMaster)?.name ?? "Bot", L("Request", "任务")) : nil }
    return (place.bot.name, place.thread.map(BotWords.title) ?? L("Request", "任务"))
  }

  func mark(_ bot: Bot) -> Mark {
    let ids = Set(bot.threads.map(\.sessionId)).union(bot.isMaster ? workers : [])
    let marks = ids.compactMap { id in app.store.sessions[id].map { Mark($0, app.attention(for: $0)) } }
    if marks.contains(.approval) || marks.contains(.input) { return .input }
    return marks.contains(.working) ? .working : bot.unread > 0 ? .completed : .none
  }
}

/// One Bot on screen, and what the user does there. It outlives its pane.
@MainActor @Observable
final class BotRoom {
  enum Tab: Hashable { case chat, tasks, memory, settings }
  struct Note: Equatable { var kind: Notice.Kind; var text: String }

  let id: String
  @ObservationIgnored unowned let app: AppModel
  var tab = Tab.chat
  /// The conversation on screen; the main one if there is none.
  var session: String?
  /// The task to point at among the others.
  var task: String?
  var note: Note?
  private(set) var busy: String?
  /// Changed settings, and what they were changed from.
  var draft: BotDraft?
  @ObservationIgnored var base: BotDraft?
  var memory = BotMemory()
  let todos: BotTodos

  init(_ id: String, _ app: AppModel) { self.id = id; self.app = app; todos = BotTodos(app) }
  var bot: Bot? { app.bots[id] }
  var thread: BotThread? { bot.flatMap { bot in bot.threads.first { $0.sessionId == session } ?? bot.primary ?? bot.threads.first } }

  /// One change at a time. `done` runs only when it worked.
  func act(_ name: String, _ kind: String, _ fields: [String: JSON?] = [:], notice: String? = nil, _ done: @escaping @MainActor (BotResult) -> Void = { _ in }) {
    run(name) { [self] in
      done(try await app.bots.act(kind, id, fields))
      if let notice { say(notice) }
    }
  }
  func run(_ name: String, _ work: @escaping @MainActor () async throws -> Void) {
    guard busy == nil else { return }
    busy = name
    note = nil
    Task {
      do { try await work() } catch { note = Note(kind: .error, text: describe(error)) }
      busy = nil
    }
  }
  func say(_ text: String) {
    let new = Note(kind: .done, text: text)
    note = new
    Task { try? await Task.sleep(for: .seconds(4)); if note == new { note = nil } }
  }

  func newChat() {
    tab = .chat
    act("chat", "thread.create") { [self] in session = $0.thread?.sessionId ?? $0.sessionId }
  }
  /// Every Bot has a main conversation; one that is new gets it here.
  @ObservationIgnored private var asked = false
  func read(visible: Bool) async {
    guard let bot else { return }
    if bot.threads.isEmpty, !asked {
      asked = true
      do { try await app.bots.act("thread.ensure_primary", id) } catch { asked = false; if note == nil { note = Note(kind: .error, text: describe(error)) } }
    }
    if visible, tab == .chat, let thread, thread.unreadCount > 0 { _ = try? await app.bots.act("thread.mark_read", id, ["threadId": .string(thread.id)]) }
    if bot.hasReminders { await todos.read(bot) }
  }
}

/// The requests of one conversation with the master Bot. They run beside it
/// and beside each other, so a new one never waits for an answer.
@MainActor
final class BotTalk {
  let session: String
  private unowned let app: AppModel
  var onChange: (() -> Void)?
  private(set) var turns: [Turn] = []
  private var jobs: [BotJob] = []
  /// Answers that need no agent. They are not kept.
  private var replies: [BotJob] = []
  private var asks: [String: [TimelineRecord]] = [:]
  private var loop: Task<Void, Never>?
  private var serial = 0, missed = 0
  private(set) var problem = false

  init(_ session: String, _ app: AppModel) { self.session = session; self.app = app }

  func start() {
    guard loop == nil else { return }
    loop = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        // One failure may be the service starting again.
        do { try await read(); missed = 0 } catch { missed += 1 }
        if problem != (missed > 1) { problem = missed > 1; onChange?() }
        try? await Task.sleep(for: .seconds(jobs.contains { $0.isActive || $0.state == "queued" } ? 1 : 3))
      }
    }
  }
  func stop() { loop?.cancel(); loop = nil }
  /// At once, as something was answered.
  func look() { Task { try? await read() } }

  private func client() throws -> DaemonClient {
    guard let client = app.store.client else { throw DaemonError(status: 0, code: "offline", message: L("The background service is not running.", "后台服务没有运行。"), retryable: true) }
    return client
  }
  private func read() async throws {
    let client = try client()
    serial += 1
    let ticket = serial, next = try await client.work(session)
    if ticket == serial { await take(next, client) }
  }
  private func run(_ command: BotCommand) async throws {
    let client = try client(), next = try await client.work(session, command)
    // Answers to earlier questions are older than this one.
    serial += 1
    app.bots.changed(next, in: session)
    await take(next, client)
  }
  private func take(_ next: BotWork, _ client: DaemonClient) async {
    jobs = next.jobs.filter { $0.parent == session }
    // The open chat polls faster than the overview. Let the to-do alongside
    // it show a result as soon as the chat has it.
    if jobs.contains(where: { $0.dispatch != nil }), let newest = jobs.map(\.updatedAt).max(),
       newest > (app.bots.work?.jobs.filter { $0.parent == session }.map(\.updatedAt).max() ?? 0) {
      app.bots.changed(next, in: session)
    }
    publish()
    var open: [String: [TimelineRecord]] = [:]
    for job in jobs where job.state == "waiting" {
      guard let worker = job.worker, let page = try? await client.timeline(worker, limit: 30) else { continue }
      open[job.id] = page.items.filter { switch $0.body { case .permission(_, _, resolved: false), .question(_, _, resolved: false): true; default: false } }
    }
    if open != asks { asks = open; publish() }
  }
  private func publish() {
    let next = (jobs + replies).sorted { ($0.createdAt, $0.number) < ($1.createdAt, $1.number) }.map { Turn($0, asks: $0.state == "waiting" ? asks[$0.id] ?? [] : []) }
    if next != turns { turns = next; onChange?() }
  }

  /// False when it is said to the Bot itself.
  func say(_ draft: Composer.Draft, after anchor: String) async throws -> Bool {
    let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
    let route = draft.pictures.isEmpty ? BotRoute(text, jobs) : .task(after: nil)
    func reply(_ answer: String) { replies.append(BotJob(id: UUID().uuidString, parent: session, anchor: anchor, prompt: text, at: Int64(Date().timeIntervalSince1970 * 1000), result: answer)); publish() }
    switch route {
    case .chat: return false
    case .task(let after): try await run(.submit(text, anchor: anchor, after: after, draft.pictures))
    case .choose: reply(L("Which one do you mean? You can tell me the topic.", "你指的是哪件事？可以说一下主题。"))
    case .status:
      let open = jobs.filter { $0.isActive || $0.state == "queued" }
      reply(open.isEmpty ? L("Nothing is in progress right now.", "现在没有正在处理的内容。") : L("I’m still looking at:", "我还在看这些内容：") + "\n" + open.map { "- " + String(($0.prompt.isEmpty ? "📎" : $0.prompt).prefix(60)).replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n"))
    case .control(let verb, let job):
      try await run(.control(verb, job))
      reply(verb == "pause" ? L("Okay, I’ll pause here.", "好，先停一下。") : verb == "cancel" ? L("Okay, I’ll stop there.", "好，这件事就到这里。") : L("Okay, I’ll take another look.", "好，我再看一下。"))
    }
    return true
  }
  func control(_ verb: String, _ job: String) async throws { try await run(.control(verb, job)) }
}

@MainActor
enum BotWords {
  static func title(_ thread: BotThread) -> String {
    if thread.isPrimary { return L("Main Chat", "主对话") }
    return thread.chatName ?? thread.reminder ?? thread.title
  }
  static func state(_ state: String) -> String {
    switch state {
    case "queued": L("Waiting for its turn", "排队中")
    case "starting", "running": L("Working on it", "处理中")
    case "waiting": L("Needs you", "等你处理")
    case "pausing": L("Pausing…", "正在暂停…")
    case "cancelling": L("Stopping…", "正在停止…")
    case "paused": L("Paused", "已暂停")
    case "cancelled": L("Stopped", "已停止")
    case "failed": L("This did not work out", "没有完成")
    case "done": L("Done", "已完成")
    default: state
    }
  }
  static func category(_ name: String) -> String {
    switch name {
    case "profile": L("About me", "个人画像")
    case "preference": L("Preference", "偏好")
    case "habit": L("Habit", "习惯")
    case "project": L("Project", "长期项目")
    case "rule": L("Rule", "行为规则")
    case "fact": L("Fact", "重要事实")
    default: name
    }
  }
  static func scope(_ scope: String) -> String {
    switch scope { case "global": L("General", "全局"); case "chat": L("Group", "群聊"); case "user": L("Person", "个人"); case "member": L("Person in a group", "群成员"); default: scope }
  }
  static func feishu(_ state: String) -> String {
    switch state { case "connected": L("Connected", "已连接"); case "connecting": L("Connecting…", "正在连接…"); case "reconnecting": L("Reconnecting…", "正在重新连接…"); case "error": L("Error", "出错"); default: L("Off", "未启用") }
  }
  private static func clock(_ hour: Int?, _ minute: Int) -> String { hour.map { String(format: " %02d:%02d", $0, minute) } ?? "" }
  static func day(_ name: String) -> String {
    let names = [L("Mon", "一"), L("Tue", "二"), L("Wed", "三"), L("Thu", "四"), L("Fri", "五"), L("Sat", "六"), L("Sun", "日")]
    return BotSchedule.days.firstIndex(of: name).map { names[$0] } ?? name
  }
  static func schedule(_ task: BotTask) -> String {
    if task.kind == "one_shot" { return L("Once", "一次性") + (task.runAt.map { " · " + date($0) } ?? "") }
    switch BotSchedule(task.rrule ?? "") {
    case .minutely(let every): return every == 1 ? L("Every minute", "每分钟") : L("Every \(every) minutes", "每 \(every) 分钟")
    case .hourly(let every): return every == 1 ? L("Every hour", "每小时") : L("Every \(every) hours", "每 \(every) 小时")
    case .daily(let every, let hour, let minute): return (every == 1 ? L("Daily", "每天") : L("Every \(every) days", "每 \(every) 天")) + clock(hour, minute)
    case .weekly(let every, let days, let hour, let minute):
      let names = days.map(day)
      return (every == 1 ? L("Weekly", "每周") : L("Every \(every) weeks", "每 \(every) 周")) + (names.isEmpty ? "" : Language.chinese ? names.joined(separator: "、") : " " + names.joined(separator: ", ")) + clock(hour, minute)
    case .other(let rule): return rule.isEmpty ? L("Recurring", "周期任务") : rule
    }
  }
  static func date(_ stamp: Int64) -> String {
    let date = Date(timeIntervalSince1970: Double(stamp) / 1000), format = DateFormatter()
    format.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M/d HH:mm"
    return format.string(from: date)
  }
  static func next(_ stamp: Int64?, _ now: Date = Date()) -> String {
    guard let stamp else { return L("Not planned", "未排期") }
    let minutes = Int((Double(stamp) / 1000 - now.timeIntervalSince1970) / 60 + 0.5)
    if minutes <= 0 { return L("Due now", "即将执行") }
    if minutes < 60 { return L("in \(minutes) min", "\(minutes) 分钟后") }
    if minutes < 1440 { return L("in \(minutes / 60) h", "\(minutes / 60) 小时后") }
    return L("in \(minutes / 1440) d", "\(minutes / 1440) 天后")
  }
  static func ago(_ stamp: Int64, _ now: Date = Date()) -> String {
    let date = Date(timeIntervalSince1970: Double(stamp) / 1000), seconds = now.timeIntervalSince(date)
    if stamp <= 0 { return "" }
    if seconds < 60 { return L("now", "刚刚") }
    if seconds < 3600 { return L("\(Int(seconds / 60)) min", "\(Int(seconds / 60)) 分钟前") }
    let format = DateFormatter()
    format.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M/d"
    return format.string(from: date)
  }
}
