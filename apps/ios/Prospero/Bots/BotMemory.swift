import ProsperoKit
import SwiftUI

/// What an assistant keeps in mind in every conversation: the cards, one card's actions, the forms, and the Markdown files.
struct BotMemoryPage: View {
  var desk: BotDesk
  var bot: Bot
  var back: () -> Void
  @State private var route = Route.list
  @State private var query = ""
  @State private var filter = ""
  @State private var busy = false
  @State private var docs = Docs()
  @State private var leaving: Leave?

  enum Route: Hashable { case list, add, action(String), edit(String), markdown }
  /// The Markdown files and the one that is open.
  struct Docs {
    var entries: [BotMemoryEntry] = []
    var key = "global"
    var text = "", saved = ""
    var loading = false, saving = false
    /// Counts the requests, so that a late answer is not shown over a newer one.
    var turn = 0
    var dirty: Bool { text != saved }
  }
  struct Leave: Identifiable { var id = UUID(); var go: () -> Void }

  var body: some View {
    ScrollView {
      Group {
        switch route {
        case .list: list
        case .add: BotNoteForm(desk: desk, item: nil) { route = .list }
        case .edit(let id): BotNoteForm(desk: desk, item: bot.memoryItems.first { $0.id == id }) { route = .list }
        case .action(let id): action(bot.memoryItems.first { $0.id == id })
        case .markdown: markdown
        }
      }
      .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 24)
      .frame(maxWidth: 760).frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.interactively)
    .alert("放弃未保存修改", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }), presenting: leaving) { leave in
      Button("继续编辑", role: .cancel) {}
      Button("放弃", role: .destructive, action: leave.go)
    } message: { _ in Text("当前记忆文档有未保存修改，确定放弃吗？") }
  }

  private func work(_ job: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    Task { do { try await job() } catch { desk.model.say(Words.error(error)) }; busy = false }
  }

  // MARK: The cards

  private var list: some View {
    let live = bot.memoryItems.filter { !$0.archived }, gone = bot.memoryItems.filter(\.archived)
    let needle = query.trimmingCharacters(in: .whitespaces)
    let shown = live.filter { item in
      (filter.isEmpty || item.category == filter) && (needle.isEmpty || [item.content, item.scope, BotWords.category(item.category)].contains { $0.localizedCaseInsensitiveContains(needle) })
    }
    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        BotBack(title: "资料", action: back)
        Spacer()
        Button { openMarkdown() } label: { Text("高级文档").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(BotTheme.accent).padding(.vertical, 4).padding(.horizontal, 6) }.buttonStyle(PressFade(to: 0.72))
        Button { route = .add } label: { BotPrimaryLabel(text: "+ 记住") }.buttonStyle(PressFade(to: 0.72))
      }
      BotField(hint: "搜索记忆内容或分类…", text: $query).autocorrectionDisabled().textInputAutocapitalization(.never)
      BotChipRow {
        BotChip("全部 (\(live.count))", on: filter.isEmpty) { filter = "" }
        ForEach(BotMemoryItem.categories, id: \.self) { kind in BotChip(BotWords.category(kind), on: filter == kind) { filter = kind } }
      }
      if shown.isEmpty {
        VStack(spacing: 6) {
          Text("暂无匹配的记忆").botEmptyTitle()
          Text("点击右上角「+ 记住」添加长期偏好或规则。").botEmptySub()
        }.botEmptyCard()
      }
      ForEach(shown) { item in
        Button { route = .action(item.id) } label: {
          VStack(alignment: .leading, spacing: 6) {
            Text(BotWords.category(item.category) + (item.pinned ? " · 置顶" : "")).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(BotTheme.accent)
            Text(item.content).font(.system(size: 14.5)).lineSpacing(3.5).padding(.vertical, 1.75).foregroundStyle(Theme.text).multilineTextAlignment(.leading)
          }.botCard()
        }.buttonStyle(PressFade(to: 0.72))
      }
      if !gone.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("最近移除（点击恢复）").botMeta()
          ForEach(gone.prefix(5)) { item in
            Button { work { try await desk.send("memory.item.restore", ["itemId": .string(item.id)]) } } label: {
              HStack(spacing: 8) {
                Text(item.content).font(.system(size: 13.5)).foregroundStyle(Theme.textFaint).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text("恢复").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(BotTheme.accent)
              }.contentShape(Rectangle())
            }.buttonStyle(PressFade(to: 0.72)).disabled(busy).accessibilityLabel("恢复 " + item.content)
          }
        }.botCard()
      }
    }
  }

  @ViewBuilder private func action(_ item: BotMemoryItem?) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      BotBack(title: "返回记忆列表") { route = .list }
      if let item {
        Text(item.content).font(.system(size: 14.5)).lineSpacing(3.5).padding(.vertical, 1.75).foregroundStyle(Theme.text).botCard()
        BotAction(label: "编辑记忆内容", symbol: "pencil") { route = .edit(item.id) }
        BotAction(label: item.pinned ? "取消置顶" : "置顶该条记忆", symbol: "pin.fill") {
          work { try await desk.send("memory.item.update", ["itemId": .string(item.id), "pinned": .bool(!item.pinned)]); route = .list }
        }
        BotAction(label: "移除该条记忆", symbol: "trash", destructive: true) {
          work { try await desk.send("memory.item.delete", ["itemId": .string(item.id)]); route = .list }
        }
      } else {
        Text("该记忆条目已移除。").botEmptySub().botEmptyCard().padding(.top, 10)
      }
    }
  }

  // MARK: The Markdown files

  private func leave(_ go: @escaping () -> Void) { if docs.dirty { leaving = Leave(go: go) } else { go() } }

  private func openMarkdown() {
    route = .markdown
    docs.turn += 1
    let turn = docs.turn
    docs.loading = true
    Task {
      do {
        let entries = try await desk.send("memory.list").memories ?? []
        guard turn == docs.turn else { return }
        docs.entries = entries
        docs.key = entries.first { $0.key == "global" }?.key ?? entries.first?.key ?? "global"
        let text = try await desk.send("memory.entry.read", ["key": .string(docs.key)]).memory?.content ?? ""
        guard turn == docs.turn else { return }
        docs.text = text; docs.saved = text
      } catch { if turn == docs.turn { desk.model.say(Words.error(error)) } }
      if turn == docs.turn { docs.loading = false }
    }
  }
  private func read(_ key: String) {
    docs.turn += 1
    let turn = docs.turn
    docs.key = key; docs.loading = true
    Task {
      do {
        let text = try await desk.send("memory.entry.read", ["key": .string(key)]).memory?.content ?? ""
        guard turn == docs.turn else { return }
        docs.text = text; docs.saved = text
      } catch { if turn == docs.turn { desk.model.say(Words.error(error)) } }
      if turn == docs.turn { docs.loading = false }
    }
  }
  private func saveMarkdown() {
    guard !docs.saving else { return }
    docs.saving = true
    let key = docs.key, text = docs.text, entry = docs.entries.first { $0.key == key }
    Task {
      do {
        try await desk.send("memory.entry.write", ["key": .string(key), "content": .string(text), "label": entry.map { .string($0.label) },
          "chatId": entry?.chatId.map(JSON.string), "chatName": entry?.chatName.map(JSON.string), "userId": entry?.userId.map(JSON.string), "userName": entry?.userName.map(JSON.string)])
        // What was typed since is not saved yet.
        docs.saved = text
        if let entries = try await desk.send("memory.list").memories { docs.entries = entries }
        desk.model.say("已保存 Markdown 记忆")
      } catch { desk.model.say(Words.error(error)) }
      docs.saving = false
    }
  }

  @State private var removing = false
  private var markdown: some View {
    let entries = docs.entries.isEmpty ? [("global", "全局记忆")] : docs.entries.map { ($0.key, $0.label.isEmpty ? $0.key : $0.label) }
    return VStack(alignment: .leading, spacing: 10) {
      BotBack(title: "返回记忆列表") { leave { docs.text = docs.saved; route = .list } }
      BotChipRow { ForEach(entries, id: \.0) { key, label in BotChip(label, on: docs.key == key) { if key != docs.key { leave { read(key) } } } } }
      if docs.loading { ProgressView().tint(BotTheme.accent).frame(maxWidth: .infinity).padding(.vertical, 20) }
      else { BotTextBox(hint: "# 长期记忆 Markdown…", text: $docs.text, minHeight: 180).autocorrectionDisabled().textInputAutocapitalization(.never) }
      HStack(spacing: 10) {
        Button(action: saveMarkdown) { BotPrimaryLabel(text: docs.saving ? "保存中…" : "保存文档", wide: true) }.buttonStyle(PressFade(to: 0.72)).disabled(docs.saving || docs.loading)
        if docs.key != "global" {
          Button { removing = true } label: { Text("删除作用域").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.danger).padding(.vertical, 4).padding(.horizontal, 6) }.buttonStyle(PressFade(to: 0.72))
        }
      }
    }
    .alert("删除作用域文档", isPresented: $removing) {
      Button("取消", role: .cancel) {}
      Button("删除", role: .destructive) {
        let key = docs.key
        work {
          try await desk.send("memory.entry.delete", ["key": .string(key)])
          docs.entries = try await desk.send("memory.list").memories ?? []
          read("global")
          desk.model.say("已删除该记忆文档")
        }
      }
    } message: { Text("确定清空并删除该作用域的 Markdown 记忆吗？") }
  }
}

