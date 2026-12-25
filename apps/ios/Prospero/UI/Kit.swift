import ProsperoKit
import SwiftUI
import UIKit

extension Color {
  /// The one color of the app: a calm blue, lighter in the dark.
  static let accent = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.45, green: 0.64, blue: 1, alpha: 1) : UIColor(red: 0.16, green: 0.40, blue: 0.94, alpha: 1) })
}

enum Haptics {
  @MainActor static func select() { UISelectionFeedbackGenerator().selectionChanged() }
  @MainActor static func light() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
  @MainActor static func medium() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
  @MainActor static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
  @MainActor static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}

enum Agents {
  static let all = ["claude", "codex", "agy", "pi", "deepseek", "opencode", "grok", "trae", "shell"]
  /// Those that hold a conversation, not only a terminal.
  static let chat: Set<String> = ["claude", "codex", "agy", "pi", "deepseek", "opencode"]
  static func name(_ agent: String) -> String {
    switch agent {
    case "claude": "Claude Code"; case "codex": "Codex"; case "agy": "Antigravity"; case "pi": "Pi"; case "deepseek": "DeepSeek"
    case "opencode": "OpenCode"; case "grok": "Grok"; case "trae": "Trae"; case "shell": "终端"; default: agent
    }
  }
  static func symbol(_ agent: String) -> String {
    switch agent {
    case "claude": "sparkle"; case "codex": "chevron.left.forwardslash.chevron.right"; case "agy": "atom"; case "pi": "function"; case "deepseek": "water.waves"
    case "opencode": "curlybraces"; case "grok": "bolt"; case "trae": "cube"; case "shell": "terminal"; default: "circle.dashed"
    }
  }
  static func color(_ agent: String) -> Color {
    switch agent {
    case "claude": .orange; case "codex": .primary; case "agy": .blue; case "pi": .purple; case "deepseek": .indigo
    case "opencode": .teal; case "grok": .gray; case "trae": .green; default: .secondary
    }
  }
}

