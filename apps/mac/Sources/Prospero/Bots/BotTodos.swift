import ProsperoKit
import SwiftUI

/// What the reminders of the master Bot ask for, and what became of it.
@MainActor @Observable
final class BotTodos {
  enum Group: Hashable, CaseIterable { case mine, waiting, unclear, done }
  @ObservationIgnored private let app: AppModel
  private(set) var rows: [Reminder] = []
  private(set) var loaded = false
  private(set) var failed = false
  private(set) var options: [Destination]?
  var closed: Set<Group> = [.unclear, .done]
  /// The form that is open, and what was typed in it.
  var form: Form?
  var problem: (item: String, text: String)?
  @ObservationIgnored private var known: [String: [Reminder]] = [:]
  struct Form: Equatable { var item: String; var target: Destination?; var mode: String; var words: [String: String] = [:] }

  init(_ app: AppModel) { self.app = app }

  /// Each thread is read once: what the scheduler wrote does not change.
  func read(_ bot: Bot) async {
    guard let client = app.store.client else { return }
    let threads = bot.reminderThreads, ids = Set(threads.map(\.sessionId)), before = known.count
    known = known.filter { ids.contains($0.key) }
    var bad = false, new = known.count != before
    for thread in threads where known[thread.sessionId] == nil {
      do { known[thread.sessionId] = try await Self.items(thread, client); new = true } catch { bad = true }
    }
    if new { rows = Reminder.merge(known.values.flatMap { $0 }) }
    if failed != bad { failed = bad }
    if !loaded { loaded = true }
    let file = app.home.appendingPathComponent("desktop/reminder-projects.json"), projects = app.projects
    let next = try? await Task.detached { try (try? Destination.all(file: file, projects: projects)) ?? Destination.all(file: file.appendingPathExtension("none"), projects: projects) }.value
    let allowed = next?.filter { $0.workspace.isEmpty || bot.allowCrossWorkspace }
    if allowed != options { options = allowed }
  }
  private static func items(_ thread: BotThread, _ client: DaemonClient) async throws -> [Reminder] {
    // Follow-up messages push the scheduler's original instruction off the last page.
    let page: TimelinePage = try await client.get("/v1/sessions/\(thread.sessionId)/timeline", ["after": "0", "limit": "12"])
    guard let first = page.items.first(where: { if case .message(user: true, _, _) = $0.body { true } else { false } }) else { throw URLError(.cannotParseResponse) }
    var text = first.preview
    if first.isCut {
      text = ""
      var part: Int? = 0
      while let next = part {
        let chunk = try await client.text(thread.sessionId, first.id, part: next, generation: first.generation)
        guard chunk.totalBytes <= Reminder.longest, next < 64 else { throw URLError(.dataLengthExceedsMaximum) }
        text += chunk.text
        part = chunk.nextPart
      }
    }
    return Reminder.parse(text, title: thread.title, session: thread.sessionId, createdAt: thread.createdAt)
  }

  func group(_ item: Reminder) -> Group {
    let values = app.preferences.values
    return values.doneTodos.contains(item.id) ? .done : values.claimedTodos.contains(item.id) ? .mine : item.kind == .waiting ? .waiting : item.kind == .unclear ? .unclear : .mine
  }
  var mine: Int { rows.count { group($0) == .mine } }
  func job(_ item: Reminder) -> BotJob? { app.bots.work?.jobs.last { $0.dispatch?.item == item.id } }
  func toggle(_ item: Reminder) { if app.preferences.values.doneTodos.remove(item.id) == nil { app.preferences.values.doneTodos.insert(item.id) } }
  func claim(_ item: Reminder) { if app.preferences.values.claimedTodos.remove(item.id) == nil { app.preferences.values.claimedTodos.insert(item.id) } }
  func open(_ item: Reminder) { DispatchQueue.main.async { self.form = Form(item: item.id, mode: Destination.mode(for: item.text)) } }
}

struct BotTodoList: View {
  let room: BotRoom
  let bot: Bot
  let controller: WindowController?
  @State private var query = ""
  private var todos: BotTodos { room.todos }

