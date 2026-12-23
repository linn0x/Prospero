import ProsperoKit
import SwiftUI

/// The skills an agent finds when it works in a project.
struct SkillsPage: View {
  let app: AppModel
  @State var folder: String
  @State private var skills: [Skill] = []
  @State private var query = ""
  @State private var shown = 60
  @State private var loading = false
  @State private var problem: String?
  @State private var round = 0

  private var found: [Skill] { let text = query.trimmingCharacters(in: .whitespaces); return skills.filter { $0.matches(text) } }
  private struct Key: Equatable { var folder: String; var round: Int; var online: Bool }

  var body: some View {
    let found = found
    VStack(alignment: .leading, spacing: 0) {
      PageHeader(title: L("Skills", "技能"), about: L("What agents can use in a project: the project's own skills, yours and those of plugins.", "Agent 在项目中可用的技能，包括项目、用户与插件提供的。"))
      HStack(spacing: 8) {
        Choice(value: $folder, options: app.projects.map { ($0, app.projectName($0)) }, width: 180, name: L("Workspace", "选择工作区"))
        Field(name: L("Search skills", "搜索技能"), text: $query, prompt: L("Search \(skills.count) skills", "搜索 \(skills.count) 个技能"), limit: 500)
        PlainIcon(icon: "refresh-cw", name: L("Refresh", "刷新")) { round += 1 }.disabled(loading || folder.isEmpty)
      }.padding(.bottom, 16)
      if app.store.link != .online { Notice(kind: .warning, text: L("Start the background service to look for skills.", "启动后台服务后才能扫描技能。")).padding(.bottom, 16) }
      if let problem { Notice(kind: .error, text: problem).padding(.bottom, 16) }
      if loading, skills.isEmpty { ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 180) }
      else if found.isEmpty {
        Empty(icon: "book-open", title: query.isEmpty ? L("No skills found", "未发现技能") : L("No matching skills", "没有匹配的技能"),
          about: query.isEmpty ? L("Add a SKILL.md to the project's .agents/skills, or to your own or a plugin's skill folder.", "可在项目的 .agents/skills 或用户、插件技能目录中添加 SKILL.md。") : L("Try a shorter search.", "尝试缩短搜索词。")) {
          if app.projects.isEmpty { Button(L("Add Workspace", "添加工作区")) { app.chooseProject(in: nil) { folder = $0 } }.buttonStyle(PillStyle(prominent: true)) }
        }
      } else {
        Section { ForEach(found.prefix(shown), id: \.self) { row($0) } }
        if found.count > shown { Button(L("Show \(min(60, found.count - shown)) more", "再显示 \(min(60, found.count - shown)) 个")) { shown += 60 }.buttonStyle(PillStyle()).frame(maxWidth: .infinity) }
      }
    }
    .onChange(of: query) { shown = 60 }
    .task(id: Key(folder: folder, round: round, online: app.store.link == .online)) { await load() }
  }

  private func load() async {
    if folder.isEmpty || !app.projects.contains(folder), let first = app.projects.first { folder = first; return }
    guard !folder.isEmpty, let client = app.store.client else { skills = []; return }
    loading = true
    do {
      let next = try await client.skills(in: folder)
      guard !Task.isCancelled else { return }
      skills = next
      problem = nil
    } catch {
      guard !Task.isCancelled else { return }
      skills = []
      problem = error.localizedDescription
    }
    loading = false
  }

  private func row(_ skill: Skill) -> some View {
    Row {
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 7) { Text(skill.name).font(.ui(size: 13, weight: .medium)).lineLimit(1); Tag(text: scope(skill.scope)).fixedSize() }
          Text(skill.description.isEmpty ? L("No description", "没有说明") : skill.description).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(2)
        }
        .help(skill.path)
        Spacer(minLength: 0)
        PlainIcon(icon: "folder-open", name: L("Show \(skill.name) in Finder", "在 Finder 中显示 \(skill.name)")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: skill.path)]) }
      }
    }
  }
  private func scope(_ name: String) -> String { ["project": L("Project", "项目"), "user": L("Yours", "用户"), "plugin": L("Plugin", "插件")][name] ?? name }
}
