import ProsperoKit
import SwiftUI

/// A task as it is written in the form.
struct BotTaskDraft: Equatable {
  enum Often: Hashable { case minutes, hours, days, weeks, other }
  var name = "", prompt = "", kind = "cron", delivery = "primary_thread", rule = "", chat = ""
  var notify = true
  var often = Often.days
  var every = 1
  var time = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date())!
  var days: Set<String> = ["MO"]
  var at = Date().addingTimeInterval(3600)

  static var templates: [BotTaskDraft] { [
    .init(name: "每日早报 08:00", prompt: "结合我的长期记忆和近期项目，生成今日核心待办与重点提示简报。", rule: "FREQ=DAILY;BYHOUR=8;BYMINUTE=0"),
    .init(name: "每小时巡检", prompt: "检查当前是否有需要跟进或预警的事项，如有重要发现主动向我汇报。", kind: "heartbeat", rule: "FREQ=HOURLY;INTERVAL=1"),
    .init(name: "1 小时后提醒我", prompt: "到了约定的时间，请主动提醒我确认当前推进事项的进展。", kind: "one_shot"),
  ] }
  static let rules = [("每天 08:00", "FREQ=DAILY;BYHOUR=8;BYMINUTE=0"), ("每小时", "FREQ=HOURLY;INTERVAL=1"), ("每周一 09:00", "FREQ=WEEKLY;BYDAY=MO;BYHOUR=9;BYMINUTE=0")]

  init() {}
  init(name: String, prompt: String, kind: String = "cron", rule: String = "") { self.name = name; self.prompt = prompt; self.kind = kind; read(rule) }
  init(_ task: BotTask) {
    name = task.name; prompt = task.prompt; kind = task.kind; delivery = task.delivery; notify = task.notifyApp; chat = task.notifyFeishuChatId ?? ""
    if let stamp = task.runAt { at = Date(timeIntervalSince1970: Double(stamp) / 1000) }
    read(task.rrule ?? "")
  }
  mutating func read(_ rule: String) {
    self.rule = rule
    func clock(_ hour: Int, _ minute: Int) -> Date { Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? time }
    switch BotSchedule(rule) {
    case .minutely(let n): often = .minutes; every = n
    case .hourly(let n): often = .hours; every = n
    case .daily(let n, let hour?, let minute): often = .days; every = n; time = clock(hour, minute)
    case .weekly(let n, let on, let hour?, let minute) where !on.isEmpty: often = .weeks; every = n; days = Set(on); time = clock(hour, minute)
    default: if !rule.isEmpty { often = .other }
    }
  }
  var isOnce: Bool { kind == "one_shot" }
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
  var isReady: Bool {
    guard !name.trimmingCharacters(in: .whitespaces).isEmpty, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    return isOnce ? at > Date() : !schedule.isEmpty && (often != .weeks || !days.isEmpty)
  }
  var json: [String: JSON] {
    ["name": .string(name.trimmingCharacters(in: .whitespaces)), "prompt": .string(prompt.trimmingCharacters(in: .whitespacesAndNewlines)), "kind": .string(kind), "delivery": .string(delivery), "notifyApp": .bool(notify),
     "rrule": isOnce ? .null : .string(schedule), "runAt": isOnce ? .int(Int64(at.timeIntervalSince1970 * 1000)) : .null, "notifyFeishuChatId": chat.isEmpty ? .null : .string(chat)]
  }
}

/// What an assistant does by itself, at a time or again and again.
struct BotTasksPage: View {
  var desk: BotDesk
  var bot: Bot
  @State private var editing: Edit?
  @State private var removing: BotTask?

  struct Edit: Identifiable { var id = UUID(); var task: BotTask?; var draft = BotTaskDraft() }