  var body: some View {
    let words = query.trimmingCharacters(in: .whitespaces), rows = todos.rows.filter { words.isEmpty || $0.text.localizedCaseInsensitiveContains(words) }
    VStack(spacing: 8) {
      if todos.rows.count > 8 || !query.isEmpty { Field(name: L("Search to-dos", "搜索待办"), text: $query, prompt: L("Search", "搜索"), clears: true).padding(.horizontal, 10) }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 2) {
          if todos.failed { Notice(kind: .warning, text: L("Some reminders could not be read. Trying again…", "部分提醒读取失败，正在重试…")).padding(.bottom, 6) }
          if let problem = room.app.bots.workProblem { Notice(kind: .warning, text: L("Could not refresh assignments. ", "交办进度刷新失败。") + problem).padding(.bottom, 6) }
          ForEach(BotTodos.Group.allCases, id: \.self) { group in
            let items = rows.filter { todos.group($0) == group }, open = !words.isEmpty || !todos.closed.contains(group)
            if !items.isEmpty {
              Button { if todos.closed.remove(group) == nil { todos.closed.insert(group) } } label: {
                HStack(spacing: 6) {
                  Image(nsImage: Icon.image(open ? "chevron-down" : "chevron-right", 13))
                  Text(name(group)).font(.ui(size: 12, weight: .medium))
                  Text(String(items.count)).font(.ui(size: 12))
                  Spacer()
                }.foregroundStyle(Color(Theme.muted)).padding(.horizontal, 6).frame(height: 28).contentShape(Rectangle())
              }.buttonStyle(.plain).disabled(!words.isEmpty).accessibilityLabel("\(name(group)) \(items.count)")
              if open { ForEach(items) { TodoRow(room: room, item: $0, group: group, controller: controller) } }
            }
          }
          if rows.isEmpty { Text(!todos.loaded ? L("Reading the reminders…", "正在读取提醒…") : todos.rows.isEmpty ? L("No to-dos yet", "还没有待办") : L("No matching to-dos", "没有匹配的待办")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).frame(maxWidth: .infinity).padding(.top, 24) }
          if !todos.rows.isEmpty { Text(L("From reminders, sorted out on this Mac", "来自提醒，在本机整理")).font(.ui(size: 11)).foregroundStyle(Color(Theme.muted)).padding(.horizontal, 6).padding(.top, 10) }
        }.padding(.horizontal, 8).padding(.bottom, 12)
      }
    }
  }
  private func name(_ group: BotTodos.Group) -> String {
    switch group { case .mine: L("My actions", "待我处理"); case .waiting: L("Waiting for others", "等反馈"); case .unclear: L("Unassigned", "归属待确认"); case .done: L("Completed", "已完成") }
  }
}

private struct TodoRow: View {
  let room: BotRoom
  let item: Reminder
  let group: BotTodos.Group
  let controller: WindowController?
  private var todos: BotTodos { room.todos }

