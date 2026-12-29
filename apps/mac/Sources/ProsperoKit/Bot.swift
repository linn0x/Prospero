import Foundation

/// A pattern as JavaScript reads it: `$` is written `\z`, and classes name their signs.
struct Pattern: @unchecked Sendable {
  private let regex: NSRegularExpression
  init(_ pattern: String, anyCase: Bool = false) { regex = try! NSRegularExpression(pattern: pattern, options: anyCase ? .caseInsensitive : []) }
  /// The whole match and its groups.
  func match(_ text: String) -> [String?]? { find(text)?.groups }
  func find(_ text: String) -> (range: NSRange, groups: [String?])? {
    let all = text as NSString
    guard let found = regex.firstMatch(in: text, range: NSRange(location: 0, length: all.length)) else { return nil }
    return (found.range, (0..<found.numberOfRanges).map { found.range(at: $0).location == NSNotFound ? nil : all.substring(with: found.range(at: $0)) })
  }
  func matches(_ text: String) -> Bool { find(text) != nil }
  func replace(_ text: String, _ with: String) -> String { regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: with) }
}
extension String {
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: What the daemon knows

public struct BotSource: Codable, Hashable, Sendable { public var sourceId, routeId, boundAccountId: String
  public init(sourceId: String, routeId: String, boundAccountId: String) { self.sourceId = sourceId; self.routeId = routeId; self.boundAccountId = boundAccountId }
}
public struct BotAdmin: Codable, Hashable, Identifiable, Sendable {
  public var openId: String
  public var name: String?
  public var id: String { openId }
  public init(openId: String, name: String?) { self.openId = openId; self.name = name }
}

public struct BotThread: Decodable, Hashable, Identifiable, Sendable {
  public var id, botId, sessionId, title, channel: String
  public var isPrimary: Bool
  public var unreadCount, messageCount: Int
  public var lastProactiveAt: Int64?
  public var feishuChatId, chatName, lastSenderId, lastSenderName, lastMessagePreview: String?
  public var createdAt, updatedAt: Int64
  public var isDesktop: Bool { channel == "desktop" }
  public var isGroup: Bool { channel == "feishu_group" }
  /// What a scheduled task said in a conversation of its own.
  public var reminder: String? { title.hasPrefix("⏰ ") ? BotText.taskLabel(String(title.dropFirst(2)).trimmed) : nil }
}

public struct BotTask: Decodable, Hashable, Identifiable, Sendable {
  public var id, name, prompt, kind, status, delivery: String
  public var rrule, notifyFeishuChatId, lastSummary, lastError: String?
  public var runAt, lastRunAt, nextRunAt: Int64?
  public var notifyApp: Bool
  public var runCount: Int
}

public struct BotMemoryItem: Decodable, Hashable, Identifiable, Sendable {
  public static let categories = ["profile", "preference", "habit", "project", "rule", "fact"]
  public var id, category, content, scope, source: String
  public var pinned, archived: Bool
}
public struct BotMemoryEvent: Decodable, Hashable, Identifiable, Sendable {
  public var id, itemId, action, summary: String
  public var createdAt: Int64
  public var reverted: Bool
}
public struct BotNotice: Decodable, Hashable, Identifiable, Sendable {
  public var id, threadId, title, summary: String
  public var taskId: String?
  public var createdAt: Int64
  public var read: Bool
}
/// One Markdown file of memory: for all, a chat, a user, or a user in a chat.
public struct BotMemoryEntry: Decodable, Hashable, Identifiable, Sendable {
  public var key, scope, label, preview: String
  public var chatId, chatName, userId, userName: String?
  public var hasContent: Bool
  public var id: String { key }
}
public struct BotMemoryText: Decodable, Hashable, Sendable { public var key, scope, label, content: String }

public struct Bot: Decodable, Hashable, Identifiable, Sendable {
  public struct Feishu: Decodable, Hashable, Sendable {
    public var enabled, hasAppSecret, streamingCard: Bool
    public var domain, appId, groupTrigger, accessPolicy: String
    public var adminUsers: [BotAdmin]
  }
  public struct Visitor: Decodable, Hashable, Identifiable, Sendable {
    public var openId: String
    public var name, lastChatId, lastChatName: String?
    public var lastSeenAt: Int64
    public var denied: Bool
    public var id: String { openId }
  }
  public struct FeishuStatus: Decodable, Hashable, Sendable { public var state: String; public var botName, lastError: String?; public var recentSenders: [Visitor] }