  var body: some View {
    List {
      if bot.tasks.isEmpty {
        ContentUnavailableView { Label("暂无后台任务", systemImage: "calendar.badge.clock") } description: { Text("可直接选用模板，或在对话里用自然语言定时。") } actions: {
          ForEach(BotTaskDraft.templates, id: \.name) { template in Button(template.name) { create(template) } }
        }.listRowBackground(Color.clear)
      }
      ForEach(bot.tasks) { row($0) }
    }
    .navigationTitle("定时安排")
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Menu("新建", systemImage: "plus") {
          Button("新建任务", systemImage: "square.and.pencil") { editing = Edit() }
          Section("模板") { ForEach(BotTaskDraft.templates, id: \.name) { template in Button(template.name) { create(template) } } }
        }.disabled(desk.busy)
      }
    }
    .sheet(item: $editing) { BotTaskEditor(desk: desk, bot: bot, task: $0.task, draft: $0.draft) }
    .confirmationDialog("确定删除「\(removing.map { BotText.taskLabel($0.name) } ?? "")」吗？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
      Button("删除任务", role: .destructive) { if let removing { desk.act("task.delete", ["taskId": .string(removing.id)]) } }
    }
  }

  /// A template is taken as it is; the hour of a reminder counts from now.
  private func create(_ template: BotTaskDraft) {
    var draft = template
    draft.at = Date().addingTimeInterval(3600)
    desk.act("task.create", ["input": .object(draft.json)])
  }

  private func row(_ task: BotTask) -> some View {
    let paused = task.status == "paused", over = task.status == "completed"
    let about = [BotWords.schedule(task)] + (task.status == "enabled" ? ["下次: " + BotWords.next(task.nextRunAt)] : [paused ? "已暂停" : "已完成"]) + (task.delivery == "new_side_chat" ? ["新对话"] : [])
    return Button { editing = Edit(task: task, draft: BotTaskDraft(task)) } label: {
      VStack(alignment: .leading, spacing: 3) {
        Text(BotText.taskLabel(task.name)).foregroundStyle(over || paused ? .secondary : .primary).lineLimit(1)
        Text(about.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        if let error = task.lastError, !error.isEmpty { Text("上次异常：" + BotText.plain(error)).font(.footnote).foregroundStyle(.red).lineLimit(2) }
      }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .swipeActions(edge: .leading) { Button("立即运行", systemImage: "play") { desk.act("task.run", ["taskId": .string(task.id)]) }.tint(.green) }
    .swipeActions(edge: .trailing) {
      Button("删除", systemImage: "trash") { removing = task }.tint(.red)
      if !over { Button(paused ? "恢复" : "暂停", systemImage: paused ? "play.circle" : "pause.circle") { desk.act(paused ? "task.resume" : "task.pause", ["taskId": .string(task.id)]) }.tint(.orange) }
    }
  }
}

struct BotTaskEditor: View {
  var desk: BotDesk
  var bot: Bot
  var task: BotTask?
  @State var draft: BotTaskDraft
  @State private var busy = false
  @State private var problem: String?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("任务名称，例如：每日早报", text: $draft.name)
          TextField("指令内容：到点后让 Bot 做什么…", text: $draft.prompt, axis: .vertical).lineLimit(3...8)
        }
        Section {
          Picker("类型", selection: $draft.kind) { Text("定时周期").tag("cron"); Text("心跳巡检").tag("heartbeat"); Text("一次性提醒").tag("one_shot") }.pickerStyle(.segmented)
          if draft.isOnce { once } else { rhythm }
        } footer: { if draft.isOnce, draft.at <= Date() { Text("这个时间已经过去了。").foregroundStyle(.red) } }
        Section {
          Picker("结果", selection: $draft.delivery) { Text("结果写入主对话").tag("primary_thread"); Text("新建分支话题").tag("new_side_chat") }
          Toggle("完成后在 App 红点提醒", isOn: $draft.notify)
          if bot.feishu.enabled || !draft.chat.isEmpty {
            Picker("同步推送到飞书", selection: $draft.chat) { Text("不发送").tag(""); ForEach(chats, id: \.0) { Text($0.1).tag($0.0) } }
          }
        } footer: { if let problem { Text(problem).foregroundStyle(.red) } }
      }
      .navigationTitle(task == nil ? "新建后台任务" : "编辑后台任务").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button(task == nil ? "创建" : "保存", action: save).disabled(busy || !draft.isReady) }
      }
    }
  }

  @ViewBuilder private var once: some View {
    DatePicker("时间", selection: $draft.at, in: Date()...)
    Menu("快捷时间") {
      Button("15 分钟后") { draft.at = Date().addingTimeInterval(900) }
      Button("1 小时后") { draft.at = Date().addingTimeInterval(3600) }
      Button("3 小时后") { draft.at = Date().addingTimeInterval(10800) }
      Button("明天 09:00") { draft.at = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date().addingTimeInterval(86400)) ?? draft.at }
    }
  }
  @ViewBuilder private var rhythm: some View {
    Picker("重复", selection: $draft.often) {
      Text("按分钟").tag(BotTaskDraft.Often.minutes); Text("按小时").tag(BotTaskDraft.Often.hours); Text("按天").tag(BotTaskDraft.Often.days); Text("按周").tag(BotTaskDraft.Often.weeks); Text("RRULE").tag(BotTaskDraft.Often.other)
    }
    if draft.often == .other {
      TextField("FREQ=MONTHLY;BYMONTHDAY=1;BYHOUR=9", text: $draft.rule).font(.footnote.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.characters)
    } else {
      Stepper(unit, value: $draft.every, in: 1...59)
      if draft.often == .days || draft.often == .weeks { DatePicker("时间", selection: $draft.time, displayedComponents: .hourAndMinute) }
    }
    if draft.often == .weeks {
      HStack(spacing: 6) {
        ForEach(BotSchedule.days, id: \.self) { day in
          let on = draft.days.contains(day)
          Button(BotWords.day(day)) { if on { draft.days.remove(day) } else { draft.days.insert(day) } }
            .buttonStyle(.bordered).tint(on ? Color.accent : Color.secondary).accessibilityLabel("周" + BotWords.day(day)).accessibilityAddTraits(on ? .isSelected : [])
        }
      }.controlSize(.small)
    }
    Menu("常用周期") { ForEach(BotTaskDraft.rules, id: \.1) { name, rule in Button(name) { draft.read(rule) } } }
  }
  private var unit: String {
    let n = draft.every
    return switch draft.often {
    case .minutes: n == 1 ? "每分钟" : "每 \(n) 分钟"
    case .hours: n == 1 ? "每小时" : "每 \(n) 小时"
    case .weeks: n == 1 ? "每周" : "每 \(n) 周"
    default: n == 1 ? "每天" : "每 \(n) 天"
    }
  }
  /// The Feishu chats it has been in, and the one the task already names.
  private var chats: [(String, String)] {
    var seen = Set<String>(), found: [(String, String)] = []
    for thread in bot.threads { if let id = thread.feishuChatId, seen.insert(id).inserted { found.append((id, thread.chatName ?? thread.lastSenderName ?? thread.title)) } }
    if !draft.chat.isEmpty, !seen.contains(draft.chat) { found.append((draft.chat, draft.chat)) }
    return found
  }

  private func save() {
    busy = true; problem = nil
    var input = draft.json
    // A task that ran its one time runs again when it gets a new one.
    if let task, task.status == "completed", BotTaskDraft(task).at != draft.at || !draft.isOnce { input["status"] = "enabled" }
    Task {
      do {
        try await desk.send(task == nil ? "task.create" : "task.update", ["taskId": task.map { .string($0.id) }, "input": .object(input)])
        Haptics.success()
        dismiss()
      } catch { problem = Words.error(error); busy = false }
    }
  }
}
