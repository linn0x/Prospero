import PhotosUI
import ProsperoKit
import SwiftUI

/// What makes a conversation an assistant's and not a coding one (`assistant` of the old `ChatView`).
struct BotChat: Equatable {
  var name: String
  /// The title of a conversation of this app: a reminder's own instruction is not shown in it.
  var title: String?
  /// Nothing was said yet: the quick phrases are offered above the field.
  var quick = false
}

/// One line of an assistant's conversation: only what is meant for the reader
/// (`lib/assistant-conversation.ts`). The steps, the thinking and what was let through by itself stay out.
enum BotLine: Identifiable, Equatable {
  /// What the user said, or something that waits for the user.
  case item(ChatLog.Item)
  /// The answer of a turn that is over, or a sentence that says why there is none.
  case reply(id: String, text: String)

  var id: String { switch self { case .item(let item): item.id; case .reply(let id, _): id } }
  var waits: Bool { if case .item(let item) = self, case .user = item.body { false } else if case .item = self { true } else { false } }

  static func lines(_ items: [ChatLog.Item], title: String?) -> [BotLine] {
    var lines: [BotLine] = []
    var answer: ChatLog.Item?, last: ChatLog.Item?, failure: String?, pending = false
    func text(_ item: ChatLog.Item) -> String { if case .assistant(let reply) = item.body { reply.text } else { "" } }
    for item in items where item.agentId == nil {
      switch item.body {
      case .user(let said, _): if !reminder(said, title) { lines.append(.item(item)) }
      case .permission(let it): if it.isOpen { lines.append(.item(item)); pending = true }
      case .question(let it): if it.isOpen { lines.append(.item(item)); pending = true }
      case .assistant(let reply):
        if reply.phase == "commentary" || reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
        if reply.phase == "final_answer" { answer = item }
        last = item
      case .error: failure = item.id
      case .turnEnd(let finish):
        // Some agents send the answer without a phase, under the id the end of the turn names.
        let final = answer ?? (last?.msgId == item.msgId ? last : nil), how = finish ?? ""
        let stopped = ["interrupted", "cancelled", "canceled"].contains(how)
        if let final, !stopped, !["failed", "error"].contains(how) { lines.append(.reply(id: final.id, text: text(final))) }
        else if !pending { lines.append(.reply(id: item.id, text: stopped ? "已停止回复。" : "这次没能完成，请稍后重试。")) }
        answer = nil; last = nil; failure = nil; pending = false
      default: break
      }
    }
    if let failure, !pending { lines.append(.reply(id: failure, text: "暂时无法回复，请稍后重试。")) }
    return lines
  }

  /// A scheduled task opens a conversation named after it and speaks first; that instruction is not the user's.
  private static func reminder(_ text: String, _ title: String?) -> Bool {
    guard let title, title.hasPrefix("⏰ "), let found = text.firstMatch(of: /^\[后台任务: ([^\r\n]+)\]\r?\n/) else { return false }
    let name = String(found.1)
    return String(title.dropFirst(2)) == String(name.prefix(28)) + (name.count > 28 ? "…" : "")
  }
}

/// Where a message to an assistant is written (`components/bots/BotComposerBar.tsx`): a round button for pictures and
/// a capsule field that holds the voice key while it is empty and the send key once something is in it.
struct BotComposer: View {
  var sid: String
  var name: String
  var quick: Bool
  var send: (String, [Computer.Picture]) -> Void
  @Environment(AppModel.self) private var model
  @State private var text = ""
  @State private var pictures: [Composer.Picture] = []
  @State private var picked: [PhotosPickerItem] = []
  @State private var picking = false
  @State private var keyboard = false
  @FocusState private var focused: Bool

  static let phrases = ["梳理今天的安排", "总结最近的会议"]
  static let most = 4

  private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if quick, text.isEmpty, pictures.isEmpty {
        Flow(spacing: 6) {
          ForEach(Self.phrases, id: \.self) { phrase in
            Button { text = phrase } label: {
              Text(phrase).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.text).padding(.horizontal, 14).frame(minHeight: 44)
                .background(Theme.surface, in: Capsule()).overlay { Capsule().strokeBorder(Theme.border, lineWidth: Theme.hairline) }
            }.buttonStyle(PressFade(to: 0.72)).accessibilityLabel("填入「\(phrase)」")
          }
        }
      }
      if !pictures.isEmpty { strip }
      HStack(alignment: .bottom, spacing: 8) {
        Button { focused = false; picking = true } label: {
          Image(systemName: "photo").font(.system(size: 17.5, weight: .medium)).foregroundStyle(Theme.textDim).frame(width: 44, height: 44).background(Theme.surfaceRaised, in: Circle())
        }.buttonStyle(PressFade(to: 0.72)).accessibilityLabel("添加图片")
        HStack(alignment: .bottom, spacing: 0) {
          TextField("", text: $text, prompt: Text("给 \(name) 发消息").foregroundStyle(Theme.textFaint), axis: .vertical)
            .lineLimit(1...6).focused($focused)
            .font(.system(size: 17)).lineHeight(.exact(points: 22)).foregroundStyle(Theme.text).tint(BotTheme.accent)
            .padding(.vertical, 11).frame(maxWidth: .infinity)
          if !trimmed.isEmpty || !pictures.isEmpty {
            Button(action: deliver) {
              Image(systemName: "arrow.up").font(.system(size: 16.5, weight: .bold)).foregroundStyle(BotTheme.onAccent).frame(width: 32, height: 32).background(BotTheme.accent, in: Circle())
                .contentShape(Circle().inset(by: -5))
            }.buttonStyle(PressFade(to: 0.72)).padding(3).padding(.bottom, 3).accessibilityLabel("发送")
          } else {
            VoiceButton { spoken in text = Speech.append(spoken, to: text) }.padding(.bottom, 2)
          }
        }
        .padding(.leading, 14).padding(.trailing, 2).frame(minHeight: 44)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
      }
    }
    .frame(maxWidth: 880).frame(maxWidth: .infinity)
    .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, keyboard ? 34 : 0)
    .background { Theme.bg.ignoresSafeArea(.all, edges: .bottom) }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboard = true }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
    .photosPicker(isPresented: $picking, selection: $picked, maxSelectionCount: max(1, Self.most - pictures.count), matching: .images)
    .onChange(of: picked) { _, items in
      guard !items.isEmpty else { return }
      picked = []
      Task {
        for item in items where pictures.count < Self.most {
          if let data = try? await item.loadTransferable(type: Data.self), let made = await Composer.prepare(data) { pictures.append(made) } else { model.say("有图片无法使用") }
        }
      }
    }
    .onAppear { text = model.draft(sid) }
    .onChange(of: text) { _, now in if now.count > 8000 { text = String(now.prefix(8000)) } else { model.setDraft(sid, now) } }
  }

  private var strip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(Array(pictures.enumerated()), id: \.element.id) { index, picture in
          Image(uiImage: picture.thumb).resizable().scaledToFill().frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .topTrailing) {
              Button { pictures.removeAll { $0.id == picture.id } } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white).frame(width: 18, height: 18).background(.black.opacity(0.7), in: Circle())
                  .contentShape(Circle().inset(by: -10))
              }.buttonStyle(.plain).offset(x: 4, y: -4).accessibilityLabel("移除第 \(index + 1) 张图片")
            }
        }
      }.padding(.top, 4).padding(.trailing, 4)
    }
  }

  private func deliver() {
    guard !trimmed.isEmpty || !pictures.isEmpty else { return }
    Haptics.light()
    send(trimmed, pictures.map(\.picture))
    text = ""; pictures = []
  }
}
