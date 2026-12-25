import ProsperoKit
import SwiftUI

/// What was typed on the memory page. It stays until it is saved or given up.
struct BotMemory {
  struct Card: Equatable { var id, category, content: String }
  struct File: Equatable { var key, scope: String; var label, saved, text: String; var chat: (id: String, name: String)?; var user: (id: String, name: String)?
    var isNew = false
    /// The label it was read with.
    var named: String?
    var isChanged: Bool { isNew ? !text.isEmpty : text != saved || named.map { $0 != label } == true }
    static func == (a: Self, b: Self) -> Bool { a.key == b.key && a.text == b.text && a.saved == b.saved && a.label == b.label && a.named == b.named && a.isNew == b.isNew }
  }
  var shelf = false
  var category = "", query = "", text = "", kind = "preference"
  var pinned = false
  var card: Card?
  var files: [BotMemoryEntry]?
  var file: File?
}

struct BotMemoryPage: View {
  @Bindable var room: BotRoom
  let bot: Bot
  private var notes: Int { bot.memoryItems.count { !$0.archived } }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      PageHeader(title: L("Memory", "长期记忆"), about: L("\(bot.name) reads this before it answers, in every conversation.", "\(bot.name) 在每个对话里回答前都会参考这些内容。")) {
        Segments(value: $room.memory.shelf, options: [(false, L("Notes", "条目") + (notes > 0 ? " \(notes)" : "")), (true, L("Files", "文件"))]).frame(width: 170)
      }
      if room.memory.shelf { MemoryFiles(room: room, bot: bot) } else { MemoryNotes(room: room, bot: bot) }
    }
  }
}

private struct MemoryNotes: View {
  @Bindable var room: BotRoom
  let bot: Bot
  private var kinds: [(String, String)] { BotMemoryItem.categories.map { ($0, BotWords.category($0)) } }

