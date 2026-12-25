import ProsperoKit
import SwiftUI

/// What an assistant keeps in mind in every conversation.
struct BotMemoryPage: View {
  var desk: BotDesk
  var bot: Bot
  @State private var search = ""
  @State private var category = ""
  @State private var editing: Note?

  struct Note: Identifiable {
    var id = UUID()
    var item: String?
    var category = "preference", content = ""
    var pinned = false
  }

  var body: some View {
    let live = bot.memoryItems.filter { !$0.archived }, gone = bot.memoryItems.filter(\.archived)
    let shown = live.filter { item in
      (category.isEmpty || item.category == category) && (search.isEmpty || [item.content, item.scope, BotWords.category(item.category)].contains { $0.localizedCaseInsensitiveContains(search) })
    }
    List {
      Section {
        ForEach(shown) { row($0) }
        if shown.isEmpty { Text(live.isEmpty ? "还没有记住任何内容。对话中提到的重要信息，它也会自动记住。" : "暂无匹配的记忆").foregroundStyle(.secondary) }
      }
      if !gone.isEmpty {
        Section("最近移除") {
          ForEach(gone.prefix(5)) { item in
            HStack {
              Text(item.content).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
              Spacer(minLength: 8)
              Button("恢复") { desk.act("memory.item.restore", ["itemId": .string(item.id)]) }.buttonStyle(.borderless).accessibilityLabel("恢复 " + item.content)
            }
          }
        }
      }
      Section { NavigationLink("Markdown 记忆文档") { BotMemoryDocs(desk: desk) } }
    }
    .navigationTitle("长期记忆")
    .searchable(text: $search, prompt: "搜索记忆内容或分类…")
    .toolbar {
      ToolbarItemGroup(placement: .confirmationAction) {
        Menu("分类", systemImage: "line.3.horizontal.decrease") {
          Picker("分类", selection: $category) {
            Text("全部 (\(live.count))").tag("")
            ForEach(BotMemoryItem.categories, id: \.self) { kind in Text("\(BotWords.category(kind)) (\(live.count { $0.category == kind }))").tag(kind) }
          }
        }
        Button("记住", systemImage: "plus") { editing = Note() }
      }
    }
    .sheet(item: $editing) { BotNoteSheet(desk: desk, note: $0) }
  }

  private func row(_ item: BotMemoryItem) -> some View {
    Button { editing = Note(item: item.id, category: item.category, content: item.content, pinned: item.pinned) } label: {
      VStack(alignment: .leading, spacing: 3) {
        Text(item.content).foregroundStyle(.primary)
        Text(([BotWords.category(item.category)] + (item.source == "auto" ? ["自动记录"] : []) + (item.pinned ? ["置顶"] : [])).joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .swipeActions(edge: .leading) {
      Button(item.pinned ? "取消置顶" : "置顶", systemImage: item.pinned ? "pin.slash" : "pin") { desk.act("memory.item.update", ["itemId": .string(item.id), "pinned": .bool(!item.pinned)]) }.tint(.orange)
    }
    .swipeActions(edge: .trailing) { Button("移除", systemImage: "trash") { desk.act("memory.item.delete", ["itemId": .string(item.id)]) }.tint(.red) }
  }
}

/// One thing to remember, new or changed.
private struct BotNoteSheet: View {
  var desk: BotDesk
  @State var note: BotMemoryPage.Note
  @State private var busy = false
  @State private var problem: String?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let text = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
    NavigationStack {
      Form {
        Section {
          TextField("例如：回答先给结论，代码保持极简…", text: $note.content, axis: .vertical).lineLimit(3...10)
        } footer: { if let problem { Text(problem).foregroundStyle(.red) } }
        Section {
          Picker("分类", selection: $note.category) { ForEach(BotMemoryItem.categories, id: \.self) { Text(BotWords.category($0)).tag($0) } }
          Toggle("置顶", isOn: $note.pinned)
        }
      }
      .navigationTitle(note.item == nil ? "记住一条新信息" : "编辑记忆").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button(note.item == nil ? "记住" : "保存") { save(text) }.disabled(busy || text.isEmpty || text.count > 4000) }
      }
    }
    .presentationDetents([.medium, .large])
  }
  private func save(_ text: String) {
    busy = true; problem = nil
    Task {
      do {
        if let item = note.item { try await desk.send("memory.item.update", ["itemId": .string(item), "category": .string(note.category), "content": .string(text), "pinned": .bool(note.pinned)]) }
        else { try await desk.send("memory.item.add", ["category": .string(note.category), "content": .string(text), "scope": "global", "pinned": .bool(note.pinned), "source": "manual"]) }
        Haptics.success()
        dismiss()
      } catch { problem = Words.error(error); busy = false }
    }
  }
}