  var body: some View {
    let job = todos.job(item), done = group == .done, running = job.map { !$0.isOver } == true
    HStack(alignment: .top, spacing: 8) {
      Button { todos.toggle(item) } label: {
        ZStack {
          Circle().strokeBorder(Color(done ? Theme.accent : Theme.borderStrong), lineWidth: 1.5)
          if done { Circle().fill(Color(Theme.accent)); Image(nsImage: Icon.image("check", 11)).foregroundStyle(Color(Theme.onAccent)) }
        }.frame(width: 17, height: 17).contentShape(Circle())
      }.buttonStyle(.plain).disabled(running).accessibilityLabel((done ? L("Restore: ", "恢复：") : L("Complete: ", "完成：")) + item.text)
      VStack(alignment: .leading, spacing: 6) {
        Text(item.text).font(.ui(size: 13)).strikethrough(done).foregroundStyle(Color(done ? Theme.muted : Theme.text)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        HStack(spacing: 8) {
          if item.kind == .reply || item.kind == .mention { Text(item.kind == .reply ? L("Reply", "待回复") : L("Mentioned", "提到我")) }
          Text(BotWords.ago(item.createdAt)).help(L("Received ", "收到于 ") + Date(timeIntervalSince1970: Double(item.createdAt) / 1000).formatted(Date.FormatStyle(date: .long, time: .shortened, locale: Locale(identifier: L("en", "zh-Hans")))))
          Spacer(minLength: 0)
          if let url = item.url.flatMap(URL.init) { Button(L("Source", "原文")) { if !NSWorkspace.shared.open(url) { todos.problem = (item.id, L("The link could not be opened.", "无法打开链接。")) } }.buttonStyle(.plain).foregroundStyle(Color(Theme.accent)) }
          if group == .unclear { Button(L("Mine", "归我")) { todos.claim(item) }.buttonStyle(.plain).foregroundStyle(Color(Theme.accent)) }
          else if group == .mine, item.kind == .unclear { Button(L("Not Mine", "移出")) { todos.claim(item) }.buttonStyle(.plain).foregroundStyle(Color(Theme.accent)) }
        }.font(.ui(size: 12)).foregroundStyle(Color(Theme.muted))
        if let job { state(job) }
        else if group == .mine, todos.options != nil, todos.form?.item != item.id { Button(L("Hand Over…", "交办…")) { todos.open(item) }.buttonStyle(PillStyle(small: true)) }
        if let problem = todos.problem, problem.item == item.id { FormError(text: problem.text) }
        if todos.form?.item == item.id, let options = todos.options { HandOver(room: room, item: item, options: options) }
      }
    }.padding(.horizontal, 6).padding(.vertical, 8)
  }

  private func state(_ job: BotJob) -> some View {
    let action = job.state == "done" ? group == .done ? L("Result", "结果") : L("Review Result", "验收结果") : BotWords.state(job.state)
    return HStack(spacing: 6) {
      Button(action) {
        if job.state == "done" { review(job) } else { room.session = item.session; room.tab = .chat }
      }.buttonStyle(PillStyle(prominent: job.state == "done" && group != .done, small: true)).accessibilityLabel(action).disabled(job.state == "done" && room.busy != nil)
      if !job.isOver { Button(L("Stop", "停止")) { send(.control("cancel", job.id)) }.buttonStyle(PillStyle(small: true)) }
      else if group == .mine, todos.form?.item != item.id { Button(job.state == "done" ? L("Revise…", "修改…") : L("Try Again…", "重新交办…")) { todos.open(item) }.buttonStyle(PillStyle(small: true)) }
    }
  }
  private func send(_ command: BotCommand) {
    todos.problem = nil
    room.run("todo") { [room, item] in
      do { try await BotTodos.send(room, item, command) } catch { room.todos.problem = (item.id, describe(error)) }
    }
  }
  private func review(_ job: BotJob) {
    room.run("result") { [room, item, controller] in
      guard let client = room.app.store.client else { throw URLError(.cannotConnectToHost) }
      let found = try await client.work(job.parent)
      guard let text = found.review(job), let controller else {
        throw FeatureError(code: "", message: L("The result is unavailable or has changed. Check the conversation.", "结果无法读取或已更新，请打开对话查看。"))
      }
      controller.showSheet { ResultSheet(room: room, item: item, job: job.id, text: text, close: $0) }
    }
  }
}

extension BotTodos {
  static func send(_ room: BotRoom, _ item: Reminder, _ command: BotCommand) async throws {
    guard let client = room.app.store.client else { throw URLError(.cannotConnectToHost) }
    room.app.bots.changed(try await client.work(item.session, command), in: item.session)
  }
}

private struct ResultSheet: View {
  let room: BotRoom
  let item: Reminder
  let job: String
  let text: String
  let close: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(item.text).font(.ui(size: 15, weight: .semibold)).lineLimit(3).padding(18)
      ScrollView { PostText(text: text, folder: "").frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.bottom, 18) }.frame(height: 380)
      Rectangle().fill(Color(Theme.border)).frame(height: 1)
      HStack(spacing: 8) {
        Button(L("Open Chat", "打开对话")) { room.session = item.session; room.tab = .chat; close() }.buttonStyle(PillStyle())
        Spacer()
        Button(L("Close", "关闭"), action: close).keyboardShortcut(.cancelAction).buttonStyle(PillStyle())
        if room.todos.group(item) != .done, room.todos.job(item)?.id == job { Button(L("Accept", "验收通过")) { room.todos.toggle(item); close() }.keyboardShortcut(.defaultAction).buttonStyle(PillStyle(prominent: true)) }
      }.padding(.horizontal, 16).padding(.vertical, 13)
    }.foregroundStyle(Color(Theme.text)).tint(Color(Theme.accent)).frame(width: 620).background(SheetBack())
  }
}