  public var id, kind, name, avatar, description, systemPrompt, agent, workspace: String
  public var accountId, model, effort, customWorkspace: String?
  public var sourceBinding: BotSource?
  public var allowCrossWorkspace, autoMemory, proactiveNotifications: Bool
  public var feishu: Feishu
  public var feishuStatus: FeishuStatus
  public var threads: [BotThread]
  public var tasks: [BotTask]
  public var memoryItems: [BotMemoryItem]
  public var recentMemoryEvents: [BotMemoryEvent]
  public var unreadProactiveCount: Int
  public var latestProactiveNotice: BotNotice?
  /// What its tasks said lately; an older computer does not send them.
  public var notices: [BotNotice]?

  public var isMaster: Bool { kind == "master" }
  public var primary: BotThread? { threads.first(where: \.isPrimary) }
  /// The main conversation, then what changed last.
  public var conversations: [BotThread] { threads.enumerated().sorted { a, b in a.element.isPrimary != b.element.isPrimary ? a.element.isPrimary : a.element.updatedAt != b.element.updatedAt ? a.element.updatedAt > b.element.updatedAt : a.offset < b.offset }.map(\.element) }
  public var unread: Int { threads.reduce(0) { $0 + $1.unreadCount } }
  /// Only its latest news, and only for ten minutes.
  public func remembered(at now: Date = Date()) -> BotMemoryEvent? { recentMemoryEvents.first.flatMap { !$0.reverted && $0.action == "added" && now.timeIntervalSince1970 * 1000 - Double($0.createdAt) <= 600_000 ? $0 : nil } }
  /// Threads that hold to-dos: the scheduler's own, for a task there still is.
  public var reminderThreads: [BotThread] {
    let names = Set(tasks.map { "⏰ " + $0.name })
    return threads.filter { $0.isDesktop && ($0.lastProactiveAt ?? 0) > 0 && names.contains($0.title) && Reminder.isThread($0.title) }.sorted { $0.createdAt > $1.createdAt }
  }
  /// It collects to-dos, even if none arrived yet.
  public var hasReminders: Bool { isMaster && tasks.contains { Reminder.isThread("⏰ " + $0.name) } }
  public func speaker(_ openId: String) -> String? {
    feishu.adminUsers.first { $0.openId == openId }?.name.flatMap { $0.trimmed.isEmpty ? nil : $0.trimmed } ?? feishuStatus.recentSenders.first { $0.openId == openId }?.name
  }

  /// The pane that shows it. Bots are in no project; their tabs are together.
  public var pane: String { Self.pane(id) }
  public static func pane(_ id: String) -> String { "bot:" + id }
  public static func parse(_ pane: String) -> String? { pane.hasPrefix("bot:") ? String(pane.dropFirst(4)) : nil }
  public static let place = "bots:"
}

/// What the user can change. The daemon takes a Bot only as a whole.
public struct BotDraft: Equatable, Sendable {
  public var name = "", avatar = "🤖", description = "", systemPrompt = ""
  public var agent = "claude"
  public var accountId: String?
  public var model: String?
  public var effort: String?
  public var source: BotSource?
  public var customWorkspace: String?
  public var allowCrossWorkspace = false, autoMemory = true, proactiveNotifications = true
  public var feishu = false, domain = "feishu", appId = "", groupTrigger = "mention", streamingCard = true, accessPolicy = "admins_only"
  /// Empty keeps the one that is saved.
  public var secret = ""
  public var admins: [BotAdmin] = []

