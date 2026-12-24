import ProsperoKit
import SwiftUI

/// What a Bot does by itself, at a time or again and again.
struct BotTasks: View {
  let room: BotRoom
  let bot: Bot
  let controller: WindowController?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      PageHeader(title: L("Tasks", "定时任务"), about: L("\(bot.name) works on these by itself and tells you what came of it.", "\(bot.name) 会按时自动执行，并把结果告诉你。")) {
        Button { edit(nil) } label: { IconLabel(L("New Task", "新建任务"), "plus") }.buttonStyle(PillStyle(prominent: true))
      }
      if bot.tasks.isEmpty {
        Empty(icon: "calendar-clock", title: L("No tasks yet", "还没有定时任务"), about: L("Start with one of these, or make your own.", "可以从下面的例子开始，也可以自己新建。")) {
          HStack(spacing: 8) {
            ForEach(TaskDraft.presets, id: \.name) { preset in Button(preset.name) { edit(preset) } }
          }.buttonStyle(PillStyle(small: true)).padding(.top, 8)
        }
      } else {
        TimelineView(.periodic(from: .now, by: 30)) { time in Section { ForEach(bot.tasks) { row($0, time.date) } } }
      }
    }
  }
  private func edit(_ form: TaskDraft?, _ task: BotTask? = nil) { controller?.showSheet { TaskForm(room: room, bot: bot, task: task, draft: form ?? .init(), close: $0) } }

  private func row(_ task: BotTask, _ now: Date) -> some View {
    let paused = task.status == "paused", over = task.status == "completed", failed = task.lastError != nil
    let prompt = task.prompt.hasPrefix("请仅逐字复述下方提醒") ? L("Automated reminder", "自动提醒") : task.prompt
    return Row {
      HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 8) {
            Text(BotText.taskLabel(task.name)).font(.ui(size: 13, weight: .medium)).lineLimit(1)
            if paused || over { Tag(text: paused ? L("Paused", "已暂停") : L("Done", "已完成")) }
          }
          Text(prompt).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(2)
          Text(([BotWords.schedule(task)] + (task.status == "enabled" ? [L("next ", "下次：") + BotWords.next(task.nextRunAt, now)] : []) + (task.delivery == "new_side_chat" ? [L("in a chat of its own", "新对话")] : []) + (task.notifyFeishuChatId != nil ? [L("also to Feishu", "同时发到飞书")] : [])).joined(separator: " · ")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted))
          if let last = task.lastError ?? task.lastSummary, !last.isEmpty {
            HStack(alignment: .top, spacing: 6) { Image(nsImage: Icon.image(failed ? "circle-alert" : "check", 13)).padding(.top, 1); Text(BotText.plain(last)).lineLimit(3).textSelection(.enabled) }.font(.ui(size: 12)).foregroundStyle(Color(failed ? Theme.red : Theme.muted))
          }
        }
        Spacer(minLength: 0)
        HStack(spacing: 2) {
          PlainIcon(icon: "play", name: L("Run Now", "立即执行") + " " + BotText.taskLabel(task.name)) { room.act("run", "task.run", ["taskId": .string(task.id)], notice: L("Started.", "已开始执行。")) }
          if !over { PlainIcon(icon: paused ? "rotate-cw" : "pause", name: (paused ? L("Resume", "恢复") : L("Pause", "暂停")) + " " + BotText.taskLabel(task.name)) { room.act("pause", paused ? "task.resume" : "task.pause", ["taskId": .string(task.id)]) } }
          PlainIcon(icon: "pencil", name: L("Edit", "编辑") + " " + BotText.taskLabel(task.name)) { edit(TaskDraft(task), task) }
          PlainIcon(icon: "trash-2", name: L("Delete", "删除") + " " + BotText.taskLabel(task.name)) {
            room.app.confirm(L("Delete “\(BotText.taskLabel(task.name))”?", "删除「\(BotText.taskLabel(task.name))」？"), L("It will not run again. What it wrote stays.", "以后不再执行，已有的结果会保留。"), L("Delete", "删除"), in: controller?.window) { room.act("delete", "task.delete", ["taskId": .string(task.id)]) }
          }
        }.disabled(room.busy != nil)
      }.padding(.vertical, 4).background { if room.task == task.id { RoundedRectangle(cornerRadius: 8).fill(Color(Theme.accentSoft)).padding(.horizontal, -8) } }
    }
  }
}

