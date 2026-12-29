import ProsperoKit
import SwiftUI

@MainActor
enum SwarmForms {
  static func create(in project: String, _ controller: WindowController) { controller.showSheet { NewSwarmForm(app: controller.model.app, model: controller.model, project: project, close: $0) } }
  static func add(_ room: SwarmRoom, _ controller: WindowController?) { controller?.showSheet { MemberForm(room: room, close: $0) } }
  static func model(_ room: SwarmRoom, _ member: SwarmMember, _ controller: WindowController?) { controller?.showSheet { ModelForm(room: room, member: member, close: $0) } }
  static func channel(_ room: SwarmRoom, _ controller: WindowController?) { controller?.showSheet { ChannelForm(room: room, close: $0) } }
}

private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
/// The daemon counts bytes.
private func tooLong(_ text: String, _ limit: Int) -> String? {
  let size = text.utf8.count
  return size <= limit ? nil : L("Too long: \(size.formatted()) of \(limit.formatted()) bytes.", "太长了：\(size.formatted()) 字节，上限 \(limit.formatted()) 字节。")
}

private struct AgentField: View {
  @Bindable var runtime: RuntimeChoice
  var title = "Agent"
  var body: some View { FormField(title) { Choice(value: $runtime.agent, options: RuntimeChoice.converse.map(runtime.agentOption), name: title) } }
}

private struct NewSwarmForm: View {
  let app: AppModel
  let model: WindowModel
  @State var project: String
  let close: () -> Void
  @State private var runtime: RuntimeChoice
  @State private var explorer: RuntimeChoice
  @State private var blackboard = false
  @State private var goal = ""
  @State private var title = ""
  @State private var origin = ""
  @State private var hint = ""
  @State private var prompt = ""
  @State private var bootstrap = true
  @State private var watched = true
  @State private var separate = false
  @State private var parallel = 3
  @State private var busy = false
  @State private var error: String?

  init(app: AppModel, model: WindowModel, project: String, close: @escaping () -> Void) {
    self.app = app; self.model = model; self.close = close
    _project = State(initialValue: project)
    _runtime = State(initialValue: RuntimeChoice(app, onlyDefaultKey: true))
    _explorer = State(initialValue: RuntimeChoice(app, onlySubscriptions: true))
  }

  var body: some View {
    FormSheet(title: L("New Swarm", "新建 Swarm"), action: L("Start Swarm", "启动 Swarm"), busy: busy, ready: !trimmed(goal).isEmpty && !project.isEmpty && runtime.isComplete && (!blackboard || !separate || explorer.isComplete) && tooLong(goal, 8192) == nil && tooLong(origin, 16384) == nil, cancel: close, go: go) {
      Segments(value: $blackboard, options: [(false, L("Team", "团队协作")), (true, L("Blackboard", "黑板探索"))])
      FormField(L("Goal", "目标"), note: blackboard ? L("Agents gather facts and follow them one by one until the goal is reached.", "Agent 逐步收集事实并据此继续探索，直到达成目标。") : L("A coordinator divides the work and adds members as it needs them. They run everything without asking.", "协调者拆分任务并按需添加成员。所有操作都直接执行，不再询问。")) { LongField(name: L("Goal", "目标"), text: $goal, height: 80) }
      FormError(text: tooLong(goal, 8192))
      HStack(alignment: .top, spacing: 16) {
        FormField(L("Name", "名称")) { Field(name: L("Name", "名称"), text: $title, prompt: L("From the goal", "默认取自目标"), limit: 160) }
        AgentField(runtime: runtime)
      }
      ProjectField(app: app, project: $project)
      RuntimeFields(runtime: runtime)
      if blackboard {
        HStack(alignment: .top, spacing: 16) {
          FormField(L("Starting point", "已知情况")) { Field(name: L("Starting point", "已知情况"), text: $origin, prompt: L("What is known already", "目前已经知道什么"), limit: 16000) }
          FormField(L("Hint", "提示")) { Field(name: L("Hint", "提示"), text: $hint, prompt: L("Optional", "可不填"), limit: 8000) }
        }
        HStack(spacing: 20) {
          Check(name: L("Try to solve it directly first", "先尝试直接解决"), on: $bootstrap)
          Check(name: L("Explore with another agent", "用另一个 Agent 探索"), on: $separate)
          Spacer()
          Stepper(value: $parallel, in: 1...8) { Text(L("\(parallel) at a time", "同时 \(parallel) 个")).font(.ui(size: 13)) }
        }
        if separate { AgentField(runtime: explorer, title: L("Explorer", "探索 Agent")); RuntimeFields(runtime: explorer) }
      } else {
        FormField(L("First instruction", "第一条指示")) { Field(name: L("First instruction", "第一条指示"), text: $prompt, prompt: L("Optional, for the coordinator", "可不填，发给协调者"), limit: 8000) }
        Check(name: L("Watch for a standstill and nudge the members", "监测停滞并自动提醒成员"), on: $watched)
      }
      FormError(text: error)
    } extra: {}
    .onAppear { let agent = app.preferences.values.newSessionAgent; runtime.agent = RuntimeChoice.converse.contains(agent) ? agent : "claude"; explorer.agent = runtime.agent }
  }
  private func go() {
    busy = true; error = nil
    Task {
      do {
        guard let client = app.store.client else { throw URLError(.cannotConnectToHost) }
        let action: SwarmAction = blackboard
          ? .createBlackboard(goal: goal, title: title, workspace: project, runtime.runtime, origin: origin, hint: hint, bootstrap: bootstrap, concurrency: parallel, explorer: separate ? explorer.runtime : nil)
          : .create(goal: goal, title: title, workspace: project, runtime.runtime, prompt: prompt, monitored: watched)
        let result = try await client.swarm(action)
        await app.swarms.read()
        if let id = result.swarm?.swarm.id {
          if let warning = result.warning { app.swarms.room(id).note = .init(kind: .warning, text: warning) }
          model.open(SwarmSummary.pane(id))
        }
        close()
      } catch { self.error = describe(error); busy = false }
    }
  }
}

