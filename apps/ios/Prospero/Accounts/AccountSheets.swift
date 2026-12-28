import ProsperoKit
import SwiftUI

/// A question with one or more answers, as the old app's alerts.
struct AccountAsk: Identifiable {
  struct Choice: Identifiable { var id = UUID(); var label: String; var destructive = false; var run: @MainActor () -> Void }
  var id = UUID()
  var title: String
  var message = ""
  var choices: [Choice]
  init(title: String, message: String = "", choices: [Choice]) { self.title = title; self.message = message; self.choices = choices }
  /// Before something that cannot be undone.
  init(title: String, message: String = "", action: String, run: @escaping @MainActor () -> Void) {
    self.init(title: title, message: message, choices: [.init(label: action, destructive: true, run: run)])
  }
}
extension View {
  func asking(_ ask: Binding<AccountAsk?>) -> some View {
    alert(ask.wrappedValue?.title ?? "", isPresented: Binding(get: { ask.wrappedValue != nil }, set: { if !$0 { ask.wrappedValue = nil } }), presenting: ask.wrappedValue) { asked in
      ForEach(asked.choices) { choice in Button(choice.label, role: choice.destructive ? .destructive : nil) { choice.run() } }
      Button("取消", role: .cancel) {}
    } message: { Text($0.message) }
  }
}

/// One or several things to type, one after the other in the same sheet: a name, an address, then a key.
struct AccountEntry: Identifiable {
  struct Step {
    var title: String
    var message = ""
    var text = ""
    var action = "确定"
    /// A key is typed hidden and never shown again.
    var secure = false
    /// What is wrong with the trimmed text, or nil.
    var check: (String) -> String? = { _ in nil }
  }
  var id = UUID()
  var steps: [Step]
  /// Gets every step's trimmed text; returns what went wrong, or nil when it was taken.
  var done: @MainActor ([String]) async -> String?

  static func broken(_ text: String) -> Bool { text.contains { $0.isNewline || $0 == "\0" } }
  static func name(_ text: String) -> String? { text.isEmpty ? "请输入内容" : text.count > 80 ? "名称不能超过 80 个字符" : nil }
  static func secret(_ text: String) -> String? { text.isEmpty ? "请粘贴凭据" : text.count > 8192 || broken(text) ? "凭据格式不正确" : nil }
}

extension View {
  /// The old app's prompt over the whole screen: it fades in over a dimmed page instead of sliding up.
  func entering(_ entry: Binding<AccountEntry?>) -> some View {
    fullScreenCover(item: entry) { AccountEntrySheet(entry: $0) }
      .transaction(value: entry.wrappedValue?.id) { $0.disablesAnimations = true }
  }
}

/// The old app's prompt, kept through its steps: a title, a note, one bordered field, its refusal, two buttons at the right,
/// in a card in the middle of what the keyboard leaves free.
struct AccountEntrySheet: View {
  var entry: AccountEntry
  @State private var index = 0
  @State private var values: [String] = []
  @State private var text = ""
  @State private var touched = false
  /// What is already written is selected, so that typing replaces it.
  @State private var selection: TextSelection?
  @State private var failed: String?
  @State private var busy = false
  @State private var shown = false
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool

  var body: some View {
    let step = entry.steps[index], wrong = step.check(text.trimmingCharacters(in: .whitespacesAndNewlines)), shown = failed ?? (touched ? wrong : nil)
    ZStack {
      Color.black.opacity(0.62).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { if !busy { dismiss() } }
        .accessibilityLabel("关闭输入弹窗").accessibilityAddTraits(.isButton)
      // The old dialog sat in the middle of what the keyboard leaves of the whole screen, the status bar's strip counted in.
      card(step, wrong, shown).padding(.horizontal, 24).frame(maxHeight: .infinity).ignoresSafeArea(.container, edges: .top)
    }
    .opacity(self.shown ? 1 : 0)
    .presentationBackground(.clear)
    .interactiveDismissDisabled(busy)
    .onAppear {
      text = entry.steps[0].text; touched = false; focused = true; selectAll()
      withAnimation(.easeOut(duration: 0.18)) { self.shown = true }
    }
  }