/// Who works on a to-do is the user's choice; the suggestion is only marked.
private struct HandOver: View {
  let room: BotRoom
  let item: Reminder
  let options: [Destination]
  private var form: BotTodos.Form { room.todos.form ?? .init(item: item.id, mode: "analysis") }

  private var words: String {
    form.words[form.mode] ?? (form.mode == "analysis" ? L("Verify progress and report what you found, the evidence and what is still open.", "核实进展，列出结论、依据和待确认项。")
      : form.mode == "draft" ? L("Produce a complete draft and flag unverified details.", "根据已有资料写出可直接使用的完整草稿，标出待核实内容。") : "")
  }
  var body: some View {
    let hinted = Destination.recommend(item.text + " " + (form.words[form.mode] ?? ""), options)
    let index = form.target.flatMap(options.firstIndex) ?? hinted, target = index.map { options[$0] }
    let ready = target != nil && !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (form.mode != "code" || target?.workspace.isEmpty == false)
    VStack(alignment: .leading, spacing: 10) {
      Segments(value: Binding { form.mode } set: { room.todos.form?.mode = $0 }, options: [("analysis", L("Analyze", "分析")), ("draft", L("Draft", "写材料")), ("code", L("Code", "改代码"))])
      Choice(value: Binding { index ?? -1 } set: { room.todos.form?.target = options.indices.contains($0) ? options[$0] : nil }, options: (index == nil ? [(-1, L("Choose where…", "选择项目…"))] : []) + options.indices.map { ($0, name(options[$0]) + ($0 == hinted ? L(" (suggested)", "（建议）") : "")) }, name: L("Project", "项目"))
      LongField(name: L("Instructions", "要求"), text: Binding { words } set: { room.todos.form?.words[form.mode] = String($0.prefix(2000)) }, height: 84)
      Text(form.mode == "code" ? target?.workspace.isEmpty == false ? L("Edits and tests only in \(target!.workspace). Nothing is committed or pushed.", "只在 \(target!.workspace) 中修改和测试，不提交、不推送。") : L("Choose a folder for code changes.", "改代码需要选择一个文件夹。") : L("Read only. The result stays in the chat.", "只读，结果留在对话里。"))
        .font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).fixedSize(horizontal: false, vertical: true)
      if form.mode != "code", let target { Text(target.workspace.isEmpty ? L("Works in a folder of its own.", "在独立的临时文件夹中进行。") : target.workspace).font(.ui(size: 11)).foregroundStyle(Color(Theme.muted)).lineLimit(1).truncationMode(.middle).help(target.workspace) }
      HStack(spacing: 6) {
        Button(L("Confirm and Run", "确认并执行")) { if let target, ready { go(target) } }.buttonStyle(PillStyle(prominent: true, small: true)).disabled(!ready || room.busy != nil)
        Button(L("Cancel", "取消")) { room.todos.form = nil }.buttonStyle(PillStyle(small: true))
      }
    }.card(10)
  }
  private func name(_ target: Destination) -> String {
    let folder = target.workspace.isEmpty ? "" : room.app.projectName(target.workspace)
    if target.project.isEmpty { return folder.isEmpty ? L("No project", "不指定项目") : folder }
    return folder.isEmpty ? target.project : "\(target.project) · \(folder)"
  }
  private func go(_ target: Destination) {
    let dispatch = BotDispatch(item: item.id, project: target.project, workspace: target.workspace, deliverable: form.mode, summary: item.text, instruction: words.trimmingCharacters(in: .whitespacesAndNewlines))
    room.todos.problem = nil
    room.run("todo") { [room, item] in
      do { try await BotTodos.send(room, item, .delegate(dispatch)); room.todos.form = nil; room.session = item.session } catch { room.todos.problem = (item.id, describe(error)) }
    }
  }
}