/// One thing to remember, new or changed.
private struct BotNoteForm: View {
  var desk: BotDesk
  var item: BotMemoryItem?
  var done: () -> Void
  @State private var category = "preference"
  @State private var content = ""
  @State private var busy = false

  var body: some View {
    let text = content.trimmingCharacters(in: .whitespacesAndNewlines), off = busy || text.isEmpty
    VStack(alignment: .leading, spacing: 10) {
      BotBack(title: "返回记忆列表", action: done)
      BotChipRow { ForEach(BotMemoryItem.categories, id: \.self) { kind in BotChip(BotWords.category(kind), on: category == kind) { category = kind } } }
      BotTextBox(hint: item == nil ? "例如：回答先给结论，代码保持极简…" : "记忆内容…", text: $content, minHeight: 84)
      Button { save(text) } label: { BotPrimaryLabel(text: busy ? "保存中…" : item == nil ? "记住" : "保存修改", wide: true) }.buttonStyle(PressFade(to: 0.72)).disabled(off).opacity(off ? 0.4 : 1)
    }
    .onAppear { if let item { category = item.category; content = item.content } }
  }

  private func save(_ text: String) {
    busy = true
    Task {
      do {
        if let item { try await desk.send("memory.item.update", ["itemId": .string(item.id), "category": .string(category), "content": .string(text)]); desk.model.say("已更新记忆") }
        else { try await desk.send("memory.item.add", ["category": .string(category), "content": .string(text), "scope": "global", "pinned": false, "source": "manual"]); desk.model.say("已记住") }
        done()
      } catch { desk.model.say(Words.error(error)) }
      busy = false
    }
  }
}