  var body: some View {
    let live = bot.memoryItems.filter { !$0.archived }, gone = bot.memoryItems.filter(\.archived), memory = room.memory
    let words = memory.query.trimmingCharacters(in: .whitespaces)
    let shown = live.filter { (memory.category.isEmpty || $0.category == memory.category) && (words.isEmpty || $0.content.localizedCaseInsensitiveContains(words) || BotWords.category($0.category).localizedCaseInsensitiveContains(words)) }
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 8) {
        Choice(value: $room.memory.kind, options: kinds, width: 120, name: L("Category", "类别"))
        Field(name: L("New note", "新条目"), text: $room.memory.text, prompt: L("Something to remember", "想让它记住的内容"), limit: 4000)
        PlainIcon(icon: memory.pinned ? "pin-off" : "pin", name: memory.pinned ? L("Do Not Pin the New Note", "新条目不置顶") : L("Pin the New Note", "置顶新条目")) { room.memory.pinned.toggle() }
        Button { add() } label: { IconLabel(L("Add", "添加"), "plus") }.buttonStyle(PillStyle(prominent: true)).disabled(room.busy != nil || memory.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction)
      }
      if live.count > 4 {
        HStack(spacing: 8) {
          Choice(value: $room.memory.category, options: [("", L("All", "全部") + " \(live.count)")] + kinds.compactMap { kind in let count = live.count { $0.category == kind.0 }; return count > 0 ? (kind.0, "\(kind.1) \(count)") : nil }, width: 150, name: L("Show", "显示"))
          Field(name: L("Search memory", "搜索记忆"), text: $room.memory.query, prompt: L("Search", "搜索"), clears: true)
        }
      }
      if shown.isEmpty { Empty(icon: "brain", title: live.isEmpty ? L("Nothing remembered yet", "还没有记住任何内容") : L("No matching notes", "没有匹配的条目"), about: live.isEmpty ? L("It also remembers by itself what you tell it in a conversation.", "对话中提到的重要信息，它也会自动记住。") : "") }
      else { Section { ForEach(shown) { row($0) } } }
      if !gone.isEmpty {
        Section(L("Recently removed", "最近移除")) {
          ForEach(gone.prefix(5)) { item in
            SettingRow(title: item.content) { Button(L("Restore", "恢复")) { room.act("memory", "memory.item.restore", ["itemId": .string(item.id)]) }.buttonStyle(PillStyle(small: true)).disabled(room.busy != nil).accessibilityLabel(L("Restore ", "恢复 ") + item.content) }
          }
        }
      }
    }
  }
  private func add() {
    let text = room.memory.text.trimmingCharacters(in: .whitespacesAndNewlines)
    room.act("memory", "memory.item.add", ["category": .string(room.memory.kind), "content": .string(text), "scope": "global", "pinned": .bool(room.memory.pinned), "source": "manual"]) { [room] _ in if room.memory.text.trimmingCharacters(in: .whitespacesAndNewlines) == text { room.memory.text = "" } }
  }
  @ViewBuilder private func row(_ item: BotMemoryItem) -> some View {
    Row {
      if let card = room.memory.card, card.id == item.id {
        VStack(alignment: .leading, spacing: 10) {
          LongField(name: L("Note", "条目内容"), text: Binding { room.memory.card?.content ?? "" } set: { room.memory.card?.content = $0 }, height: 80)
          HStack(spacing: 8) {
            Choice(value: Binding { card.category } set: { room.memory.card?.category = $0 }, options: kinds, width: 120, name: L("Category", "类别"))
            Spacer()
            Button(L("Cancel", "取消")) { room.memory.card = nil }.buttonStyle(PillStyle(small: true))
            Button(L("Save", "保存")) { room.act("memory", "memory.item.update", ["itemId": .string(item.id), "category": .string(card.category), "content": .string(card.content.trimmingCharacters(in: .whitespacesAndNewlines))]) { [room] _ in room.memory.card = nil } }
              .buttonStyle(PillStyle(prominent: true, small: true)).disabled(room.busy != nil || card.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }.padding(.vertical, 4)
      } else {
        HStack(alignment: .top, spacing: 10) {
          VStack(alignment: .leading, spacing: 4) {
            Text(item.content).font(.ui(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(([BotWords.category(item.category)] + (item.source == "auto" ? [L("learned by itself", "自动记录")] : []) + (item.pinned ? [L("pinned", "已置顶")] : [])).joined(separator: " · ")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted))
          }
          Spacer(minLength: 0)
          HStack(spacing: 2) {
            PlainIcon(icon: item.pinned ? "pin-off" : "pin", name: (item.pinned ? L("Unpin ", "取消置顶 ") : L("Pin ", "置顶 ")) + item.content) { room.act("memory", "memory.item.update", ["itemId": .string(item.id), "pinned": .bool(!item.pinned)]) }
            PlainIcon(icon: "pencil", name: L("Edit ", "编辑 ") + item.content) { DispatchQueue.main.async { room.memory.card = .init(id: item.id, category: item.category, content: item.content) } }
            PlainIcon(icon: "trash-2", name: L("Remove ", "移除 ") + item.content) { room.act("memory", "memory.item.delete", ["itemId": .string(item.id)]) }
          }.disabled(room.busy != nil)
        }
      }
    }
  }
}

/// The memory as Markdown: one for all, others for a chat or a person.
private struct MemoryFiles: View {
  @Bindable var room: BotRoom
  let bot: Bot
  @State private var adding = false
  @State private var query = ""
  @State private var scope = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let file = room.memory.file { editor(file) }
      else if adding { NewFile(room: room, bot: bot) { adding = false } }
      else if let files = room.memory.files {
        let scopes = ["global", "chat", "user", "member"].filter { kind in files.contains { $0.scope == kind } }
        let found = files.filter { entry in (scope.isEmpty || entry.scope == scope) && (query.isEmpty || [name(entry), entry.preview, entry.key].contains { $0.localizedCaseInsensitiveContains(query) }) }
        HStack(spacing: 8) {
          if scopes.count > 1 { Choice(value: $scope, options: [("", L("All", "全部") + " \(files.count)")] + scopes.map { kind in (kind, "\(kind == "global" ? L("For everything", "全局") : BotWords.scope(kind)) \(files.count { $0.scope == kind })") }, width: 150, name: L("Kind of memory", "记忆范围")) }
          if files.count > 1 { Field(name: L("Search files", "搜索文件"), text: $query, prompt: L("Search", "搜索"), limit: 200, clears: true) } else { Spacer() }
          PlainIcon(icon: "refresh-cw", name: L("Refresh Files", "刷新文件")) { Task { await list() } }
        }
        if found.isEmpty { Text(L("No matching files", "没有匹配的文件")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) }
        Section {
          ForEach(found) { entry in
            Row {
              Button { open(entry) } label: {
                HStack(spacing: 10) {
                  Image(nsImage: Icon.image("file-text", 15)).foregroundStyle(Color(Theme.muted))
                  VStack(alignment: .leading, spacing: 3) {
                    Text(name(entry)).font(.ui(size: 13, weight: .medium))
                    Text(entry.hasContent ? entry.preview.replacingOccurrences(of: "\n", with: " ") : L("Empty", "空")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1)
                  }
                  Spacer(minLength: 0)
                  if entry.scope != "global" { Tag(text: BotWords.scope(entry.scope)) }
                  Image(nsImage: Icon.image("chevron-right", 14)).foregroundStyle(Color(Theme.muted))
                }.contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityLabel(name(entry))
            }
          }
        }
        if bot.feishu.enabled || files.count > 1 { Button { adding = true } label: { IconLabel(L("For a Chat or Person…", "为群聊或个人新建…"), "plus") }.buttonStyle(PillStyle()) }
      } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(40) }
    }.task(id: bot.id) { await list() }
  }
  private func name(_ entry: BotMemoryEntry) -> String { entry.scope == "global" ? L("For everything", "全局记忆") : entry.label }
  private func list() async {
    do { room.memory.files = try await room.app.bots.act("memory.list", bot.id).memories ?? [] } catch { room.note = .init(kind: .error, text: describe(error)) }
  }
  private func open(_ entry: BotMemoryEntry) {
    room.act("memory", "memory.entry.read", ["key": .string(entry.key)]) { [room] result in
      guard let found = result.memory else { return }
      room.memory.file = .init(key: found.key, scope: found.scope, label: name(entry), saved: found.content, text: found.content, chat: entry.chatId.map { ($0, entry.chatName ?? "") }, user: entry.userId.map { ($0, entry.userName ?? "") }, named: name(entry))
    }
  }

  @ViewBuilder private func editor(_ file: BotMemory.File) -> some View {
    let size = file.text.utf8.count, limit = 256 * 1024
    HStack(spacing: 8) {
      PlainIcon(icon: "arrow-left", name: L("All Files", "返回文件列表")) {
        guard file.isChanged else { room.memory.file = nil; return }
        room.app.confirm(L("Give up your changes?", "放弃修改？"), L("What you wrote in “\(file.label)” is not saved.", "「\(file.label)」中的修改还没有保存。"), L("Give Up", "放弃")) { room.memory.file = nil }
      }
      if file.scope == "global" { Text(file.label).font(.ui(size: 14, weight: .medium)).lineLimit(1) }
      else { Field(name: L("Name of the file", "显示名称"), text: Binding { room.memory.file?.label ?? "" } set: { room.memory.file?.label = $0 }, limit: 120).frame(maxWidth: 260) }
      Spacer()
      if !file.isNew {
        Button(file.scope == "global" ? L("Clear…", "清空…") : L("Delete…", "删除…")) {
          room.app.confirm(file.scope == "global" ? L("Clear the memory for everything?", "清空全局记忆？") : L("Delete “\(file.label)”?", "删除「\(file.label)」？"), L("This cannot be undone.", "此操作无法撤销。"), file.scope == "global" ? L("Clear", "清空") : L("Delete", "删除")) {
            room.act("memory", "memory.entry.delete", ["key": .string(file.key)]) { _ in room.memory.file = nil; Task { await list() } }
          }
        }.buttonStyle(PillStyle(small: true))
      }
      Button(L("Save", "保存")) { save(file) }.keyboardShortcut("s").buttonStyle(PillStyle(prominent: true, small: true)).disabled(!file.isChanged || size > limit || file.label.trimmingCharacters(in: .whitespaces).isEmpty)
    }.disabled(room.busy != nil)
    LongField(name: L("Memory text", "记忆内容"), text: Binding { room.memory.file?.text ?? "" } set: { room.memory.file?.text = $0 }, height: 420)
    if size > limit { FormError(text: L("Too long: 256 KB at most.", "太长了，上限 256 KB。")) }
  }
  private func save(_ file: BotMemory.File) {
    room.act("memory", "memory.entry.write", ["key": .string(file.key), "content": .string(file.text), "label": file.scope == "global" ? nil : .string(file.label),
      "chatId": file.chat.map { .string($0.id) }, "chatName": file.chat.flatMap { $0.name.isEmpty ? nil : .string($0.name) }, "userId": file.user.map { .string($0.id) }, "userName": file.user.flatMap { $0.name.isEmpty ? nil : .string($0.name) }], notice: L("Saved. It applies from the next message.", "已保存，下一条消息开始生效。")) { [room] _ in
      // What was typed since is not saved yet.
      room.memory.file?.saved = file.text
      room.memory.file?.named = file.label
      room.memory.file?.isNew = false
      Task { await list() }
    }
  }
}