struct TaskDraft: Equatable {
  enum Often: Hashable { case minutes, hours, days, weeks, other }
  var name = "", prompt = "", kind = "cron", delivery = "primary_thread", rule = "", chat = ""
  var notify = true
  var often = Often.days
  var every = 1
  var time = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date())!
  var days: Set<String> = ["MO"]
  var at = Date().addingTimeInterval(3600)

  static var presets: [TaskDraft] { [
    .init(name: L("Morning brief", "每日晨报"), prompt: L("Summarize what matters today: open work, deadlines and what I should do first.", "汇总今天的重点：未完成的工作、截止时间，以及我应该先做什么。"), rule: "FREQ=DAILY;BYHOUR=8;BYMINUTE=0"),
    .init(name: L("Hourly check", "每小时巡检"), prompt: L("Check whether anything needs me: failed work, waiting questions, new replies. Say nothing when all is well.", "检查是否有需要我处理的事：失败的任务、等待回答的问题、新的回复。一切正常就不用说。"), rule: "FREQ=HOURLY;INTERVAL=1"),
    .init(name: L("Remind me in an hour", "一小时后提醒我"), prompt: "", kind: "one_shot"),
  ] }

  init() {}
  init(name: String, prompt: String, kind: String = "cron", rule: String = "") { self.name = name; self.prompt = prompt; self.kind = kind; read(rule) }
  init(_ task: BotTask) {
    name = task.name; prompt = task.prompt; kind = task.kind; delivery = task.delivery; notify = task.notifyApp; chat = task.notifyFeishuChatId ?? ""
    if let stamp = task.runAt { at = Date(timeIntervalSince1970: Double(stamp) / 1000) }
    read(task.rrule ?? "")
  }
  private mutating func read(_ rule: String) {
    self.rule = rule
    func clock(_ hour: Int?, _ minute: Int) -> Date? { hour.flatMap { Calendar.current.date(bySettingHour: $0, minute: minute, second: 0, of: Date()) } }
    switch BotSchedule(rule) {
    case .minutely(let n): often = .minutes; every = n
    case .hourly(let n): often = .hours; every = n
    case .daily(let n, let hour?, let minute): often = .days; every = n; time = clock(hour, minute)!
    case .weekly(let n, let on, let hour?, let minute) where !on.isEmpty: often = .weeks; every = n; days = Set(on); time = clock(hour, minute)!
    default: if !rule.isEmpty { often = .other }
    }
  }
  var schedule: String {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: time), hour = parts.hour ?? 8, minute = parts.minute ?? 0
    switch often {
    case .minutes: return BotSchedule.minutely(every: every).rule
    case .hours: return BotSchedule.hourly(every: every).rule
    case .days: return BotSchedule.daily(every: every, hour: hour, minute: minute).rule
    case .weeks: return BotSchedule.weekly(every: every, days: BotSchedule.days.filter(days.contains), hour: hour, minute: minute).rule
    case .other: return rule.trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }
}

private struct TaskForm: View {
  let room: BotRoom
  let bot: Bot
  let task: BotTask?
  @State var draft: TaskDraft
  let close: () -> Void
  @State private var busy = false
  @State private var error: String?

