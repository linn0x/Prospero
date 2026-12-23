import ProsperoKit
import SwiftUI

/// Links an older terminal to its agent conversation before it is archived or
/// resumed. Without the link the conversation cannot be continued from here.
struct LinkForm: View {
  let app: AppModel
  let session: Session
  let archiving: Bool
  /// nil cancels; otherwise the conversation to link, if one was chosen.
  let done: (_ go: Bool, _ conversation: String?) -> Void
  @State private var query = ""
  @State private var items: [Conversation] = []
  @State private var selected: String?
  @State private var loading = true
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(L("Which conversation is this?", "这个终端对应哪条对话？")).font(.title3.weight(.semibold))
      Text(L("Prospero does not know the conversation in “\(session.label)”. Choose it to be able to continue it later.",
        "Prospero 不知道「\(session.label)」里是哪条对话。选中它，以后才能接着聊。")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      TextField(L("Search titles, or paste an ID", "搜索标题，或粘贴对话 ID"), text: $query)
      List(items, selection: $selected) { item in
        VStack(alignment: .leading, spacing: 2) {
          Text(item.title).lineLimit(1)
          if let preview = item.preview { Text(preview.prefix(160)).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
        }.padding(.vertical, 2)
      }
      .frame(height: 220)
      .overlay {
        if loading { ProgressView().controlSize(.small) } else if items.isEmpty { Text(error ?? L("No conversation found", "没有找到对话")).foregroundStyle(.secondary) }
      }
      HStack {
        Button(L("Cancel", "取消")) { done(false, nil) }.keyboardShortcut(.cancelAction)
        Spacer()
        Button(archiving ? L("Archive Without It", "不关联，直接归档") : L("Resume Without It", "不关联，直接恢复")) { done(true, nil) }
        Button(archiving ? L("Link and Archive", "关联并归档") : L("Link and Resume", "关联并恢复")) { done(true, selected) }
          .keyboardShortcut(.defaultAction).disabled(selected == nil)
      }
    }
    .padding(20)
    .frame(width: 480)
    .task(id: query) {
      if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
      guard !Task.isCancelled, let client = app.store.client else { loading = false; return }
      loading = true
      do { items = try await client.conversations(for: session.id, matching: query); error = nil }
      catch { if Task.isCancelled { return }; items = []; self.error = error.localizedDescription }
      if !items.contains(where: { $0.id == selected }) { selected = nil }
      loading = false
    }
  }
}