private struct MemberForm: View {
  let room: SwarmRoom
  let close: () -> Void
  @State private var runtime: RuntimeChoice
  @State private var name = ""
  @State private var brief = ""
  @State private var folder = "inherit"
  @State private var fork = ""
  @State private var copies = 1
  @State private var joined: Set<String> = []
  @State private var busy = false
  @State private var error: String?
  init(room: SwarmRoom, close: @escaping () -> Void) { self.room = room; self.close = close; _runtime = State(initialValue: RuntimeChoice(room.app, onlyDefaultKey: true)) }

  private var clean: String { SwarmText.name(name) }
  private var members: [SwarmMember] { room.detail?.members ?? [] }
  private var problem: String? {
    if name.isEmpty { return nil }
    if clean.isEmpty { return L("Use letters a–z, digits, - and _.", "名称只能用英文字母、数字、- 和 _。") }
    if !SwarmText.isFree(clean) { return L("This name is reserved.", "这个名称是保留的。") }
    return members.contains { $0.name == clean || $0.groupName == clean } ? L("There is a \(clean) already.", "已经有 \(clean) 了。") : nil
  }
  var body: some View {
    let channels = room.detail?.channels.filter { !$0.archived } ?? []
    FormSheet(title: L("Add Member", "加成员"), action: L("Add", "添加"), busy: busy, ready: !clean.isEmpty && problem == nil && !trimmed(brief).isEmpty && tooLong(brief, 60_000) == nil && runtime.isComplete, cancel: close, go: go) {
      HStack(alignment: .top, spacing: 16) {
        FormField(L("Name", "名称"), note: problem ?? (clean != name && !clean.isEmpty ? L("Becomes \(clean)", "将使用 \(clean)") : nil)) { Field(name: L("Name", "名称"), text: $name, prompt: "backend", invalid: problem != nil, limit: 48) }
        AgentField(runtime: runtime)
      }
      FormField(L("Task", "任务")) { LongField(name: L("Task", "任务"), text: $brief) }
      FormError(text: tooLong(brief, 60_000))
      RuntimeFields(runtime: runtime)
      HStack(alignment: .top, spacing: 16) {
        FormField(L("Folder", "工作目录")) { Choice(value: $folder, options: [("inherit", L("The swarm’s own", "与 Swarm 相同")), ("branch", L("A Git worktree of its own", "独立的 Git worktree"))], name: L("Folder", "工作目录")) }
        FormField(L("Start from", "继承对话")) { Choice(value: $fork, options: [("", L("Nothing", "不继承"))] + members.filter { !$0.isKilled }.map { ($0.name, $0.name) }, name: L("Start from", "继承对话")) }
      }
      HStack(spacing: 20) {
        Stepper(value: $copies, in: 1...16) { Text(copies == 1 ? L("One member", "1 名成员") : L("\(copies) members with this task", "\(copies) 名成员做同一任务")).font(.ui(size: 13)) }
        Spacer()
      }
      if channels.count > 1 {
        FormField(L("Channels it reads besides #main", "除 #main 外订阅的频道")) {
          ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 6) { ForEach(channels.filter { $0.name != "main" }) { channel in
            let on = joined.contains(channel.name)
            Button("#" + channel.name) { if on { joined.remove(channel.name) } else { joined.insert(channel.name) } }.buttonStyle(PillStyle(prominent: on, small: true)).accessibilityAddTraits(on ? .isSelected : [])
          } } }
        }
      }
      FormError(text: error)
    } extra: {}
    .onAppear { if let lead = members.first(where: \.isCoordinator), RuntimeChoice.converse.contains(lead.agent) { runtime.agent = lead.agent } }
  }
  private func go() {
    busy = true; error = nil
    Task {
      do {
        let result = try await room.perform(.add(name: clean, brief: trimmed(brief), runtime.runtime, folder: folder, fork: fork.isEmpty ? nil : fork, copies: copies, tasks: [], channels: joined.isEmpty ? [] : ["main"] + joined.sorted()))
        room.note = result.warning.map { .init(kind: .warning, text: $0) }
        close()
      } catch { self.error = describe(error); busy = false }
    }
  }
}