  public init() {}
  public init(_ bot: Bot) {
    name = bot.name; avatar = bot.avatar; description = bot.description; systemPrompt = bot.systemPrompt
    agent = bot.agent; accountId = bot.accountId; model = bot.model; effort = bot.effort; source = bot.sourceBinding
    customWorkspace = bot.customWorkspace; allowCrossWorkspace = bot.allowCrossWorkspace; autoMemory = bot.autoMemory; proactiveNotifications = bot.proactiveNotifications
    feishu = bot.feishu.enabled; domain = bot.feishu.domain; appId = bot.feishu.appId; groupTrigger = bot.feishu.groupTrigger
    streamingCard = bot.feishu.streamingCard; accessPolicy = bot.feishu.accessPolicy; admins = bot.feishu.adminUsers
  }
  public var json: JSON {
    func some(_ text: String?) -> JSON { text.map(JSON.string) ?? .null }
    return [
      "name": .string(name.trimmed), "avatar": .string(avatar.trimmed), "description": .string(description.trimmed), "systemPrompt": .string(systemPrompt.trimmed),
      "agent": .string(agent), "accountId": some(accountId), "model": some(model), "effort": some(effort),
      "sourceBinding": source.map { ["sourceId": .string($0.sourceId), "routeId": .string($0.routeId), "boundAccountId": .string($0.boundAccountId)] } ?? .null,
      "customWorkspace": some(customWorkspace), "allowCrossWorkspace": .bool(allowCrossWorkspace), "autoMemory": .bool(autoMemory), "proactiveNotifications": .bool(proactiveNotifications),
      "feishu": [
        "enabled": .bool(feishu), "domain": .string(domain), "appId": .string(appId.trimmed), "appSecret": secret.trimmed.isEmpty ? .null : .string(secret.trimmed),
        "groupTrigger": .string(groupTrigger), "streamingCard": .bool(streamingCard), "accessPolicy": .string(accessPolicy), "adminUsers": Self.json(admins),
      ],
    ]
  }
  /// One field, to be copied from one Bot to another.
  public struct Part: Sendable {
    let same: @Sendable (BotDraft, BotDraft) -> Bool
    public let copy: @Sendable (BotDraft, inout BotDraft) -> Void
    init<Value: Equatable & Sendable>(_ path: WritableKeyPath<BotDraft, Value> & Sendable) { same = { $0[keyPath: path] == $1[keyPath: path] }; copy = { $1[keyPath: path] = $0[keyPath: path] } }
  }
  public static let runtime = [Part(\.agent), Part(\.accountId), Part(\.model), Part(\.effort), Part(\.source)]
  static let parts = runtime + [
    Part(\.name), Part(\.avatar), Part(\.description), Part(\.systemPrompt), Part(\.customWorkspace), Part(\.allowCrossWorkspace), Part(\.autoMemory), Part(\.proactiveNotifications),
    Part(\.feishu), Part(\.domain), Part(\.appId), Part(\.groupTrigger), Part(\.streamingCard), Part(\.accessPolicy), Part(\.secret), Part(\.admins),
  ]
  /// The Bot as it is now, with what was changed since `base`.
  public func rebased(from base: BotDraft, on live: BotDraft) -> BotDraft {
    var next = live
    for part in Self.parts where !part.same(self, base) { part.copy(self, &next) }
    return next
  }
  public static func json(_ admins: [BotAdmin]) -> JSON { .list(admins.map { .object(["openId": .string($0.openId), "name": $0.name.map(JSON.string)].compactMapValues { $0 }) }) }
}

public struct BotResult: Decodable, Sendable {
  public struct Probe: Decodable, Sendable { public var ok, wsReady: Bool; public var botName: String?; public var message: String }
  public var ok: Bool
  public var bot: Bot?
  public var bots: [Bot]?
  public var thread: BotThread?
  public var sessionId: String?
  public var probe: Probe?
  public var memory: BotMemoryText?
  public var memories: [BotMemoryEntry]?
  public var error: FeatureError?
}

// MARK: Requests side by side

public struct BotDispatch: Codable, Hashable, Sendable {
  public static let modes = ["analysis", "draft", "code"]
  public var item, project, workspace, deliverable, summary, instruction: String
  public init(item: String, project: String, workspace: String, deliverable: String, summary: String, instruction: String) {
    self.item = item; self.project = project; self.workspace = workspace; self.deliverable = deliverable; self.summary = summary; self.instruction = instruction
  }
}

/// A request to the master Bot, worked on in a session of its own.
public struct BotJob: Decodable, Hashable, Identifiable, Sendable {
  public var id: String
  public var number: Int
  public var parent, anchor, prompt, state: String
  public var createdAt, updatedAt: Int64
  public var worker, after, result: String?
  public var dispatch: BotDispatch?
  public var images: Int?
  public init(id: String, number: Int = 0, parent: String = "", anchor: String = "", prompt: String, state: String = "done", at: Int64 = 0, result: String? = nil) {
    self.id = id; self.number = number; self.parent = parent; self.anchor = anchor; self.prompt = prompt; self.state = state; createdAt = at; updatedAt = at; self.result = result
  }
  /// It has one of the few places for work.
  public var isActive: Bool { ["starting", "running", "waiting", "pausing", "cancelling"].contains(state) }
  public var isOver: Bool { ["done", "failed", "cancelled"].contains(state) }
}
public struct BotWork: Decodable, Hashable, Sendable {
  public var limit: Int
  public var jobs: [BotJob]
  public var workers: [String]
  public init(limit: Int, jobs: [BotJob], workers: [String]) { self.limit = limit; self.jobs = jobs; self.workers = workers }

