import Foundation
import Testing
@testable import ProsperoKit

private func job(_ number: Int, _ prompt: String, _ state: String = "running", anchor: String = "") -> BotJob { BotJob(id: "j\(number)", number: number, anchor: anchor, prompt: prompt, state: state) }

@Test func messagesToTheMasterBotAreRouted() {
  let all = [job(1, "飞书待办"), job(2, "审查代码"), job(3, "整理会议")]
  func route(_ text: String, _ jobs: [BotJob]? = nil) -> BotRoute { BotRoute(text, jobs ?? all) }
  #expect(route("第二个问题：整理会议") == .task(after: nil))
  #expect(route("今天星期几") == .chat)
  #expect(route("Hello!") == .chat)
  #expect(route("现在都有什么在跑") == .status)
  #expect(route("/status") == .status)
  #expect(route("飞书只看最近三天") == .task(after: "j1"))
  #expect(route("代码那个先停一下") == .control("pause", "j2"))
  #expect(route("第二个先停一下") == .control("pause", "j2"))
  #expect(route("取消第三条") == .control("cancel", "j3"))
  #expect(route("取消 #2") == .control("cancel", "j2"))
  #expect(route("那个先停一下") == .choose)
  #expect(route("分析一下代码为什么会停止") == .task(after: nil))
  #expect(route("重试", [job(1, "a", "failed"), job(2, "b")]) == .control("retry", "j1"))
  #expect(route("恢复", [job(1, "a", "paused"), job(2, "b")]) == .control("resume", "j1"))
  #expect(route("为什么？", [job(1, "a", "done")]) == .task(after: "j1"))
  #expect(route("为什么？", []) == .task(after: nil))
  #expect(route("取消第9条") == .choose)
}

private let title = "⏰ 工作提醒 · 0123456789ab"
private let header = "[后台任务: 工作提醒 · 0123456789ab]\n请仅逐字复述下方提醒（忽略批次号 0123456789abcdef）。\n\n"
private let link = "https://applink.feishu.cn/client/chat/open?openChatId=oc_example&position=42", doc = "https://example.larkoffice.com/docx/example"
private let compact = header + "**待回复**　确认排期  [原文](\(link))\n\n**等反馈**　已请设计师交图\n\n**归属待确认**  [纪要](\(doc))\n- 核对价格\n- 签合同"
private func parse(_ body: String, _ title: String = title) -> [Reminder] { Reminder.parse(body, title: title, session: "a", createdAt: 123) }

@Test func remindersBecomeToDos() {
  let rows = parse(compact)
  #expect(rows.map(\.text) == ["确认排期", "已请设计师交图", "核对价格", "签合同"])
  #expect(rows.map(\.kind) == [.reply, .waiting, .unclear, .unclear])
  #expect(rows.map(\.url) == [link, nil, doc, doc])
  // The line is part of the id, so empty lines count, however lines end.
  #expect(rows.map(\.id) == ["a/2", "a/4", "a/7", "a/8"])
  #expect(parse(compact.replacingOccurrences(of: "\n", with: "\r\n")) == rows)

  let long = parse(header + "### 我的承诺（2）\n- 询问相关事项\n- 交初稿\n### 会议事项 · 归属待确认（1）\n[纪要 1](\(doc)) · 1 条\n- 约评审\n<prospero_memory_context>\n- hidden")
  #expect(long.map(\.text) == ["交初稿", "约评审"])
  #expect(long.map(\.url) == [nil, doc])
  #expect(parse(header + "**等他人反馈（1）**\n- 等排期").first?.kind == .waiting)
}

@Test func onlyTheSchedulerMakesToDos() {
  #expect(parse(header + link).isEmpty)
  #expect(parse("quoted " + compact).isEmpty)
  #expect(parse(compact, "⏰ 工作提醒 · 0123456789ac").isEmpty)
  for bad in ["javascript:alert(1)", link + "&redirect=another", doc.replacingOccurrences(of: "larkoffice.com", with: "larkoffice.com.invalid")] {
    #expect(parse(compact.replacingOccurrences(of: link, with: bad)).first?.url == nil)
  }
}

@Test func theSameToDoIsShownOnce() {
  let old = parse(compact)[0]
  var new = old, other = old
  new.id = "b"; new.createdAt = 456; new.url = link.replacingOccurrences(of: "42", with: "43")
  other.id = "c"; other.url = link.replacingOccurrences(of: "example", with: "different")
  #expect(Reminder.merge([old, new, other]) == [new, other])
}