private struct ModelForm: View {
  let room: SwarmRoom
  let member: SwarmMember
  let close: () -> Void
  @State private var runtime: RuntimeChoice
  @State private var reason = ""
  @State private var busy = false
  @State private var error: String?
  init(room: SwarmRoom, member: SwarmMember, close: @escaping () -> Void) {
    self.room = room; self.member = member; self.close = close
    _runtime = State(initialValue: RuntimeChoice(room.app, onlySubscriptions: true))
  }
  var body: some View {
    let working = room.detail?.members.first { $0.name == member.name }?.state == "working"
    FormSheet(title: L("Change the Model of \(member.name)", "更换 \(member.name) 的模型"), action: L("Change", "更换"), icon: "check", busy: busy, ready: runtime.isComplete && runtime.runtime.model != nil, cancel: close, go: { go(force: working) }) {
      AgentField(runtime: runtime)
      RuntimeFields(runtime: runtime)
      if !runtime.choosesModel { OtherModelField(id: $runtime.typed) }
      FormField(L("Reason", "原因")) { Field(name: L("Reason", "原因"), text: $reason, prompt: L("Optional, shown on the board", "可不填，会写到留言板"), limit: 500) }
      if working { Notice(kind: .warning, text: L("It is working now. Changing the model interrupts it.", "它正在工作，更换模型会打断它。")) }
      FormError(text: error)
    } extra: {}
    .onAppear { if RuntimeChoice.converse.contains(member.agent) { runtime.agent = member.agent }; if let account = member.accountId { runtime.account = account } }
  }
  private func go(force: Bool) {
    busy = true; error = nil
    Task {
      do {
        let result = try await room.perform(.model(member: member.name, runtime.runtime, reason: reason, force: force))
        room.note = result.warning.map { .init(kind: .warning, text: $0) }
        close()
      } catch { self.error = describe(error); busy = false }
    }
  }
}

private struct ChannelForm: View {
  let room: SwarmRoom
  let close: () -> Void
  @State private var name = ""
  @State private var topic = ""
  @State private var busy = false
  @State private var error: String?
  var body: some View {
    let clean = SwarmText.name(name)
    FormSheet(title: L("New Channel", "新建频道"), action: L("Create", "创建"), busy: busy, ready: !clean.isEmpty, cancel: close, go: {
      busy = true; error = nil
      Task { do { try await room.perform(.addChannel(clean, topic: topic)); room.channel = clean; room.tab = .board; room.person = nil; close() } catch { self.error = describe(error); busy = false } }
    }) {
      FormField(L("Name", "名称"), note: clean != name && !clean.isEmpty ? L("Becomes \(clean)", "将使用 \(clean)") : nil) { Field(name: L("Name", "名称"), text: $name, prompt: "frontend", limit: 48) }
      FormField(L("Topic", "主题")) { Field(name: L("Topic", "主题"), text: $topic, prompt: L("Optional", "可不填"), limit: 300) }
      FormError(text: error)
    } extra: {}
  }
}