/// The memory as Markdown: one for everything, others for a chat or a person.
private struct BotMemoryDocs: View {
  var desk: BotDesk
  @State private var files: [BotMemoryEntry]?
  @State private var problem: String?

  var body: some View {
    List {
      if let files {
        ForEach(["global", "chat", "user", "member"], id: \.self) { scope in
          let found = files.filter { $0.scope == scope }
          if !found.isEmpty {
            Section(BotWords.scope(scope)) {
              ForEach(found) { entry in
                NavigationLink { BotMemoryDoc(desk: desk, entry: entry) { await load() } } label: {
                  VStack(alignment: .leading, spacing: 3) {
                    Text(entry.scope == "global" ? "全局记忆" : entry.label)
                    Text(entry.hasContent ? entry.preview.replacingOccurrences(of: "\n", with: " ") : "空").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                  }
                }
              }
            }
          }
        }
      } else if let problem { Text(problem).foregroundStyle(.red) }
      else { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
    }
    .navigationTitle("Markdown 记忆文档")
    .refreshable { await load() }
    .task { await load() }
  }
  private func load() async {
    do { files = try await desk.send("memory.list").memories ?? []; problem = nil } catch { if files == nil { problem = Words.error(error) } }
  }
}

private struct BotMemoryDoc: View {
  var desk: BotDesk
  var entry: BotMemoryEntry
  var changed: () async -> Void
  @State private var saved: String?
  @State private var text = ""
  @State private var leaving = false
  @State private var removing = false
  @State private var busy = false
  @State private var failure: Failure?
  @Environment(\.dismiss) private var dismiss

  private var isGlobal: Bool { entry.scope == "global" }
  private var dirty: Bool { saved != nil && text != saved }

  var body: some View {
    Group {
      if saved == nil { ProgressView() }
      else { TextEditor(text: $text).font(.callout.monospaced()).autocorrectionDisabled().padding(.horizontal, 12).overlay(alignment: .topLeading) { if text.isEmpty { Text("# 长期记忆 Markdown…").font(.callout.monospaced()).foregroundStyle(.tertiary).padding(.horizontal, 17).padding(.top, 8).allowsHitTesting(false) } } }
    }
    .navigationTitle(isGlobal ? "全局记忆" : entry.label).navigationBarTitleDisplayMode(.inline)
    // What was typed is lost only after the user says so.
    .navigationBarBackButtonHidden(dirty).interactiveDismissDisabled(dirty)
    .toolbar {
      if dirty { ToolbarItem(placement: .cancellationAction) { Button("返回", systemImage: "chevron.backward") { leaving = true } } }
      ToolbarItemGroup(placement: .confirmationAction) {
        if entry.hasContent || saved?.isEmpty == false { Button(isGlobal ? "清空" : "删除", systemImage: "trash") { removing = true }.disabled(busy) }
        Button("保存文档", action: save).disabled(busy || !dirty || text.utf8.count > 256 << 10)
      }
    }
    .confirmationDialog("放弃未保存修改", isPresented: $leaving, titleVisibility: .visible) {
      Button("放弃", role: .destructive) { dismiss() }
      Button("继续编辑", role: .cancel) {}
    } message: { Text("当前记忆文档有未保存修改，确定放弃吗？") }
    .confirmationDialog(isGlobal ? "清空全局记忆？" : "删除作用域文档", isPresented: $removing, titleVisibility: .visible) {
      Button(isGlobal ? "清空" : "删除", role: .destructive) { run { try await desk.send("memory.entry.delete", ["key": .string(entry.key)]); await changed(); dismiss() } }
    } message: { Text(isGlobal ? "此操作无法撤销。" : "确定清空并删除该作用域的 Markdown 记忆吗？") }
    .failure($failure)
    .task {
      do { let found = try await desk.send("memory.entry.read", ["key": .string(entry.key)]).memory?.content ?? ""; text = found; saved = found }
      catch { failure = Failure(text: Words.error(error)) }
    }
  }

  private func save() {
    let now = text
    run {
      try await desk.send("memory.entry.write", ["key": .string(entry.key), "content": .string(now), "label": isGlobal ? nil : .string(entry.label),
        "chatId": entry.chatId.map(JSON.string), "chatName": entry.chatName.map(JSON.string), "userId": entry.userId.map(JSON.string), "userName": entry.userName.map(JSON.string)])
      // What was typed since is not saved yet.
      saved = now
      Haptics.success()
      await changed()
    }
  }
  private func run(_ work: @escaping () async throws -> Void) {
    busy = true
    Task { do { try await work() } catch { failure = Failure(text: Words.error(error)) }; busy = false }
  }
}