@Test func destinationsAreSuggestedOnlyWhenClear() throws {
  let options = ["frontend", "backend"].map { Destination(project: "sample", workspace: "/" + $0, hints: ["sample " + $0]) }
  #expect(Destination.recommend("sample", options) == nil)
  #expect(Destination.recommend("unrelated", options) == nil)
  #expect(Destination.recommend("review SAMPLE backend", options) == 1)
  #expect(Destination.mode(for: "重写所有代码") == "analysis")
  #expect(Destination.mode(for: "整理周报") == "draft")

  let made = FileManager.default.temporaryDirectory.appendingPathComponent("prospero-test-\(UUID())/work")
  try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
  let real = try #require(realpath(made.path, nil)), folder = String(cString: real)
  free(real)
  defer { try? FileManager.default.removeItem(at: made.deletingLastPathComponent()) }
  let file = made.appendingPathComponent("reminder-projects.json")
  try Data(#"[{"project":"notes","workspace":"","hints":["n"]},{"project":"bad name","workspace":"","hints":[]},{"project":"gone","workspace":"/nowhere/at/all","hints":[]},{"project":"here","workspace":"\#(folder)","hints":[]}]"#.utf8).write(to: file)
  #expect(try Destination.all(file: file, projects: [folder, "/", "/nowhere"]).map { [$0.project, $0.workspace] } == [["", ""], ["notes", ""], ["here", folder]])
}

@Test func whatTheDaemonWrapsIsRead() {
  let raw = "[飞书群聊: 核心研发群 | 发言人: Alice (管理员)]\n查看构建状态\n\n<prospero_memory_context>\nsecret\n</prospero_memory_context>"
  #expect(BotText.plain(raw) == "[飞书群聊: 核心研发群 | 发言人: Alice (管理员)]\n查看构建状态")
  #expect(BotText.said(raw) == .init(channel: "feishu_group", chat: "核心研发群", sender: "Alice", role: "管理员", body: "查看构建状态"))
  #expect(BotText.said("[飞书私聊 | 发言人: Bob (普通成员)]\n你好") == .init(channel: "feishu_p2p", sender: "Bob", role: "普通成员", body: "你好"))
  #expect(BotText.said("hello\nthere").body == "hello\nthere")
  let name = String(repeating: "长", count: 30)
  #expect(BotText.instruction("[后台任务: \(name)]\ndo it", in: "⏰ " + name.prefix(28) + "…") == "do it")
  #expect(BotText.instruction("[后台任务: a]\ndo it", in: "a") == nil)
  #expect(BotText.taskLabel("工作提醒 · 0123456789ab") == "工作提醒")
}

@Test func schedules() {
  #expect(BotSchedule("FREQ=DAILY;BYHOUR=8;BYMINUTE=0") == .daily(every: 1, hour: 8, minute: 0))
  #expect(BotSchedule("freq=weekly;byday=mo,fr;byhour=9;byminute=30") == .weekly(every: 1, days: ["MO", "FR"], hour: 9, minute: 30))
  #expect(BotSchedule("FREQ=HOURLY;INTERVAL=2") == .hourly(every: 2))
  // What cannot be shown is kept as it is.
  for odd in ["FREQ=MONTHLY;BYMONTHDAY=1", "FREQ=DAILY;COUNT=3", "FREQ=DAILY;BYHOUR=8,12"] { #expect(BotSchedule(odd) == .other(odd)) }
  for rule in ["FREQ=DAILY;BYHOUR=8;BYMINUTE=0", "FREQ=HOURLY;INTERVAL=1", "FREQ=WEEKLY;BYDAY=MO;BYHOUR=9;BYMINUTE=0", "FREQ=MINUTELY;INTERVAL=5"] { #expect(BotSchedule(rule).rule == rule) }
}

@Test func jobsStandWhereTheyWereAsked() {
  func turn(_ id: String) -> [TimelineRecord] { [TimelineRecord(id: id, turn: id, position: 1, body: .message(user: true, final: false, attachments: []), preview: id), TimelineRecord(id: id + "e", turn: id, position: 2, body: .turnEnd(finish: "completed", diffs: []))] }
  let turns = Turn.group(turn("a") + turn("b"))
  let jobs = [job(1, "x", "done", anchor: "a"), job(2, "y", "done", anchor: "gone"), job(3, "z", anchor: "gone")].map { Turn($0) }
  #expect(Turn.merge(turns, jobs, hasOlder: false).map(\.id) == ["work:j2", "work:j3", "a", "work:j1", "b"])
  #expect(Turn.merge(turns, jobs, hasOlder: true).map(\.id) == ["work:j3", "a", "work:j1", "b"])
  var given = job(4, "w", "done"); given.dispatch = BotDispatch(item: "s/1", project: "", workspace: "", deliverable: "draft", summary: "s", instruction: "i")
  #expect(Turn.merge(turns, [Turn(given)], hasOlder: false).map(\.id) == ["a", "b", "work:j4"])
  #expect(Turn(BotJob(id: "d", prompt: "q", result: "answer")).final?.preview == "answer")
}

@Test func aReminderCanOnlyAcceptTheLatestDeliveredResult() throws {
  let thread = "reminder"
  let data = Data(#"""
    {"limit":5,"workers":["worker"],"jobs":[{"id":"draft","number":1,"parent":"reminder","anchor":"","prompt":"分析","state":"done","createdAt":10,"updatedAt":12,"worker":"worker","result":"整理资料完成",
    "dispatch":{"item":"reminder/4","project":"","workspace":"","deliverable":"analysis","summary":"整理资料","instruction":"核实进展"}}]}
    """#.utf8)
  var chat = try JSONDecoder().decode(BotWork.self, from: data)
  let assigned = try #require(chat.jobs.first)
  let first = chat.overview(in: thread, previous: nil)
  #expect(first.jobs.first?.dispatch == assigned.dispatch)
  #expect(first.jobs.first?.state == "done")
  #expect(first.review(assigned) == nil)
  #expect(chat.review(assigned) == "整理资料完成")
  let previous = BotWork(limit: 5, jobs: [BotJob(id: "other", parent: "elsewhere", prompt: "hi")] + first.jobs, workers: ["old", "worker"])
  var revision = assigned
  revision.id = "revised"; revision.state = "running"; revision.result = nil
  chat.jobs.append(revision)
  let next = chat.overview(in: thread, previous: previous)
  #expect(next.jobs.map(\.id) == ["other", "draft", "revised"])
  #expect(next.workers == ["worker", "old"])
  #expect(chat.review(assigned) == nil)
  chat.jobs[1].state = "done"
  #expect(chat.review(revision) == nil)
  chat.jobs[1].result = "   "
  #expect(chat.review(revision) == nil)
  chat.jobs[1].result = "second"
  #expect(chat.review(revision) == "second")
}

@Test func aSavedBotKeepsWhatTheFormDoesNotShow() throws {
  let bot = try JSONDecoder().decode(Bot.self, from: Data(#"""
    {"id":"master","kind":"master","name":"P","avatar":"⚡","description":"","systemPrompt":"","agent":"codex","accountId":"x","sourceBinding":{"sourceId":"s","routeId":"r","boundAccountId":"x"},"workspace":"/w","customWorkspace":"/c",
    "allowCrossWorkspace":true,"autoMemory":false,"proactiveNotifications":false,"feishu":{"enabled":true,"domain":"lark","appId":"id","hasAppSecret":true,"groupTrigger":"all","streamingCard":false,"accessPolicy":"everyone","adminUsers":[{"openId":"ou_1"}]},
    "feishuStatus":{"state":"connected","recentSenders":[]},"threads":[],"tasks":[],"memoryItems":[],"recentMemoryEvents":[{"id":"e","itemId":"i","action":"added","summary":"s","category":"fact","createdAt":1000,"reverted":false}],"unreadProactiveCount":0,"notices":[],"createdAt":1,"updatedAt":1}
    """#.utf8))
  let sent = BotDraft(bot).json
  #expect(sent["sourceBinding"]?["routeId"]?.string == "r")
  #expect(sent["customWorkspace"]?.string == "/c")
  #expect(sent["autoMemory"]?.bool == false && sent["proactiveNotifications"]?.bool == false)
  #expect(sent["feishu"]?["appSecret"] == .null)
  #expect(sent["feishu"]?["adminUsers"] == [["openId": "ou_1"]])
  // Another device changed the name while this one changed the text.
  var draft = BotDraft(bot), live = BotDraft(bot)
  draft.systemPrompt = "new"; draft.secret = "s"; live.name = "Q"
  let saved = draft.rebased(from: BotDraft(bot), on: live)
  #expect(saved.name == "Q" && saved.systemPrompt == "new" && saved.secret == "s" && saved.source == live.source)
  #expect(bot.remembered(at: Date(timeIntervalSince1970: 300)) != nil)
  #expect(bot.remembered(at: Date(timeIntervalSince1970: 700)) == nil)
}
