import ProsperoKit
import SwiftUI

/// What changed in the project, and committing it.
struct GitScreen: View {
  var computer: Computer
  var sid: String
  @Environment(AppModel.self) private var model
  @State private var state: GitState?
  @State private var problem: String?
  @State private var message = ""
  @State private var busy = false
  @State private var shown: Shown?
  @State private var discarding: WireGitFile?
  @State private var failure: Failure?

  private struct Shown: Identifiable { var file: WireGitFile; var staged: Bool; var id: String { file.path + (staged ? "+" : "-") } }

  var body: some View {
    let staged = state?.files.filter(\.isStaged) ?? [], unstaged = state?.files.filter(\.isUnstaged) ?? []
    List {
      if let state, state.branch != nil || !state.files.isEmpty {
        Section {
          HStack {
            Label(state.branch ?? "没有分支", systemImage: "arrow.triangle.branch")
            Spacer()
            if state.ahead > 0 { Text("↑\(state.ahead)") }
            if state.behind > 0 { Text("↓\(state.behind)") }
          }.foregroundStyle(.secondary).font(.subheadline)
        }
        if !staged.isEmpty {
          Section("已暂存") { ForEach(staged) { row($0, staged: true) } }
        }
        if !unstaged.isEmpty {
          Section {
            ForEach(unstaged) { row($0, staged: false) }
          } header: {
            HStack { Text("未暂存"); Spacer(); Button("全部暂存") { act { try await computer.stage(sid, unstaged.map(\.path), undo: false) } }.font(.footnote).textCase(nil) }
          }
        }
        if state.files.isEmpty { ContentUnavailableView("工作区是干净的", systemImage: "checkmark.circle").listRowBackground(Color.clear) }
      } else if state != nil {
        ContentUnavailableView("不是 Git 仓库", systemImage: "arrow.triangle.branch", description: Text("这个文件夹没有版本记录。")).listRowBackground(Color.clear)
      } else if let problem {
        ContentUnavailableView("读不到改动", systemImage: "exclamationmark.triangle", description: Text(problem)).listRowBackground(Color.clear)
      } else { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
    }
    .navigationTitle("改动").navigationBarTitleDisplayMode(.inline)
    .safeAreaInset(edge: .bottom) {
      if !staged.isEmpty {
        HStack(spacing: 8) {
          TextField("提交说明", text: $message, axis: .vertical).lineLimit(1...4).padding(.horizontal, 14).padding(.vertical, 10).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
          Button("提交") { commit() }.buttonStyle(.glassProminent).disabled(busy || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.padding(.horizontal, 12).padding(.vertical, 8)
      }
    }
    .refreshable { await load() }
    .task { await load() }
    .sheet(item: $shown) { DiffSheet(computer: computer, sid: sid, file: $0.file, staged: $0.staged) { model.push(.preview(host: computer.id, sid: sid, path: $0, line: nil)) } }
    .confirmationDialog("丢弃“\(discarding.map { ProjectPath.name($0.path) } ?? "")”的改动？", isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), titleVisibility: .visible) {
      Button("丢弃改动", role: .destructive) { if let discarding { act { try await computer.discard(sid, discarding.path) } } }
    } message: { Text(discarding?.untracked == true ? "这个新文件会被删除，无法撤销。" : "文件会回到上次提交的样子，无法撤销。") }
    .failure($failure)
  }

  private func row(_ file: WireGitFile, staged: Bool) -> some View {
    let letter = file.untracked ? "U" : (staged ? file.index : file.worktree).trimmingCharacters(in: .whitespaces)
    let color: Color = switch letter { case "U", "A": .green; case "D": .red; case "R": .purple; default: .orange }
    return Button { shown = Shown(file: file, staged: staged) } label: {
      HStack(spacing: 10) {
        Text(letter.isEmpty ? "M" : letter).font(.caption.weight(.bold).monospaced()).foregroundStyle(color).frame(width: 18)
        VStack(alignment: .leading, spacing: 1) {
          Text(ProjectPath.name(file.path)).lineLimit(1)
          let folder = ProjectPath.parent(file.path)
          if !folder.isEmpty { Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
        }
        Spacer()
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .swipeActions(edge: .trailing) {
      if staged {
        Button("取消暂存", systemImage: "minus.circle") { act { try await computer.stage(sid, [file.path], undo: true) } }.tint(.orange)
      } else {
        Button("丢弃", systemImage: "arrow.uturn.backward", role: .destructive) { Haptics.warning(); discarding = file }.tint(.red)
        Button("暂存", systemImage: "plus.circle") { act { try await computer.stage(sid, [file.path], undo: false) } }.tint(.green)
      }
    }
  }

  private func load() async {
    do { state = try await computer.git(sid); problem = nil } catch { if state == nil { problem = Words.error(error) } }
  }
  private func act(_ work: @escaping @MainActor () async throws -> Void) {
    Task { do { try await work(); Haptics.light() } catch { failure = Failure(text: Words.error(error)) }; await load() }
  }
  private func commit() {
    busy = true
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    Task {
      defer { busy = false }
      do { try await computer.commit(sid, text); message = ""; Haptics.success(); model.say("已提交") } catch { failure = Failure(text: Words.error(error)) }
      await load()
    }
  }
}

private struct DiffSheet: View {
  var computer: Computer
  var sid: String
  var file: WireGitFile
  var staged: Bool
  var open: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var patch: String?
  @State private var problem: String?

  var body: some View {
    NavigationStack {
      ScrollView {
        if let patch, !patch.isEmpty { DiffView(patch: patch, limit: .max).padding(.vertical, 8) }
        else if patch != nil { ContentUnavailableView(file.untracked ? "新文件" : "没有可显示的差异", systemImage: "doc.badge.plus").padding(.top, 60) }
        else if let problem { ContentUnavailableView("读不到差异", systemImage: "exclamationmark.triangle", description: Text(problem)).padding(.top, 60) }
        else { ProgressView().padding(.top, 80) }
      }
      .navigationTitle(ProjectPath.name(file.path)).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
        ToolbarItem(placement: .primaryAction) { Button("打开文件", systemImage: "doc.text") { dismiss(); open(file.path) } }
      }
    }
    .task { do { patch = try await computer.diff(sid, file.path, staged: staged) } catch { problem = Words.error(error) } }
  }
}