  private func card(_ step: AccountEntry.Step, _ wrong: String?, _ shown: String?) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(step.title).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
      if !step.message.isEmpty { Text(step.message).lines(13, 18).foregroundStyle(Theme.textDim).padding(.top, 6).fixedSize(horizontal: false, vertical: true) }
      Group {
        if step.secure { SecureField("", text: $text) } else { TextField("", text: $text, selection: $selection).keyboardType(step.text.hasPrefix("http") ? .URL : .default) }
      }
      .font(.system(size: 17.5)).foregroundStyle(Theme.text).tint(Theme.accent)
      .focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.done).onSubmit(finish).disabled(busy)
      .padding(.horizontal, 12).padding(.vertical, 10)
      .background(Theme.bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(shown == nil ? Theme.border : Theme.danger, lineWidth: 1) }
      .padding(.top, 14)
      .accessibilityLabel(step.title)
      .onChange(of: text) { touched = true; failed = nil }
      Text(shown ?? " ").lines(12, 17).foregroundStyle(Theme.danger).padding(.top, 5).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 10) {
        Spacer()
        Button("取消") { dismiss() }.font(.system(size: 16.5)).foregroundStyle(Theme.textDim).frame(minWidth: 78, minHeight: 40).buttonStyle(PressFade(to: 0.72)).disabled(busy)
        Button(action: finish) {
          Group { if busy { ProgressView().tint(Theme.onAccent) } else { Text(step.action).font(.system(size: 16.5, weight: .semibold)).foregroundStyle(Theme.onAccent) } }
            .padding(.horizontal, 16).frame(minWidth: 78, minHeight: 40).background(Theme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }.buttonStyle(PressFade(to: 0.72)).disabled(busy || wrong != nil).opacity(busy || wrong != nil ? 0.42 : 1)
      }.padding(.top, 6)
    }
    .padding(18).frame(maxWidth: 420)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
  }

  private func selectAll() { selection = text.isEmpty ? nil : TextSelection(range: text.startIndex..<text.endIndex) }

  private func finish() {
    let step = entry.steps[index], value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    touched = true; failed = nil
    guard !busy, step.check(value) == nil else { return }
    if index + 1 < entry.steps.count {
      values.append(value)
      index += 1
      text = entry.steps[index].text
      touched = false
      // A hidden field is another field: it takes the keyboard over once it is on screen.
      Task { try? await Task.sleep(for: .milliseconds(60)); focused = true; touched = false; selectAll() }
      return
    }
    busy = true
    Task {
      failed = await entry.done(values + [value])
      busy = false
      if failed == nil { text = ""; dismiss() }
    }
  }
}

// MARK: Small parts of the page

/// A capsule that narrows a list; the chosen one is inverted.
struct AccountPill: View {
  var label: String
  var on: Bool
  var action: () -> Void
  var body: some View {
    Button { Haptics.select(); action() } label: {
      Text(label).font(.system(size: 14, weight: .semibold)).foregroundStyle(on ? Theme.bg : Theme.textDim).lineLimit(1)
        .padding(.horizontal, 13).padding(.vertical, 6).frame(minHeight: 34)
        .background(on ? Theme.text : Theme.surface, in: Capsule())
        .overlay { Capsule().strokeBorder(on ? Theme.text : Theme.border, lineWidth: Theme.hairline) }
        .contentShape(Capsule())
    }
    .buttonStyle(.plain).accessibilityAddTraits(on ? [.isSelected] : [])
  }
}

/// A small grey button under a card; red words when it takes something away.
struct AccountAction: View {
  var label: String
  var disabled = false
  var danger = false
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(label).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(danger ? Theme.danger : Theme.textDim).lineLimit(1)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        .contentShape(Rectangle().inset(by: -4))
    }
    .buttonStyle(PressFade(to: 0.72)).disabled(disabled).opacity(disabled ? 0.45 : 1)
  }
}

struct AccountBadge: View {
  var text: String
  var color: Color
  var fill: Color
  var body: some View {
    Text(text).font(.system(size: 11, weight: .bold)).foregroundStyle(color).lineLimit(1).fixedSize()
      .padding(.horizontal, 6).padding(.vertical, 2).background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }
}

/// A card that only says why nothing is listed.
struct AccountNote: View {
  var text: String
  var body: some View {
    Text(text).lines(13, 19).foregroundStyle(Theme.textDim)
      .padding(Theme.Space.lg).frame(maxWidth: .infinity, alignment: .leading).card()
  }
}

/// Blue words that do something, at the right of a heading.
struct AccountLink: View {
  var text: String
  var disabled = false
  var action: () -> Void
  var body: some View {
    Button(action: action) { Text(text).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent).contentShape(Rectangle().inset(by: -8)) }
      .buttonStyle(PressFade(to: 0.6)).disabled(disabled)
  }
}

extension Text {
  /// The old app gave every line of a paragraph a fixed height, the first and the last too.
  func lines(_ size: Double, _ height: Double) -> some View {
    let extra = max(0, height - size * 1.193)
    return font(.system(size: size)).lineSpacing(extra).padding(.vertical, extra / 2)
  }
}