private struct NewFile: View {
  let room: BotRoom
  let bot: Bot
  let close: () -> Void
  @State private var scope = "chat"
  @State private var chat = ""
  @State private var user = ""
  @State private var name = ""

  private static func clean(_ id: String) -> String { id.trimmingCharacters(in: .whitespacesAndNewlines).filter { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) } }
  private var key: String { scope == "chat" ? "chat:" + Self.clean(chat) : scope == "user" ? "user:" + Self.clean(user) : "member:\(Self.clean(chat)):\(Self.clean(user))" }
  private var ready: Bool { (scope == "user" || !Self.clean(chat).isEmpty) && (scope == "chat" || !Self.clean(user).isEmpty) }
  private var chats: [(String, String)] {
    var seen = Set<String>()
    return (bot.threads.compactMap { thread in thread.isGroup ? thread.feishuChatId.map { ($0, thread.chatName ?? thread.title) } : nil } + bot.feishuStatus.recentSenders.compactMap { sender in sender.lastChatName.flatMap { name in sender.lastChatId.map { ($0, name) } } }).filter { seen.insert($0.0).inserted }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Segments(value: $scope, options: [("chat", BotWords.scope("chat")), ("user", BotWords.scope("user")), ("member", BotWords.scope("member"))])
      if scope != "user" {
        if !chats.isEmpty { FormField(L("Known groups", "已知群聊")) { Choice(value: $chat, options: [("", L("Choose…", "选择…"))] + chats, name: L("Known groups", "已知群聊")) } }
        FormField(L("Chat ID", "群聊 ID")) { Field(name: L("Chat ID", "群聊 ID"), text: $chat, prompt: "oc_…", mono: true, limit: 200) }
      }
      if scope != "chat" { FormField("Open ID") { Field(name: "Open ID", text: $user, prompt: "ou_…", mono: true, limit: 200) } }
      FormField(L("Name", "名称")) { Field(name: L("Name", "名称"), text: $name, prompt: L("Optional", "可不填"), limit: 120) }
      HStack { Spacer(); Button(L("Cancel", "取消"), action: close).buttonStyle(PillStyle()); Button(L("Continue", "继续"), action: go).buttonStyle(PillStyle(prominent: true)).disabled(!ready || room.busy != nil) }
    }.card(16)
  }
  /// One that there is already is opened, never emptied.
  private func go() {
    let key = self.key
    let known = room.memory.files?.first { $0.key == key }, given = name.trimmingCharacters(in: .whitespaces), group = chats.first { $0.0 == chat }?.1
    let label = given.isEmpty ? known?.label ?? (scope == "chat" ? group : bot.speaker(user)) ?? key : given
    let file = BotMemory.File(key: key, scope: scope, label: label, saved: "", text: "", chat: scope == "user" ? nil : (chat, scope == "chat" ? label : group ?? ""), user: scope == "chat" ? nil : (user, label), isNew: true)
    guard known != nil else { room.memory.file = file; return close() }
    room.act("memory", "memory.entry.read", ["key": .string(key)]) { [room] result in
      var file = file
      file.saved = result.memory?.content ?? ""; file.text = file.saved; file.isNew = false
      room.memory.file = file
      close()
    }
  }
}