struct AgentMark: View {
  var agent: String
  var size = 30.0
  var body: some View {
    Image(systemName: Agents.symbol(agent))
      .font(.system(size: size * 0.45, weight: .semibold))
      .foregroundStyle(Agents.color(agent))
      .frame(width: size, height: size)
      .background(Agents.color(agent).opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
      .accessibilityHidden(true)
  }
}

/// How a session is doing, in a word and a color.
struct SessionState {
  var text: String
  var color: Color
  init(_ session: WireSession) {
    if session.isArchived { (text, color) = ("已归档", .secondary) }
    else if session.needsApproval { (text, color) = ("待审批", .orange) }
    else if session.needsInput { (text, color) = ("待回答", .blue) }
    else if session.status == .starting { (text, color) = ("启动中", .green) }
    else if session.status == .running { (text, color) = ("运行中", .green) }
    else if session.isOver { (text, color) = ("已结束", .secondary) }
    else { (text, color) = ("空闲", .secondary) }
  }
}

enum Words {
  /// "~/code/app" for a folder in someone's home.
  static func short(_ path: String) -> String {
    let parts = path.split(separator: "/", omittingEmptySubsequences: true)
    if path.hasPrefix("/"), parts.count >= 2, ["Users", "home"].contains(String(parts[0])), parts[1] != "Shared" { return parts.count == 2 ? "~" : "~/" + parts.dropFirst(2).joined(separator: "/") }
    return path
  }
  static func name(_ path: String) -> String { String(path.split { $0 == "/" || $0 == "\\" }.last ?? Substring(path)) }
  /// Milliseconds since 1970, as "3 分钟前".
  static func ago(_ time: Int64, now: Date = Date()) -> String {
    let seconds = max(0, now.timeIntervalSince1970 - Double(time) / 1000)
    if seconds < 60 { return "刚刚" }
    if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
    if seconds < 86400 { return "\(Int(seconds / 3600)) 小时前" }
    if seconds < 86400 * 30 { return "\(Int(seconds / 86400)) 天前" }
    let date = Date(timeIntervalSince1970: Double(time) / 1000)
    return date.formatted(.dateTime.year().month().day())
  }
  static func lasted(since time: Int64, now: Date = Date()) -> String {
    let seconds = max(0, Int(now.timeIntervalSince1970 - Double(time) / 1000))
    return seconds < 60 ? "\(seconds) 秒" : seconds < 3600 ? "\(seconds / 60) 分 \(seconds % 60) 秒" : "\(seconds / 3600) 小时 \(seconds % 3600 / 60) 分"
  }
  static func tokens(_ count: Int64) -> String { count < 1000 ? "\(count)" : count < 1_000_000 ? String(format: "%.1fk", Double(count) / 1000) : String(format: "%.2fM", Double(count) / 1_000_000) }
  static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
  static func problem(_ problem: RemoteProblem) -> String {
    switch problem {
    case .unreachable: "连不上这台电脑。请确认它已开机、Prospero 在运行，并且和手机在同一网络，或已开启中继。"
    case .closed: "连接被关闭了。"
    case .timeout: "连接超时。网络可能不通，或电脑上的 Prospero 没有响应。"
    case .unpaired: "配对已失效。请在电脑上重新生成配对码并扫码。"
    case .untrusted: "对方不是当初配对的那台电脑，已拒绝连接。"
    case .outdated: "电脑上的 Prospero 版本太旧，请先升级电脑端。"
    case .relay(let code): "中继拒绝了连接（\(code)）。"
    case .refused(let text): text.isEmpty ? "电脑拒绝了请求。" : text
    case .cancelled: "已取消。"
    case .unknownOutcome: "连接在得到答复前中断，操作可能已经生效。"
    }
  }
  static func error(_ error: any Error) -> String {
    if let problem = error as? RemoteProblem { return Words.problem(problem) }
    if let failure = error as? WireFailure, !failure.message.isEmpty { return failure.message }
    if let failure = error as? FeatureError, !failure.message.isEmpty { return failure.message }
    let text = error.localizedDescription
    return text.isEmpty ? "操作没有成功。" : text
  }
}

/// The dot and words that say how the connection is.
struct LinkState {
  var color: Color
  var text: String
  @MainActor init(_ computer: Computer?) {
    guard let computer else { (color, text) = (.secondary, "未连接"); return }
    switch computer.state {
    case .online(let relay):
      let slow = (computer.latency ?? 0) >= 300
      color = slow ? .orange : .green
      text = (relay ? "中继" : "直连") + (computer.latency.map { " · \($0) ms" } ?? "")
    case .connecting: (color, text) = (.orange, "连接中…")
    case .reconnecting: (color, text) = (.orange, "重新连接中…")
    case .failed: (color, text) = (.red, "连接失败")
    case .idle: (color, text) = (.secondary, "未连接")
    }
  }
}

extension View {
  /// A short word at the bottom that goes away by itself; only the latest shows.
  func toast(_ toast: Binding<AppModel.Toast?>) -> some View {
    overlay(alignment: .bottom) {
      if let shown = toast.wrappedValue {
        Text(shown.text).font(.subheadline.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 10)
          .glassEffect(.regular, in: .capsule)
          .padding(.bottom, 90).transition(.move(edge: .bottom).combined(with: .opacity))
          .task(id: shown.id) { try? await Task.sleep(for: .seconds(1.4)); if toast.wrappedValue?.id == shown.id { withAnimation { toast.wrappedValue = nil } } }
          .accessibilityAddTraits(.isStaticText)
      }
    }.animation(.snappy, value: toast.wrappedValue)
  }
}

/// Asks for one line of text, with its own refusal.
struct Prompt: Identifiable {
  var id = UUID()
  var title: String
  var message = ""
  var placeholder = ""
  var text = ""
  var action = "好"
  /// Returns what is wrong with the text, or nil when it was taken.
  var done: @MainActor (String) async -> String?
}

struct PromptSheet: View {
  @State var prompt: Prompt
  @State private var problem: String?
  @State private var busy = false
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool
  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField(prompt.placeholder, text: $prompt.text).focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.done).onSubmit(finish)
        } footer: {
          if let problem { Text(problem).foregroundStyle(.red) } else if !prompt.message.isEmpty { Text(prompt.message) }
        }
      }
      .navigationTitle(prompt.title).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button(prompt.action, action: finish).disabled(busy) }
      }
    }
    .presentationDetents([.height(220)])
    .onAppear { focused = true }
  }
  private func finish() {
    busy = true
    Task {
      problem = await prompt.done(prompt.text.trimmingCharacters(in: .whitespacesAndNewlines))
      busy = false
      if problem == nil { dismiss() }
    }
  }
}

/// Something that could not be done, said once.
struct Failure: Identifiable { var id = UUID(); var text: String }
extension View {
  func failure(_ failure: Binding<Failure?>) -> some View {
    alert("没有成功", isPresented: Binding(get: { failure.wrappedValue != nil }, set: { if !$0 { failure.wrappedValue = nil } }), presenting: failure.wrappedValue) { _ in Button("好", role: .cancel) {} } message: { Text($0.text) }
  }
}

/// A line that says nothing is here, and what to do about it.
struct Empty: View {
  var title: String
  var symbol: String
  var text = ""
  var body: some View { ContentUnavailableView(title, systemImage: symbol, description: text.isEmpty ? nil : Text(text)) }
}