  var body: some View {
    let once = draft.kind == "one_shot", past = once && draft.at < Date()
    FormSheet(title: task == nil ? L("New Task", "新建任务") : L("Edit Task", "编辑任务"), action: task == nil ? L("Create", "创建") : L("Save", "保存"), icon: "check", busy: busy,
      ready: !draft.name.trimmingCharacters(in: .whitespaces).isEmpty && !draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !past && (once || !draft.schedule.isEmpty && (draft.often != .weeks || !draft.days.isEmpty)), cancel: close, go: go) {
      if task == nil { HStack(spacing: 8) { ForEach(TaskDraft.presets, id: \.name) { preset in Button(preset.name) { draft = preset }.buttonStyle(PillStyle(small: true)) } } }
      FormField(L("Name", "名称")) { Field(name: L("Name", "名称"), text: $draft.name, limit: 80) }
      FormField(L("What to do", "要做什么")) { LongField(name: L("What to do", "要做什么"), text: $draft.prompt, height: 90) }
      Segments(value: Binding { once } set: { draft.kind = $0 ? "one_shot" : task.map { $0.kind == "one_shot" ? "cron" : $0.kind } ?? "cron" }, options: [(false, L("Again and Again", "重复执行")), (true, L("Once", "只执行一次"))])
      if once {
        HStack(spacing: 10) {
          DatePicker(L("When", "时间"), selection: $draft.at, displayedComponents: [.date, .hourAndMinute]).labelsHidden()
          ForEach([(L("15 min", "15 分钟后"), 900.0), (L("1 hour", "1 小时后"), 3600), (L("3 hours", "3 小时后"), 10800)], id: \.1) { name, wait in Button(name) { draft.at = Date().addingTimeInterval(wait) }.buttonStyle(PillStyle(small: true)) }
          Button(L("Tomorrow 9:00", "明天 9:00")) { draft.at = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date().addingTimeInterval(86400))! }.buttonStyle(PillStyle(small: true))
        }
        if past { FormError(text: L("This time is over.", "这个时间已经过去了。")) }
      } else { rhythm }
      HStack(alignment: .top, spacing: 16) {
        FormField(L("Answer in", "结果放在")) { Choice(value: $draft.delivery, options: [("primary_thread", L("The main chat", "主对话")), ("new_side_chat", L("A chat of its own", "单独的新对话"))], name: L("Answer in", "结果放在")) }
        if bot.feishu.enabled {
          FormField(L("Also send to Feishu", "同时发到飞书")) { Choice(value: $draft.chat, options: [("", L("No", "不发送"))] + chats, name: L("Also send to Feishu", "同时发到飞书")) }
        }
      }
      Check(name: L("Notify me when it has something", "有结果时提醒我"), on: $draft.notify)
      FormError(text: error)
    } extra: {}
  }
  private var chats: [(String, String)] {
    var seen = Set<String>(), found: [(String, String)] = []
    for thread in bot.threads { if let id = thread.feishuChatId, seen.insert(id).inserted { found.append((id, thread.chatName ?? thread.lastSenderName ?? thread.title)) } }
    if !draft.chat.isEmpty, !seen.contains(draft.chat) { found.append((draft.chat, draft.chat)) }
    return found
  }
  @ViewBuilder private var rhythm: some View {
    HStack(spacing: 12) {
      Choice(value: $draft.often, options: [(.minutes, L("Minutes", "按分钟")), (.hours, L("Hours", "按小时")), (.days, L("Days", "按天")), (.weeks, L("Weeks", "按周")), (.other, "RRULE")], width: 130, name: L("Repeat by", "重复方式"))
      if draft.often == .other { Field(name: "RRULE", text: $draft.rule, prompt: "FREQ=MONTHLY;BYMONTHDAY=1;BYHOUR=9", mono: true, limit: 400) }
      else {
        Stepper(value: $draft.every, in: 1...59) { Text(unit).font(.ui(size: 13)) }
        Spacer()
        if draft.often == .days || draft.often == .weeks { DatePicker(L("Time", "时间"), selection: $draft.time, displayedComponents: .hourAndMinute).labelsHidden() }
      }
    }
    if draft.often == .weeks {
      HStack(spacing: 6) {
        ForEach(BotSchedule.days, id: \.self) { day in
          let on = draft.days.contains(day)
          Button(BotWords.day(day)) { if on { draft.days.remove(day) } else { draft.days.insert(day) } }.buttonStyle(PillStyle(prominent: on, small: true)).accessibilityAddTraits(on ? .isSelected : [])
        }
      }
    }
  }
  private var unit: String {
    let n = draft.every
    return switch draft.often {
    case .minutes: n == 1 ? L("Every minute", "每分钟") : L("Every \(n) minutes", "每 \(n) 分钟")
    case .hours: n == 1 ? L("Every hour", "每小时") : L("Every \(n) hours", "每 \(n) 小时")
    case .weeks: n == 1 ? L("Every week", "每周") : L("Every \(n) weeks", "每 \(n) 周")
    default: n == 1 ? L("Every day", "每天") : L("Every \(n) days", "每 \(n) 天")
    }
  }
  private func go() {
    busy = true; error = nil
    let once = draft.kind == "one_shot"
    var input: [String: JSON] = ["name": .string(draft.name.trimmingCharacters(in: .whitespaces)), "prompt": .string(draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines)), "kind": .string(draft.kind), "delivery": .string(draft.delivery), "notifyApp": .bool(draft.notify),
      "rrule": once ? .null : .string(draft.schedule), "runAt": once ? .int(Int64(draft.at.timeIntervalSince1970 * 1000)) : .null, "notifyFeishuChatId": draft.chat.isEmpty ? .null : .string(draft.chat)]
    // A task that ran its one time runs again when it gets a new one.
    if let task, task.status == "completed", TaskDraft(task).at != draft.at || !once { input["status"] = "enabled" }
    Task {
      do {
        try await room.app.bots.act(task == nil ? "task.create" : "task.update", bot.id, ["taskId": task.map { .string($0.id) }, "input": .object(input)])
        close()
      } catch { self.error = describe(error); busy = false }
    }
  }
}
