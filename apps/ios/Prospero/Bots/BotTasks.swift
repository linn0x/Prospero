import ProsperoKit
import SwiftUI

/// What an assistant does by itself, at a time or again and again: the list, one task's actions, and the form.
struct BotTasksPage: View {
  var desk: BotDesk
  var bot: Bot
  @Binding var route: Route
  var back: () -> Void
  @State private var busy = false
  @State private var removing: BotTask?

  enum Route: Hashable {
    case list
    case action(String)
    /// A new task for nil.
    case editor(String?)
  }
  struct Template { var name, prompt, kind: String; var rule: String?; var after: Int64? }
  static let templates = [
    Template(name: "每日早报 08:00", prompt: "结合我的长期记忆和近期项目，生成今日核心待办与重点提示简报。", kind: "cron", rule: "FREQ=DAILY;BYHOUR=8;BYMINUTE=0"),
    Template(name: "每小时巡检", prompt: "检查当前是否有需要跟进或预警的事项，如有重要发现主动向我汇报。", kind: "heartbeat", rule: "FREQ=HOURLY;INTERVAL=1"),
    Template(name: "1 小时后提醒我", prompt: "到了约定的时间，请主动提醒我确认当前推进事项的进展。", kind: "one_shot", after: 3_600_000),
  ]
  static let fallback = "FREQ=DAILY;BYHOUR=8;BYMINUTE=0"

  var body: some View {
    ScrollView {
      Group {
        switch route {
        case .list: list
        case .action(let id): action(bot.tasks.first { $0.id == id })
        case .editor(let id): BotTaskForm(desk: desk, bot: bot, task: id.flatMap { id in bot.tasks.first { $0.id == id } }) { route = .list }.id(route)
        }
      }
      .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 24)
      .frame(maxWidth: 760).frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.interactively)
    .alert("删除任务", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { task in
      Button("取消", role: .cancel) {}
      Button("删除", role: .destructive) { work { try await desk.send("task.delete", ["taskId": .string(task.id)]); route = .list } }
    } message: { Text("确定删除「\($0.name)」吗？") }
  }

  private func work(_ job: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    Task { do { try await job() } catch { desk.model.say(Words.error(error)) }; busy = false }
  }

  private var list: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        BotBack(title: "资料", action: back)
        Spacer()
        Button { route = .editor(nil) } label: { BotPrimaryLabel(text: "+ 新建任务") }.buttonStyle(PressFade(to: 0.72))
      }
      if bot.tasks.isEmpty {
        VStack(spacing: 6) {
          Text("暂无后台任务").botEmptyTitle()
          Text("可直接选用模板，或在对话里用自然语言定时。").botEmptySub()
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { presets }
            Flow(spacing: 8) { presets }
          }.padding(.top, 4)
        }.botEmptyCard()
      }
      ForEach(bot.tasks) { task in
        Button { route = .action(task.id) } label: {
          VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
              Text(BotText.taskLabel(task.name)).font(.system(size: 15.5, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
              Text(task.status == "enabled" ? "运行中" : task.status == "paused" ? "已暂停" : "已完成").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(BotTheme.accent)
            }
            Text(BotWords.schedule(task) + (task.status == "enabled" && task.nextRunAt != nil ? " · 下次: " + BotWords.next(task.nextRunAt) : "")).botMeta().lineLimit(1)
            if let error = task.lastError, !error.isEmpty { Text("上次异常：" + BotText.plain(error)).font(.system(size: 13.5)).lineSpacing(2).foregroundStyle(Theme.danger).lineLimit(2).multilineTextAlignment(.leading) }
            else if let summary = task.lastSummary, !summary.isEmpty { Text(BotText.plain(summary)).font(.system(size: 13.5)).lineSpacing(2).foregroundStyle(Theme.textDim).lineLimit(2).multilineTextAlignment(.leading) }
          }.botCard()
        }.buttonStyle(PressFade(to: 0.72))
      }
    }
  }

  private var presets: some View { ForEach(Self.templates, id: \.name) { template in BotPreset(title: template.name) { create(template) }.disabled(busy) } }

  /// A template is taken as it is; the hour of a reminder counts from now.
  private func create(_ template: Template) {
    let runAt: JSON = template.after.map { .int(Int64(Date().timeIntervalSince1970 * 1000) + $0) } ?? .null
    work {
      try await desk.send("task.create", ["input": ["name": .string(template.name), "prompt": .string(template.prompt), "kind": .string(template.kind), "rrule": template.rule.map(JSON.string) ?? .null,
                                                     "runAt": runAt, "delivery": "primary_thread", "notifyApp": true, "notifyFeishuChatId": .null]])
      desk.model.say("已创建后台任务「\(template.name)」")
    }
  }

  @ViewBuilder private func action(_ task: BotTask?) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      BotBack(title: "返回任务列表") { route = .list }
      if let task {
        BotAction(label: "立即运行", detail: "马上触发一次并推送结果", symbol: "play.fill") {
          route = .list
          work { try await desk.send("task.run", ["taskId": .string(task.id)]); desk.model.say("已触发执行") }
        }
        BotAction(label: "编辑任务", detail: BotWords.schedule(task), symbol: "pencil") { route = .editor(task.id) }
        if task.status != "completed" {
          let on = task.status == "enabled"
          BotAction(label: on ? "暂停任务" : "恢复任务", detail: on ? "暂停自动调度" : "恢复自动调度", symbol: "clock.fill") {
            work { try await desk.send(on ? "task.pause" : "task.resume", ["taskId": .string(task.id)]); route = .list }
          }
        }
        BotAction(label: "删除任务", symbol: "trash", destructive: true) { removing = task }
      } else {
        Text("该任务已不存在或已在其他端移除。").botEmptySub().botEmptyCard().padding(.top, 10)
      }
    }
  }
}

