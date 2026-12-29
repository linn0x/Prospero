import ProsperoKit
import SwiftUI

/// Staged changes first, then changes in the working tree. Their patches open below the list.
struct GitScreen: View {
  var computer: Computer
  var sid: String
  @Environment(AppModel.self) private var model
  @State private var state: GitState?
  @State private var problem: String?
  @State private var message = ""
  @State private var busy = false
  @State private var loading = false
  @State private var shown: GitState.Change.ID?
  @State private var patch: String?
  @State private var reading: Task<Void, Never>?
  @State private var discarding: WireGitFile?
  @State private var failure: Failure?
  @FocusState private var typing: Bool

  private var canChange: Bool { !busy && !loading && problem == nil }
  private var isRepo: Bool { state.map { $0.branch != nil || !$0.files.isEmpty } ?? true }

  var body: some View {
    let rows = state?.changes ?? [], staged = rows.contains { $0.staged }
    GeometryReader { space in
      VStack(spacing: 0) {
        if let state, isRepo {
          HStack(spacing: 10) {
            Text(state.branch ?? "(无分支)").font(.system(size: 15.5)).foregroundStyle(Theme.accent).lineLimit(1)
            if state.ahead > 0 || state.behind > 0 { Text(verbatim: (state.ahead > 0 ? "↑\(state.ahead)" : "") + (state.behind > 0 ? " ↓\(state.behind)" : "")).font(.system(size: 13.5)).monospacedDigit().foregroundStyle(Theme.warn) }
            Spacer(minLength: 0)
            Text("\(rows.count) 处改动").font(.system(size: 13.5)).foregroundStyle(Theme.textDim)
          }
          .padding(.horizontal, Theme.Space.lg).padding(.vertical, 10)
          .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
        }
        ScrollView {
          LazyVStack(spacing: 0) {
            if let problem { note(problem) }
            else if !isRepo { note("这个会话的目录不是 git 仓库。") }
            else if state == nil { ProgressView().tint(Theme.accent).padding(28).frame(maxWidth: .infinity) }
            else if rows.isEmpty, !loading { note("工作区干净,没有改动。") }
            ForEach(rows) { row($0).disabled(!canChange) }
          }
        }
        .refreshable { if !busy { await load() } }
        .scrollDismissesKeyboard(.interactively)
        if let shown {
          // As tall as the difference is, up to half of the page.
          let rows = patch.map { $0.split(separator: "\n", omittingEmptySubsequences: false).count { !$0.hasPrefix("+++") && !$0.hasPrefix("---") && !$0.hasPrefix("diff ") && !$0.hasPrefix("index ") } } ?? 2
          diff(shown).frame(height: min(space.size.height * 0.5, 36 + 32 + Double(max(1, rows)) * 17.5 + 6))
        }
        if isRepo { commitBar(staged) }
      }
    }
    .background(Theme.bg)
    .navigationTitle(state?.branch ?? "源代码管理").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button { Task { await load() } } label: { Sym("arrow.clockwise", 18).foregroundStyle(loading ? Theme.textFaint : Theme.accent) }
          .disabled(loading || busy).accessibilityLabel(loading ? "正在刷新 Git 状态" : "刷新 Git 状态")
      }
    }
    .task { await load() }
    .onDisappear { reading?.cancel() }
    .sheet(item: $discarding) { file in
      DangerSheet(title: "丢弃「\(file.path)」未暂存的改动？", message: "工作区文件将恢复为暂存区中的版本。已暂存的改动会保留。此操作不可撤销。", action: "丢弃") {
        discarding = nil
        act("丢弃失败") { try await computer.discard(sid, file.path); model.say("已丢弃 \(ProjectPath.name(file.path)) 的改动") }
      }
    }
    .failure($failure)
  }

  private func note(_ text: String) -> some View {
    Text(text).font(.system(size: 14.5)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center).padding(28).frame(maxWidth: .infinity)
  }

  private func row(_ row: GitState.Change) -> some View {
    let file = row.file, on = shown == row.id
    let letter = file.untracked ? "新" : (row.staged ? file.index : file.worktree).trimmingCharacters(in: .whitespaces)
    var actions = [row.staged
      ? SwipeAction(id: "unstage", label: "取消暂存", symbol: "arrow.clockwise", color: Theme.surfaceRaised, foreground: Theme.text) { act("取消暂存失败") { try await computer.stage(sid, row.paths, undo: true) } }
      : SwipeAction(id: "stage", label: "暂存", symbol: "checkmark.circle.fill", color: Theme.accent) { act("暂存失败") { try await computer.stage(sid, row.paths, undo: false) } }]
    if row.canDiscard { actions.append(SwipeAction(id: "drop", label: "丢弃", symbol: "trash", color: Theme.danger) { discarding = file }) }
    return SwipeRow(actions: actions) {
      Button { show(on ? nil : row.id) } label: {
        HStack(spacing: 10) {
          Text(letter.isEmpty ? "M" : letter).font(.system(size: 12.5, weight: .bold)).foregroundStyle(Theme.onAccent)
            .frame(width: 22).padding(.vertical, 2).background(row.staged ? Theme.success : Theme.warn, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
          Text(file.path).font(.system(size: 14.5)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
          if file.isStaged && file.isUnstaged { Text(row.staged ? "已暂存" : "未暂存").font(.system(size: 12.5)).foregroundStyle(Theme.textDim) }
        }
        .frame(minHeight: 17.67).padding(.horizontal, Theme.Space.lg).padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
      }
      .buttonStyle(PressRow(fill: on ? Theme.accentBg : Theme.bg))
      .accessibilityLabel("\(file.path)，\(row.staged ? "已暂存" : "未暂存")")
    }
  }

  private func diff(_ shown: GitState.Change.ID) -> some View {
    VStack(spacing: 0) {
      Rectangle().fill(Theme.border).frame(height: Theme.hairline)
      HStack {
        Text(shown.staged ? "已暂存" : "未暂存").font(.system(size: 12.5)).foregroundStyle(Theme.textDim)
        Text(shown.path).font(.system(size: 13.5)).foregroundStyle(Theme.textDim).lineLimit(1).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
        Button("关闭") { show(nil) }.font(.system(size: 14.5)).foregroundStyle(Theme.accent).buttonStyle(PressFade())
      }.padding(.horizontal, 14).padding(.vertical, 8)
      if let patch {
        if patch.isEmpty { Text("没有可显示的差异。").font(.system(size: 14.5)).foregroundStyle(Theme.textDim).padding(28).frame(maxWidth: .infinity) }
        else {
          ScrollView { view(patch, of: shown.path) }
        }
      } else { ProgressView().tint(Theme.accent).padding(20).frame(maxWidth: .infinity) }
    }
    .background(Theme.surface)
  }

  private func view(_ patch: String, of path: String) -> DiffView {
    var view = DiffView(patch: patch, limit: .max)
    let lines = patch.split(separator: "\n", omittingEmptySubsequences: false)
    view.name = ProjectPath.name(path)
    view.additions = lines.count { $0.hasPrefix("+") && !$0.hasPrefix("+++") }
    view.deletions = lines.count { $0.hasPrefix("-") && !$0.hasPrefix("---") }
    return view
  }

  private func commitBar(_ staged: Bool) -> some View {
    let ready = staged && canChange && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return HStack(alignment: .bottom, spacing: 8) {
      if typing {
        Button { typing = false } label: { Sym("chevron.down", 17, .semibold).foregroundStyle(Theme.textDim).frame(width: 40, height: 40).background(Theme.surfaceRaised, in: Circle()) }
          .buttonStyle(PressFade(to: 0.7)).accessibilityLabel("收起键盘")
      }
      TextField("", text: $message, prompt: Text(staged ? "提交信息" : "先暂存一些改动").foregroundStyle(Theme.textFaint), axis: .vertical)
        .font(.system(size: 15.5)).foregroundStyle(Theme.text).lineLimit(1...4).focused($typing).disabled(!staged || busy)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      Button { commit() } label: {
        Group { if busy { ProgressView().tint(Theme.onAccent) } else { Text("提交").font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.onAccent) } }
          .padding(.horizontal, 18).padding(.vertical, 11).background(ready ? Theme.accent : Theme.pressed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      }.buttonStyle(PressFade(to: 0.7)).disabled(!ready)
    }
    .padding(10)
    .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
    .background(Theme.bg)
  }

  private func show(_ next: GitState.Change.ID?) {
    shown = next
    patch = nil
    // Replies identify the file only. Let its previous patch arrive before asking for another side.
    let previous = reading
    previous?.cancel()
    guard let next else { return }
    reading = Task {
      await previous?.value
      guard !Task.isCancelled else { return }
      do {
        let result = try await computer.diff(sid, next.path, staged: next.staged)
        if !Task.isCancelled { patch = result }
      } catch {
        if !Task.isCancelled { shown = nil; failure = Failure(text: "读取 diff 失败：\(Words.error(error))") }
      }
    }
  }

  private func load() async {
    guard !loading else { return }
    loading = true
    defer { loading = false }
    do {
      let current = try await computer.git(sid)
      guard !Task.isCancelled else { return }
      state = current
      problem = nil
      if let shown { show(current.changes.contains { $0.id == shown } ? shown : nil) }
    } catch {
      guard !Task.isCancelled else { return }
      show(nil)
      problem = "读取失败：\(Words.error(error))"
    }
  }
  private func act(_ failed: String, _ work: @escaping @MainActor () async throws -> Void) {
    guard canChange else { return }
    busy = true
    Task {
      defer { busy = false }
      do { try await work(); Haptics.light() } catch { failure = Failure(text: "\(failed)：\(Words.error(error))") }
      await load()
    }
  }
  private func commit() {
    guard canChange else { return }
    busy = true
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    Task {
      defer { busy = false }
      do { let detail = try await computer.commit(sid, text); message = ""; Haptics.success(); model.say("已提交 \(detail ?? "")") } catch { failure = Failure(text: "提交失败：\(Words.error(error))") }
      await load()
    }
  }
}
