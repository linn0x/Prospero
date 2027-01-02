import ProsperoKit
import SwiftUI

/// Hands part of a conversation's work to a session of its own. A session
/// that the user begins needs no form: see `StartPage`.
struct NewSessionForm: View {
  let app: AppModel
  private let parent: Session
  private let done: (Session?) -> Void
  @State private var project: String
  @State private var runtime: RuntimeChoice
  @State private var creating = false
  @State private var task = ""
  @State private var opens = true
  @State private var error: String?

  init(app: AppModel, parent: Session, done: @escaping (Session?) -> Void) {
    self.app = app; self.parent = parent; self.done = done
    _project = State(initialValue: parent.workspace)
    _runtime = State(initialValue: RuntimeChoice(app))
  }

  private var agent: String { runtime.agent }
  /// Why it cannot begin yet.
  private var missing: String? {
    if project.isEmpty { return L("Choose a workspace first.", "请先选择工作区。") }
    if task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L("Describe the task first.", "请先填写任务。") }
    if runtime.usesAPI, runtime.chosen == nil { return app.providers.sources == nil ? L("Reading the model sources…", "正在读取模型源…") : L("Choose a model source and model.", "请选择模型源和模型。") }
    return nil
  }

  var body: some View {
    FormSheet(title: L("Start a Child Session", "派发子会话"), action: L("Start", "派发"), busy: creating, ready: missing == nil && runtime.isComplete, cancel: { done(nil) }, go: create) {
      FormField(L("Task", "任务"), note: L("It works on its own and reports back to this conversation. It runs everything without asking.", "子会话独立工作，完成后把结果带回当前对话。它的所有操作都直接执行，不再询问。")) { LongField(name: L("Task", "任务"), text: $task) }
      ProjectField(app: app, project: $project)
      FormField("Agent") { Choice(value: $runtime.agent, options: RuntimeChoice.converse.map(runtime.agentOption), name: "Agent") }
      RuntimeFields(runtime: runtime)
      FormError(text: error)
    } extra: {
      Toggle(L("Open it now", "派发后打开"), isOn: $opens).toggleStyle(.checkbox).font(.ui(size: 13))
      if let missing { Text(missing).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) }
    }
    .onAppear {
      runtime.agent = RuntimeChoice.converse.contains(app.preferences.values.newSessionAgent) ? app.preferences.values.newSessionAgent : "claude"
      runtime.usesAPI = app.preferences.values.newSessionSource != nil && runtime.takesAPI
      runtime.chooseSource()
    }
  }

  private func create() {
    creating = true
    error = nil
    Task {
      do {
        guard let client = app.store.client else { throw URLError(.cannotConnectToHost) }
        var child = NewChild(agent: AgentKind(rawValue: agent), task: task.trimmingCharacters(in: .whitespacesAndNewlines))
        if project != parent.workspace { child.workspace = project }
        if let chosen = runtime.chosen, let choice = runtime.choice {
          (child.sourceId, child.routeId, child.credentialId, child.revision) = (choice.sourceId, choice.routeId, choice.credentialId, chosen.source.revision)
        } else {
          (child.accountId, child.model) = (runtime.account.isEmpty ? nil : runtime.account, runtime.modelID)
        }
        child.effort = runtime.effort.isEmpty ? nil : runtime.effort
        let id = try await client.create(child, of: parent.id)
        let session = try await client.session(id)
        app.store.adopt(session)
        done(opens ? session : nil)
      } catch { self.error = describe(error); creating = false }
    }
  }
}

/// Where the work happens, with a way to add a folder.
struct ProjectField: View {
  let app: AppModel
  @Binding var project: String
  /// Folders of other computers can be chosen too.
  var remote = false
  private var far: [(String, String)] { remote ? app.remotes.workspaces.map { ($0.id, app.projectName($0.id)) } : [] }
  private var note: String? {
    if let place = app.remotes.workspace(project) { return (app.remotes.host(place.host)?.name ?? "") + " · " + place.cwd + " · " + app.remotes.describe(place.host) }
    return project.isEmpty ? nil : (project as NSString).abbreviatingWithTildeInPath
  }
  var body: some View {
    let near = (app.projects.contains(project) || project.isEmpty || RemoteWorkspace.isRemote(project) ? app.projects : [project] + app.projects).map { ($0, app.projectName($0)) }
    FormField(L("Workspace", "工作区"), note: note) {
      if near.isEmpty, far.isEmpty {
        Button { app.chooseProject(in: nil) { project = $0 } } label: { IconLabel(L("Add Your First Workspace…", "添加第一个工作区…"), "folder-plus") }.buttonStyle(PillStyle())
      } else { HStack(spacing: 8) {
        Choice(value: $project, options: near, more: far.isEmpty ? nil : (L("On Other Computers", "其他电脑"), far), name: L("Workspace", "工作区"))
        Button { app.chooseProject(in: nil) { project = $0 } } label: {
          Image(nsImage: Icon.image("folder-plus", 16)).frame(width: 32, height: 32).overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(Theme.borderStrong))).contentShape(Rectangle())
        }.buttonStyle(.plain).help(L("Add Workspace", "新增工作区")).accessibilityLabel(L("Add Workspace", "新增工作区"))
      } }
    }
  }
}