  /// A command returns just one chat. Keep the other chats but never keep
  /// their (possibly large) answers in the overview.
  public func overview(in parent: String, previous: BotWork?) -> BotWork {
    let rest = previous?.jobs.filter { $0.parent != parent } ?? []
    let fresh = jobs.filter { $0.parent == parent }.map { var job = $0; job.result = nil; return job }
    var seen = Set(workers)
    return BotWork(limit: limit, jobs: rest + fresh, workers: workers + (previous?.workers ?? []).filter { seen.insert($0).inserted })
  }

  /// A revision can start while the sheet is opening. Never approve the
  /// previous draft or a missing result file in its place.
  public func review(_ job: BotJob) -> String? {
    guard let item = job.dispatch?.item, let latest = jobs.last(where: { $0.parent == job.parent && $0.dispatch?.item == item }),
          latest.id == job.id, latest.state == "done", let text = latest.result, !text.trimmed.isEmpty else { return nil }
    return text
  }
}

public enum BotCommand: Sendable {
  case submit(String, anchor: String, after: String?, [ChatAttachment])
  case delegate(BotDispatch)
  /// "pause", "resume", "cancel" or "retry".
  case control(String, String)
}

extension DaemonClient {
  public func bots() async throws -> [Bot] { try await bot("list").bots ?? [] }
  @discardableResult
  public func bot(_ kind: String, _ fields: [String: JSON?] = [:]) async throws -> BotResult {
    let action = (["kind": .string(kind)] as [String: JSON?]).merging(fields) { $1 }.compactMapValues { $0 }
    let result: BotResult = try await post("/v1/bots", ["type": "bot.action", "requestId": "mac", "action": .object(action)] as JSON, timeout: kind == "list" ? 15 : 60)
    guard result.ok else { throw result.error ?? FeatureError(code: "", message: "Bot") }
    return result
  }
  public func work(_ parent: String? = nil) async throws -> BotWork { try await get("/v1/bots/work", ["parent": parent]) }
  public func work(_ parent: String, _ command: BotCommand) async throws -> BotWork {
    struct Submit: Encodable { var kind = "submit", prompt, anchor: String; var after: String?; var attachments: [ChatAttachment] }
    struct Delegate: Encodable { var kind = "delegate"; var dispatch: BotDispatch }
    struct Request<Command: Encodable>: Encodable { var parent: String; var command: Command }
    switch command {
    case .submit(let text, let anchor, let after, let pictures): return try await post("/v1/bots/work", Request(parent: parent, command: Submit(prompt: text, anchor: anchor, after: after, attachments: pictures)), timeout: 180)
    case .delegate(let dispatch): return try await post("/v1/bots/work", Request(parent: parent, command: Delegate(dispatch: dispatch)), timeout: 60)
    case .control(let verb, let id): return try await post("/v1/bots/work", Request(parent: parent, command: ["kind": verb, "id": id]), timeout: 60)
    }
  }
}

/// What a message to the master Bot asks for.
public enum BotRoute: Equatable, Sendable {
  /// Said to the Bot itself.
  case chat
  case status
  /// It speaks of an earlier request, but not of which.
  case choose
  case task(after: String?)
  case control(String, String)