/// The form of one task.
private struct BotTaskForm: View {
  var desk: BotDesk
  var bot: Bot
  var task: BotTask?
  var done: () -> Void
  @State private var name = ""
  @State private var prompt = ""
  @State private var kind = "cron"
  @State private var rule = BotTasksPage.fallback
  @State private var delay = "1h"
  @State private var delivery = "primary_thread"
  @State private var chat = ""
  /// A reminder that is edited keeps its time until another is chosen.
  @State private var delayChosen = true
  @State private var notify = true
  @State private var busy = false

  private static let kinds = [("cron", "定时周期"), ("heartbeat", "心跳巡检"), ("one_shot", "一次性提醒")]
  private static let delays = [("15m", "15 分钟后"), ("1h", "1 小时后"), ("3h", "3 小时后"), ("tomorrow_9am", "明天 09:00")]
  private static let rules = [("每天 08:00", "FREQ=DAILY;BYHOUR=8;BYMINUTE=0"), ("每小时", "FREQ=HOURLY;INTERVAL=1"), ("每周一 09:00", "FREQ=WEEKLY;BYDAY=MO;BYHOUR=9;BYMINUTE=0")]
  private static let deliveries = [("primary_thread", "结果写入主对话"), ("new_side_chat", "新建分支话题")]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      BotBack(title: "返回任务列表", action: done)
      if task == nil {
        BotChipRow {
          ForEach(BotTasksPage.templates, id: \.name) { template in
            BotPreset(title: template.name) { name = template.name; prompt = template.prompt; kind = template.kind; if let rule = template.rule { self.rule = rule } }
          }
        }
      }
      BotField(hint: "任务名称，例如：每日早报", text: $name)
      BotTextBox(hint: "指令内容：到点后让 Bot 做什么…", text: $prompt, minHeight: 72)
      HStack(spacing: 8) { ForEach(Self.kinds, id: \.0) { id, title in BotChip(title, on: kind == id) { kind = id } } }
      if kind == "one_shot" {
        VStack(alignment: .leading, spacing: 6) {
          if let task, !delayChosen {
            Text("保持原定提醒时间（点击下方选项可重新设定相对时间）：" + BotWords.schedule(kind: "one_shot", rule: nil, runAt: task.runAt)).botMeta()
          }
          BotChipRow { ForEach(Self.delays, id: \.0) { id, title in BotChip(title, on: delayChosen && delay == id) { delay = id; delayChosen = true } } }
        }
      } else {
        VStack(alignment: .leading, spacing: 8) {
          BotChipRow { ForEach(Self.rules, id: \.1) { title, value in BotChip(title, on: rule == value) { rule = value } } }
          BotField(hint: BotTasksPage.fallback, text: $rule).autocorrectionDisabled().textInputAutocapitalization(.characters)
        }
      }
      HStack(spacing: 8) { ForEach(Self.deliveries, id: \.0) { id, title in BotChip(title, on: delivery == id) { delivery = id } } }
      BotSwitchRow(title: "完成后在 App 红点提醒", isOn: $notify)
      if bot.feishu.enabled { BotField(hint: "可选：同步推送到飞书群聊 ID", text: $chat).autocorrectionDisabled().textInputAutocapitalization(.never) }
      Button(action: save) { BotPrimaryLabel(text: busy ? "保存中…" : task == nil ? "确认创建" : "保存修改", wide: true) }.buttonStyle(PressFade(to: 0.72)).disabled(busy)
    }
    .onAppear {
      guard let task else { return }
      name = task.name; prompt = task.prompt; kind = task.kind; rule = task.rrule ?? BotTasksPage.fallback
      delivery = task.delivery; notify = task.notifyApp; chat = task.notifyFeishuChatId ?? ""; delayChosen = false
    }
  }

  private func runAt() -> Int64 {
    if let task, task.kind == "one_shot", let kept = task.runAt, !delayChosen { return kept }
    let now = Date()
    let date: Date = switch delay {
    case "15m": now.addingTimeInterval(900)
    case "3h": now.addingTimeInterval(10_800)
    case "tomorrow_9am": Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now) ?? now.addingTimeInterval(86_400)
    default: now.addingTimeInterval(3600)
    }
    return Int64(date.timeIntervalSince1970 * 1000)
  }

  private func save() {
    guard !busy else { return }
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines), words = prompt.trimmingCharacters(in: .whitespacesAndNewlines), once = kind == "one_shot"
    guard !title.isEmpty, !words.isEmpty else { return desk.model.say("请填写任务名称和执行指令") }
    let pattern = rule.trimmingCharacters(in: .whitespacesAndNewlines), group = chat.trimmingCharacters(in: .whitespaces)
    let input: [String: JSON] = [
      "name": .string(title), "prompt": .string(words), "kind": .string(kind), "rrule": once ? .null : .string(pattern.isEmpty ? BotTasksPage.fallback : pattern),
      "runAt": once ? .int(runAt()) : .null, "delivery": .string(delivery), "notifyApp": .bool(notify), "notifyFeishuChatId": group.isEmpty ? .null : .string(group),
    ]
    busy = true
    Task {
      do {
        if let task { try await desk.send("task.update", ["taskId": .string(task.id), "input": .object(input)]); desk.model.say("已更新后台任务") }
        else { try await desk.send("task.create", ["input": .object(input)]); desk.model.say("已创建后台任务「\(title)」") }
        done()
      } catch { desk.model.say(Words.error(error)) }
      busy = false
    }
  }
}
