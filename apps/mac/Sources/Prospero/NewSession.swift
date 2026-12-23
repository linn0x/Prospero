import ProsperoKit
import SwiftUI

struct NewSessionForm: View {
  let app: AppModel
  @State var project: String
  let done: (Session?) -> Void

  private struct Catalog: Decodable {
    struct Model: Decodable, Identifiable { var id, label: String; var supportedEfforts: [String]; var isDefault: Bool? }
    var models: [Model]
  }
  @State private var agent = "claude"
  @State private var chat = false
  @State private var policy = "standard"
  @State private var model = ""
  @State private var effort = ""
  @State private var catalog: Catalog?
  @State private var creating = false
  @State private var error: String?

  private static let agents = ["claude", "codex", "agy", "pi", "opencode", "grok", "trae", "shell"]
  /// These accept a model and effort at launch.
  private var choosesModel: Bool { ["claude", "codex", "agy", "pi"].contains(agent) }
  private var efforts: [String] { catalog?.models.first { $0.id == model }?.supportedEfforts ?? [] }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(L("New Session", "新建会话")).font(.title3.weight(.semibold))
      Form {
        Picker(L("Project", "项目"), selection: $project) {
          ForEach(app.projects, id: \.self) { Text(app.projectName($0)).tag($0) }
        }
        Picker("Agent", selection: $agent) {
          ForEach(Self.agents, id: \.self) { Text(Session.agentNames[$0] ?? $0).tag($0) }
        }
        if choosesModel {
          Picker(L("Model", "模型"), selection: $model) {
            Text(L("Default", "默认")).tag("")
            ForEach(catalog?.models ?? []) { Text($0.label).tag($0.id) }
          }
          if !efforts.isEmpty {
            Picker(L("Effort", "推理强度"), selection: $effort) {
              Text(L("Default", "默认")).tag("")
              ForEach(efforts, id: \.self) { Text($0).tag($0) }
            }
          }
        }
        if agent != "shell" {
          Picker(L("Approval", "操作审批"), selection: $policy) {
            Text(L("Strict", "严格")).tag("strict")
            Text(L("Tiered", "分级")).tag("standard")
            Text(L("Auto (YOLO)", "自动（YOLO）")).tag("yolo")
          }
        }
      }
      if let error { Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
      HStack {
        Button(L("Add Project…", "添加项目…")) { app.chooseProject(in: nil) { project = $0 } }
        Spacer()
        if creating { ProgressView().controlSize(.small) }
        Button(L("Cancel", "取消")) { done(nil) }.keyboardShortcut(.cancelAction)
        Button(L("Create", "创建")) { create() }.keyboardShortcut(.defaultAction).disabled(project.isEmpty)
      }
    }
    .padding(20)
    .frame(width: 420)
    .disabled(creating)
    .onAppear { agent = app.preferences.values.newSessionAgent }
    .onChange(of: model) { effort = "" }
    .task(id: agent) {
      model = ""; catalog = nil
      guard choosesModel, let client = app.store.client else { return }
      catalog = try? await client.get("/v1/launch/models", ["agent": agent], timeout: 30)
    }
  }

  private func create() {
    creating = true
    error = nil
    app.preferences.values.newSessionAgent = agent
    Task {
      do {
        guard let client = app.store.client else { throw URLError(.cannotConnectToHost) }
        let name = Session.agentNames[agent] ?? agent
        var request = NewTerminal(title: agent == "shell" ? "Terminal" : "\(name) · \((project as NSString).lastPathComponent)",
          workspace: project, agent: AgentKind(rawValue: agent))
        request.approvalPolicy = policy
        request.model = model.isEmpty ? nil : model
        request.effort = effort.isEmpty ? nil : effort
        let session = try await client.create(request)
        app.store.adopt(session)
        done(session)
      } catch {
        self.error = error.localizedDescription
        creating = false
      }
    }
  }
}