  private static let ordinal = Pattern("第([一二三四五六七八九十])(?=个|条|项)")
  private static let progress = Pattern(#"^(?:现在|目前)?(?:都有|有)?(?:什么|哪些|多少)?(?:任务)?(?:在跑|在运行|正在运行|任务进度|任务状态|并行任务|在处理)(?:的任务)?[？?。]*\z|^/status\z"#, anyCase: true)
  private static let small = Pattern(#"^(?:你好|您好|早上好|谢谢|hi|hello|thanks|今天星期几|今天几号|你是谁|你能做什么)[！!？?。]*\z"#, anyCase: true)
  private static let which = Pattern(#"^(?:(?:请|帮我)?(?:取消|暂停|停止|恢复|重试|追问)\s*(?:任务)?\s*)?(#|第)([0-9]+)(?:个|号|条|项|(?![0-9A-Za-z_]))"#)
  private static let verb = Pattern(#"^(?:请|帮我)?(?:把)?(?:(?:飞书|代码|会议|纪要|日历|邮件|文档|周报|项目|待办)?(?:那个|那条|这条|那项|任务)|#[0-9]+|第[0-9]+(?:个|条|项)(?:任务)?)?\s*(暂停|先停一下|停一下|取消|停止|继续运行|恢复|重试)(?:一下|任务|第?[0-9]+(?:个|条|项)?|#[0-9]+|那个|\s)*[。！!]*\z"#)
  private static let follow = Pattern(#"^(?:接着|继续刚才|刚才的|上一个|上一条|上面|这个呢|然后呢|详细说|展开说|为什么[？?。]*\z|改成|缩小到|只看|再补充|基于上面|把刚才)|(?:那个|那条|这条|那项|只看|改成|补充一下)"#)
  private static let named = Pattern("^追问|^#")
  private static let topics = ["飞书", "代码", "会议", "纪要", "日历", "邮件", "文档", "周报", "项目", "待办"]

  /// Takes only what names one request, by number or by a topic that no other
  /// has. It never guesses which work to stop.
  public init(_ input: String, _ jobs: [BotJob]) {
    var text = input.trimmed
    while let found = Self.ordinal.find(text), let sign = found.groups[1]?.first, let place = Array("零一二三四五六七八九十").firstIndex(of: sign) { text = (text as NSString).replacingCharacters(in: found.range, with: "第\(place)") }
    if Self.progress.matches(text) { self = .status; return }
    if Self.small.matches(text) { self = .chat; return }
    let place = Self.which.match(text), verb = Self.verb.match(text)?[1], follows = Self.follow.matches(text)
    let active = jobs.filter { $0.isActive || $0.state == "queued" || $0.state == "paused" }
    // A numbered list of new questions does not speak of old ones.
    let explicit = verb != nil || follows || Self.named.matches(text) ? place : nil
    let topics = Self.topics.filter(text.contains)
    let candidates = switch verb {
    case "重试": jobs.filter { $0.state == "failed" }
    case "恢复", "继续运行": active.filter { $0.state == "paused" }
    case nil: jobs
    default: active
    }
    var target: BotJob?
    if let explicit, let number = Int(explicit[2] ?? "") {
      target = explicit[1] == "#" ? jobs.first { $0.number == number } : candidates.indices.contains(number - 1) ? candidates[number - 1] : nil
    } else if explicit == nil, verb != nil || follows {
      if !topics.isEmpty {
        let related = candidates.filter { job in topics.contains(where: job.prompt.contains) }
        target = related.count == 1 || verb == nil ? related.last : nil
      } else if verb != nil { target = candidates.count == 1 ? candidates[0] : nil }
      else if active.count <= 1 || text.contains("上一个") || text.contains("上一条") { target = jobs.last }
    }
    guard verb != nil || explicit != nil || follows && !jobs.isEmpty else { self = .task(after: nil); return }
    guard let target else { self = .choose; return }
    switch verb {
    case nil: self = .task(after: target.id)
    case "取消", "停止": self = .control("cancel", target.id)
    case "恢复", "继续运行": self = .control("resume", target.id)
    case "重试": self = .control("retry", target.id)
    default: self = .control("pause", target.id)
    }
  }
}

// MARK: Words that the daemon wraps around messages

public enum BotText {
  private static let memory = Pattern(#"\n*<prospero_memory_context>[\s\S]*?(?:</prospero_memory_context>|\z)\s*"#)
  private static let group = Pattern(#"^\[飞书群聊:\s*(.+?)\s*\|\s*发言人:\s*(.+?)(?:\s*\(([^()]+)\))?\]\z"#), direct = Pattern(#"^\[飞书私聊\s*\|\s*发言人:\s*(.+?)(?:\s*\(([^()]+)\))?\]\z"#)
  private static let envelope = Pattern(#"^\[后台任务: ([^\r\n]+)\]\r?\n([\s\S]+)\z"#), work = Pattern(#"^工作提醒 · [a-f0-9]{12}\z"#)

  /// Without the notes that the daemon adds for the agent.
  public static func plain(_ text: String) -> String { memory.replace(text, "").trimmed }

  public struct Said: Equatable, Sendable {
    public var channel, chat, sender, role: String?
    public var body: String
    public var isAdmin: Bool { role == "管理员" }
    public init(channel: String? = nil, chat: String? = nil, sender: String? = nil, role: String? = nil, body: String) { self.channel = channel; self.chat = chat; self.sender = sender; self.role = role; self.body = body }
  }
  /// Who said something in Feishu; the daemon puts that in the first line.
  public static func said(_ raw: String) -> Said {
    let text = plain(raw), lines = text.unicodeScalars.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map { String($0).trimmed }
    let first = lines[0], rest = lines.count > 1 ? lines[1] : ""
    func some(_ text: String?) -> String? { text.map(\.trimmed).flatMap { $0.isEmpty ? nil : $0 } }
    if let found = group.match(first) { return Said(channel: "feishu_group", chat: some(found[1]), sender: some(found[2]), role: some(found[3]), body: rest) }
    if let found = direct.match(first) { return Said(channel: "feishu_p2p", sender: some(found[1]), role: some(found[2]), body: rest) }
    return Said(body: text)
  }
  /// An id is no name; its ends tell it from others.
  public static func short(_ sender: String) -> String { sender.hasPrefix("ou_") && sender.count > 14 ? "\(sender.prefix(7))…\(sender.suffix(4))" : sender }

  /// The name as shown; the real one is what tasks and threads are matched by.
  public static func taskLabel(_ name: String) -> String { work.matches(name) ? "工作提醒" : name }
  /// The task whose words these seem to be, only to show them as such.
  public static func scheduled(_ body: String) -> (name: String, text: String)? { envelope.match(body).flatMap { found in found[1].flatMap { name in found[2].map { (name, $0) } } } }
  /// What the scheduler sent to a thread that it made. The same words from
  /// anyone else are only a message.
  public static func instruction(_ body: String, in title: String?) -> String? {
    guard let title, title.hasPrefix("⏰ "), let found = envelope.match(body), let name = found[1]?.unicodeScalars else { return nil }
    let shown = String(String.UnicodeScalarView(name.prefix(28))) + (name.count > 28 ? "…" : "")
    return shown == String(title.dropFirst(2)) ? found[2] : nil
  }
}

// MARK: To-dos

/// A to-do found in what the scheduler wrote.
public struct Reminder: Hashable, Identifiable, Sendable {
  public enum Kind: Sendable { case mine, reply, mention, waiting, unclear }
  /// The thread's session and the line.
  public var id: String
  public var kind: Kind
  public var text: String
  public var url: String?
  public var createdAt: Int64
  public var session: String { String(id.prefix { $0 != "/" }) }
  /// The most the daemon reads of one reminder.
  public static let longest: Int64 = 256_000

  private static let sections: [String: Kind] = [
    "我的承诺": .mine, "我来做": .mine, "待我回复": .reply, "待回复": .reply, "纪要中提到我": .mention, "会议提及": .mention,
    "等他人反馈": .waiting, "等反馈": .waiting, "会议事项 · 归属待确认": .unclear, "归属待确认": .unclear,
  ]
  private static let thread = Pattern(#"^⏰ 工作提醒 · [a-f0-9]{12}\z"#)
  private static let heading = Pattern(#"^(?:### (.+)|\*\*(.+?)\*\*)(.*)\z"#), count = Pattern(#"（[0-9]+）\z"#)
  private static let document = Pattern(#"^\[纪要(?: [0-9]+)?\]\((\S+)\)(?: · [0-9]+ 条)?\z"#), link = Pattern(#"\s+\[(?:原文|纪要)\]\((\S+)\)\z"#), missing = Pattern(#"（原文暂不可用）\z"#)
  private static let empty = Pattern("^(?:询问相关事项|跟进相关工作|确认具体情况|处理相关事宜|请查看原文|内容需核对，请查看原文)[。！]?\\z")
  private static let chat = Pattern(#"^https://applink\.(?:feishu\.cn|larksuite\.com)/client/chat/open\?openChatId=oc_[A-Za-z0-9_-]{4,100}&position=[0-9]{1,24}\z"#)
  private static let file = Pattern(#"^https://[A-Za-z0-9_-]+\.(?:larkoffice\.com|feishu\.cn|larksuite\.com)/(?:docx|minutes)/[A-Za-z0-9_-]{5,90}\z"#)
  private static let position = Pattern(#"&position=[0-9]+\z"#), blank = Pattern(#"[\s。]+"#)

  public static func isThread(_ title: String) -> Bool { thread.matches(title) }
  private static func safe(_ link: String?) -> String? { link.flatMap { chat.matches($0) || file.matches($0) ? $0 : nil } }

  /// Reads only what the scheduler sent. Later messages, answers, bare links and
  /// memory never make a to-do.
  public static func parse(_ body: String, title: String, session: String, createdAt: Int64) -> [Reminder] {
    guard isThread(title), let prompt = BotText.instruction(body.replacingOccurrences(of: "\r\n", with: "\n", options: .literal), in: title), prompt.hasPrefix("请仅逐字复述下方提醒（忽略批次号 ") else { return [] }
    var rows: [Reminder] = [], kind: Kind?, note: String?
    let digest = prompt.components(separatedBy: "<prospero_memory_context>")[0]
    for (index, raw) in digest.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
      let line = String(raw).trimmed
      if line.isEmpty { continue }
      var text = line
      if let found = heading.match(line) {
        kind = sections[count.replace(found[1] ?? found[2] ?? "", "")]
        note = nil
        text = (found[3] ?? "").trimmed
      } else if line.hasPrefix("- ") { text = String(line.dropFirst(2)) }
      else if !line.hasPrefix("[纪要"), !line.hasPrefix("原文暂不可用") { continue }
      guard let kind, !text.isEmpty else { continue }
      let source = document.match(text)
      if source != nil || text.hasPrefix("原文暂不可用") { note = safe(source?[1]); continue }
      let link = link.find(text)
      if let link { text = (text as NSString).substring(to: link.range.location) }
      text = missing.replace(text, "").trimmed
      if text.isEmpty || text.utf16.count > 300 || empty.matches(text) { continue }
      rows.append(Reminder(id: "\(session)/\(index)", kind: kind, text: text, url: link == nil ? note : safe(link?.groups[1]), createdAt: createdAt))
    }
    return rows
  }

  /// The same to-do of the same chat, once, as it was said last.
  public static func merge(_ items: [Reminder]) -> [Reminder] {
    var seen = Set<String>()
    return items.enumerated().sorted { ($1.element.createdAt, $0.offset) < ($0.element.createdAt, $1.offset) }.map(\.element).filter { item in
      seen.insert("\(item.url.map { position.replace($0, "") } ?? item.id)\n\(item.kind)\n\(blank.replace(item.text, ""))").inserted
    }
  }
}

/// Where a to-do can be worked on.
public struct Destination: Hashable, Sendable {
  public var project, workspace: String
  public var hints: [String]
  public init(project: String = "", workspace: String = "", hints: [String] = []) { self.project = project; self.workspace = workspace; self.hints = hints }

  /// The one that a text names, if only one does. A longer name counts more.
  public static func recommend(_ text: String, _ options: [Destination]) -> Int? {
    func plain(_ text: String) -> String { text.lowercased().filter { !$0.isWhitespace && $0 != "_" && $0 != "-" } }
    let text = plain(text)
    let scores = options.map { ([$0.project] + $0.hints).map(plain).filter { $0.utf16.count >= 2 && text.contains($0) }.map(\.utf16.count).max() ?? 0 }
    guard let best = scores.max(), best > 0, scores.filter({ $0 == best }).count == 1 else { return nil }
    return scores.firstIndex(of: best)
  }
  private static let writing = Pattern("周报|简报|草稿|纪要|撰写|写一|拟写|拟定|报告|文案|答辩|材料|邮件|回复")
  /// Never code: that is for the user to say.
  public static func mode(for text: String) -> String { writing.matches(text) ? "draft" : "analysis" }

  private static let managed = Pattern(#"(?:^|/)bots/(?:master|bot-[a-z0-9_-]+)/workspace(?:/|\z)"#, anyCase: true), name = Pattern(#"^[A-Za-z0-9_.-]{1,90}\z"#)
  /// No folder, those that the user's file names, and the projects.
  public static func all(file: URL, projects: [String], home: String = NSHomeDirectory()) throws -> [Destination] {
    func safe(_ path: String) -> Bool {
      var folder: ObjCBool = false
      guard path.hasPrefix("/"), path != "/", path != home, !managed.matches(path), FileManager.default.fileExists(atPath: path, isDirectory: &folder), folder.boolValue, let real = realpath(path, nil) else { return false }
      defer { free(real) }
      return String(cString: real) == path
    }
    var result = [Destination()], named = Set<String>()
    if let data = try? Data(contentsOf: file) {
      guard case .list(let rows) = try JSONDecoder().decode(JSON.self, from: data) else { throw FeatureError(code: "", message: file.lastPathComponent) }
      for row in rows {
        guard let project = row["project"]?.string, name.matches(project), let workspace = row["workspace"]?.string, workspace.isEmpty || safe(workspace), case .list(let hints) = row["hints"] else { continue }
        let words = hints.compactMap(\.string)
        guard words.count == hints.count, words.allSatisfy({ $0.utf16.count <= 64 }) else { continue }
        result.append(Destination(project: project, workspace: workspace, hints: words))
        named.insert(workspace)
      }
    }
    for path in projects where !named.contains(path) && safe(path) { result.append(Destination(workspace: path)) }
    return result
  }
}

// MARK: Schedules

/// When a task runs, in the words of a calendar. What this does not know stays as it was written.
public enum BotSchedule: Equatable, Sendable {
  public static let days = ["MO", "TU", "WE", "TH", "FR", "SA", "SU"]
  case minutely(every: Int), hourly(every: Int)
  case daily(every: Int, hour: Int?, minute: Int)
  case weekly(every: Int, days: [String], hour: Int?, minute: Int)
  case other(String)

  public init(_ rule: String) {
    let raw = rule.trimmed.uppercased()
    var parts: [String: String] = [:]
    for part in raw.split(separator: ";") { let pair = part.split(separator: "=", maxSplits: 1).map(String.init); if pair.count == 2 { parts[pair[0]] = pair[1] } }
    let known: Set = ["FREQ", "INTERVAL", "BYHOUR", "BYMINUTE", "BYDAY"], every = parts["INTERVAL"].map { Int($0) ?? 0 } ?? 1
    let hour = parts["BYHOUR"].map { Int($0) ?? -1 }, minute = parts["BYMINUTE"].map { Int($0) ?? -1 } ?? 0, days = parts["BYDAY"]?.split(separator: ",").map(String.init) ?? []
    guard Set(parts.keys).isSubset(of: known), every > 0, hour.map((0..<24).contains) != false, (0..<60).contains(minute), Set(days).isSubset(of: Self.days) else { self = .other(raw); return }
    switch parts["FREQ"] {
    case "MINUTELY" where hour == nil && days.isEmpty && parts["BYMINUTE"] == nil: self = .minutely(every: every)
    case "HOURLY" where hour == nil && days.isEmpty && parts["BYMINUTE"] == nil: self = .hourly(every: every)
    case "DAILY" where days.isEmpty: self = .daily(every: every, hour: hour, minute: minute)
    case "WEEKLY": self = .weekly(every: every, days: days, hour: hour, minute: minute)
    default: self = .other(raw)
    }
  }
  public var rule: String {
    func time(_ hour: Int?, _ minute: Int) -> String { hour.map { ";BYHOUR=\($0);BYMINUTE=\(minute)" } ?? "" }
    func step(_ every: Int) -> String { every == 1 ? "" : ";INTERVAL=\(every)" }
    switch self {
    case .minutely(let every): return "FREQ=MINUTELY;INTERVAL=\(every)"
    case .hourly(let every): return "FREQ=HOURLY;INTERVAL=\(every)"
    case .daily(let every, let hour, let minute): return "FREQ=DAILY" + step(every) + time(hour, minute)
    case .weekly(let every, let days, let hour, let minute): return "FREQ=WEEKLY" + step(every) + (days.isEmpty ? "" : ";BYDAY=" + days.joined(separator: ",")) + time(hour, minute)
    case .other(let raw): return raw
    }
  }
}
