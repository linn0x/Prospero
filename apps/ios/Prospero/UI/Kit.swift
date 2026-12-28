import ProsperoKit
import SwiftUI
import UIKit

extension Color {
  /// The one color of the app: a calm blue, lighter in the dark.
  static let accent = Theme.accent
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
  /// Each maker's color, toned down: side by side at full strength they would shout.
  static func color(_ agent: String) -> Color {
    func tone(_ dark: UInt32, _ light: UInt32) -> Color {
      Color(UIColor { traits in
        let hex = traits.userInterfaceStyle == .dark ? dark : light
        return UIColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
      })
    }
    return switch agent {
    case "claude": tone(0xE07A5F, 0xC45A3B); case "codex": tone(0x7EA7FF, 0x2454CC); case "deepseek": tone(0x829BFF, 0x3D57C8)
    case "opencode": tone(0x52D18E, 0x147247); case "pi": tone(0x34D399, 0x0D9488); case "agy": tone(0xA78BFA, 0x6D28D9)
    case "grok": tone(0xD4D4DF, 0x27272A); case "trae": tone(0x3ED592, 0x147A50); default: tone(0xB8C0CC, 0x475262)
    }
  }
}

/// The agent's own mark where it has one, a system symbol where it is only a command.
struct AgentGlyph: View {
  var agent: String
  var size = 15.0
  var body: some View {
    Group {
      if let path = AgentLogo.path(agent) { LogoShape(path: path).fill(Agents.color(agent), style: FillStyle(eoFill: true)) }
      else { Image(systemName: agent == "shell" || agent == "agy" ? "terminal.fill" : "command").font(.system(size: size * 0.82, weight: .semibold)).foregroundStyle(Agents.color(agent)) }
    }
    .frame(width: size, height: size).accessibilityHidden(true)
  }
}

/// The mark on a soft patch of its own color, for the start of a row.
struct AgentMark: View {
  var agent: String
  var size = 30.0
  var body: some View {
    AgentGlyph(agent: agent, size: size * 0.56)
      .frame(width: size, height: size)
      .background(Agents.color(agent).opacity(0.133), in: RoundedRectangle(cornerRadius: min(Theme.Radius.sm, size * 0.37), style: .continuous))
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
    case .relay(let code): relay(code)
    case .refused(let text): text.isEmpty ? "电脑拒绝了请求。" : text
    case .cancelled: "已取消。"
    case .unknownOutcome: "连接在得到答复前中断，操作可能已经生效。"
    }
  }
  /// What a relay answered, or what kept this phone from asking it.
  private static func relay(_ code: String) -> String {
    switch code {
    case "route_not_found", "route_unavailable", "stream_not_found", "stream_not_ready", "ticket_invalid", "ticket_expired", "ticket_used":
      "电脑没有连上中继。请确认它已联网、Prospero 在运行；手机会自动重试，在同一网络下也可以直连。"
    case "unauthorized", "device_revoked": "中继不再接受这次配对。请在电脑上重新生成配对码并扫码。"
    case "rate_limited": "中继暂时限制了连接频率，稍后会自动重试。"
    case "internal": "中继暂时过载，稍后会自动重试；也可以改用直连。"
    case "unsupported_version": "中继的版本和这个 App 不兼容。请升级中继服务或 App，配对不用重做。"
    case "tls": "和中继的加密连接没有建立。请检查中继地址、证书和网络。"
    case "credentials_missing": "这台手机上没有这台电脑的中继凭据。请重新扫码配对。"
    default: "中继没有按约定应答（\(code)）。请检查中继服务。"
    }
  }
  /// Why a computer is not reached now, in the old app's words: what is wrong, a dash, what to do.
  /// Nil when nothing went wrong.
  @MainActor static func trouble(_ computer: Computer) -> String? {
    guard !computer.isOnline else { return nil }
    let note = RemoteTrouble.last(computer.id), host = computer.paired.host
    var found = note?.problem
    if case .failed(let problem) = computer.state { found = problem }
    guard let found else { return nil }
    if host.addrs.isEmpty, !host.hasRelay { return "没有可用地址 — 请在这台主机的连接设置里添加电脑地址；token 与设备密钥仍会保留，无需重新扫码。" }
    switch found {
    case .untrusted: return "无法确认这台电脑的身份 — 对方没能证明自己持有配对时记录的密钥。可能是电脑上的 prosperod 重置过身份(~/.prospero/identity.json 被删),也可能有人在中间冒充。确认无误后重新扫码配对;若你没做过重置,先别连。"
    case .unpaired:
      return note?.revoked == true ? "此设备已被移除 — 你在电脑端撤销了这台设备。要恢复使用,请运行 prosperod pair 重新扫码配对。" : "配对已失效 — token 无效或此设备的密钥已变化。请在电脑上运行 prosperod pair 重新扫码。"
    case .outdated: return "App 与 daemon 无共同协议版本 — 请升级较旧的一端。现有配对凭据会保留，不要重新扫码；升级完成后直接重试连接。移动端构建脚本:apps/mobile/scripts/build-ipa.sh。"
    case .relay(let code):
      switch code {
      case "credentials_missing": return "中继凭证缺失 — 这台主机的中继 route ticket 不在此设备上。请在电脑运行 prosperod pair 后重新扫码；不要手动输入或复用 E2E token。"
      case "unauthorized", "device_revoked": return "中继配对已失效 — 中继拒绝了这台设备的独立 route ticket。请在电脑重新生成 prosperod pair 并扫码配对。"
      case "unsupported_version": return "中继版本不兼容 — 中继服务与此 App 的 relay v1 控制协议不兼容。请升级中继服务或移动端后重试，不需要更改 E2E 配对。"
      case "tls": return "中继 TLS 连接被拒绝 — 生产环境只接受 wss:// 中继地址。检查中继证书、URL 和网络；开发环境也只允许 loopback 的 ws://。"
      case "route_not_found", "route_unavailable", "stream_not_found", "stream_not_ready", "ticket_invalid", "ticket_expired", "ticket_used":
        return "中继上的电脑当前离线 — 请确认电脑已联网且 prosperod relay 已连接。手机会自动重试；也可切到直连并连接同一局域网。"
      case "rate_limited": return "中继暂时限流 — 中继暂时限制了连接频率。应用会使用退避自动重连。"
      case "internal": return "中继暂时过载 — 中继服务暂时无法建立流。应用会自动退避重试；也可以切换到直连。"
      default: return "中继控制握手失败 — 中继返回了无效控制帧。请查看中继服务状态或升级服务后重试。"
      }
    case .unreachable:
      let first = host.lastConnectedAt == nil && host.lastGoodAddr == nil
      return "无法连接到任何地址 — " + (first ? "首次连接通常是「本地网络」权限被拒。请到 设置 › Prospero › 本地网络 打开开关,再重试。" : "请确认手机与电脑在同一网络(或 WireGuard 已连接),且电脑未休眠。")
    case .timeout: return "地址可达但无应答 — 电脑在线但 prosperod 没有响应。请确认它正在运行(node apps/daemon/dist/cli.js start),或检查防火墙。"
    case .refused: return "握手失败 — 连接被 daemon 拒绝。查看电脑上 prosperod 的日志了解原因。"
    default: return "连接失败 — 稍后会自动重试。若持续失败,请检查网络与 prosperod 状态。"
    }
  }
  /// A terminal that could not be opened or made.
  static func terminal(_ error: any Error) -> String {
    let code = (error as? WireFailure)?.code ?? "", text = Words.error(error)
    if code == "shell_not_allowed" || text.contains("shell access is not allowed") { return noShell }
    if text.contains("runtime worker is unavailable") { return "电脑上的终端服务暂时不可用。请检查电脑上的 Prospero 后再试。" }
    return text
  }
  static let noShell = "这台手机的配对没有终端权限。请在电脑上为这台设备允许终端，或重新配对。"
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
  /// What the old app called the connection's status.
  enum Phase { case idle, connecting, reconnecting, failed, online }
  var phase: Phase
  var color: Color
  var text: String
  /// One short word, for a label read aloud.
  var badge: String
  /// The old app's line under a computer's name: "已连接 · 直连 · 2 条线路".
  var detail: String
  @MainActor init(_ computer: Computer?) {
    guard let computer else { (phase, color, text, badge, detail) = (.idle, Theme.textFaint, "未连接", "待连接", "未连接"); return }
    var words: String
    switch computer.state {
    case .online(let relay):
      let slow = (computer.latency ?? 0) >= 300
      phase = .online
      color = slow ? Theme.warn : Theme.success
      text = (relay ? "中继" : "直连") + (computer.latency.map { " · \($0) ms" } ?? "")
      badge = computer.latency.map { "\($0)ms" } ?? "在线"
      words = "已连接 · " + (relay ? "中继" : "直连")
    case .connecting: (phase, color, text, badge, words) = (.connecting, Theme.warn, "连接中…", "连接中", "连接中…")
    // The old app said "failed" as soon as a try had failed and went on trying; only the first try after
    // a connection was lost counted as reconnecting.
    case .reconnecting(let tries) where tries < 2 && computer.info != nil: (phase, color, text, badge, words) = (.reconnecting, Theme.warn, "重连中…", "重连", "重连中…")
    case .failed, .reconnecting: (phase, color, text, badge, words) = (.failed, Theme.danger, "连接失败", "离线", "连接失败")
    case .idle: (phase, color, text, badge, words) = (.idle, Theme.textFaint, "未连接", "待连接", "未连接")
    }
    let lines = computer.paired.host.addrs.count
    detail = lines > 1 ? words + " · \(lines) 条线路" : words
  }
}

extension View {
  /// A list no wider than is good to read, in the middle of a wide screen.
  func column(_ width: CGFloat) -> some View { frame(maxWidth: width).frame(maxWidth: .infinity).background(Theme.bg) }
  /// A short word at the bottom that goes away by itself; only the latest shows. It never takes a touch.
  func toast(_ toast: Binding<AppModel.Toast?>) -> some View {
    overlay(alignment: .bottom) {
      if let shown = toast.wrappedValue {
        Text(shown.text).font(.system(size: 14.5)).foregroundStyle(Theme.bg).multilineTextAlignment(.center)
          .padding(.horizontal, 16).padding(.vertical, 9)
          .background(Theme.text, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
          .padding(.horizontal, 24).padding(.bottom, 90).transition(.opacity)
          .task(id: shown.id) { try? await Task.sleep(for: .seconds(1.4)); if toast.wrappedValue?.id == shown.id { withAnimation(.easeOut(duration: 0.2)) { toast.wrappedValue = nil } } }
          .allowsHitTesting(false).accessibilityAddTraits(.isStaticText)
      }
    }.animation(.easeOut(duration: 0.12), value: toast.wrappedValue)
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
  /// What is wrong with the text as it stands, checked while typing: the button waits until it is nil.
  var validate: (@MainActor (String) -> String?)? = nil
  /// Returns what is wrong with the text, or nil when it was taken.
  var done: @MainActor (String) async -> String?
}

enum Keyboard {
  /// Takes the row of suggestions off the keyboard of the field being typed in, as the old prompt had it;
  /// SwiftUI turns off correction but leaves spell checking, and with it the row.
  @MainActor static func plain() {
    func find(_ view: UIView) -> UITextField? {
      if let field = view as? UITextField, field.isFirstResponder { return field }
      for child in view.subviews { if let found = find(child) { return found } }
      return nil
    }
    for scene in UIApplication.shared.connectedScenes {
      for window in (scene as? UIWindowScene)?.windows ?? [] {
        guard let field = find(window), field.spellCheckingType != .no else { continue }
        field.spellCheckingType = .no; field.reloadInputViews()
      }
    }
  }
}

/// The old app's prompt: a card in the middle of a dimmed screen with a title, a note, one bordered field,
/// its refusal, and two buttons at the right. It moves up when the keyboard comes.
struct PromptSheet: View {
  @State var prompt: Prompt
  @State private var problem: String?
  @State private var touched = false
  @State private var busy = false
  @State private var height = 190.0
  @State private var chosen: TextSelection?
  @State private var centred = Curtain<EmptyView>.fits
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool

  var body: some View {
    if centred {
      Curtain(dim: 0.62, edge: .center, backdrop: "关闭输入弹窗", locked: busy) { close in
        card(close)
          .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
          .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
          .frame(maxWidth: 420).padding(.horizontal, 24)
          .accessibilityAddTraits(.isModal)
      }
    } else {
      card { dismiss() }
        .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.hidden)
        .presentationBackground(Theme.surface)
        .presentationCornerRadius(Theme.Radius.lg)
        .interactiveDismissDisabled(busy)
    }
  }

  private func card(_ close: @escaping () -> Void) -> some View {
    let invalid = prompt.validate?(prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)), problem = problem ?? (touched ? invalid : nil)
    return VStack(alignment: .leading, spacing: 0) {
      Text(prompt.title).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
      if !prompt.message.isEmpty { Text(prompt.message).font(.system(size: 14.5)).lineSpacing(2).foregroundStyle(Theme.textDim).padding(.top, 6).fixedSize(horizontal: false, vertical: true) }
      TextField(prompt.placeholder, text: $prompt.text, selection: $chosen, prompt: Text(prompt.placeholder).foregroundStyle(Theme.textFaint))
        .font(.system(size: 17.5)).foregroundStyle(Theme.text).tint(Theme.accent)
        .focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.done).onSubmit { finish(close) }.disabled(busy)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(problem == nil ? Theme.border : Theme.danger, lineWidth: 1) }
        .padding(.top, 14)
        .onChange(of: prompt.text) { self.problem = nil; touched = true }
        .onChange(of: focused) { if focused { Task { Keyboard.plain() } } }
      Text(problem ?? " ").font(.system(size: 13.5)).foregroundStyle(Theme.danger).frame(minHeight: 17).padding(.top, 5).fixedSize(horizontal: false, vertical: true)
        .accessibilityHidden(problem == nil)
      HStack(spacing: 10) {
        Spacer()
        Button("取消", action: close).font(.system(size: 16.5)).foregroundStyle(Theme.textDim).frame(minWidth: 78, minHeight: 40).buttonStyle(PressFade(to: 0.72)).disabled(busy)
        Button { finish(close) } label: {
          Group { if busy { ProgressView().tint(Theme.onAccent) } else { Text(prompt.action).font(.system(size: 16.5, weight: .semibold)).foregroundStyle(Theme.onAccent) } }
            .padding(.horizontal, 16).frame(minWidth: 78, minHeight: 40).background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(PressFade(to: 0.72)).disabled(busy || invalid != nil).opacity(busy || invalid != nil ? 0.42 : 1)
      }.padding(.top, 6)
    }
    .padding(18)
    .task {
      focused = true
      // What is there already is selected once the field has the keyboard, so that typing replaces it.
      try? await Task.sleep(for: .milliseconds(120))
      if !prompt.text.isEmpty { chosen = TextSelection(range: prompt.text.startIndex..<prompt.text.endIndex) }
    }
  }
  private func finish(_ close: @escaping () -> Void) {
    touched = true
    guard !busy, prompt.validate?(prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)) == nil else { return }
    busy = true
    Task {
      problem = await prompt.done(prompt.text.trimmingCharacters(in: .whitespacesAndNewlines))
      busy = false
      // The lock on closing lifts with the next drawing.
      if problem == nil { try? await Task.sleep(for: .milliseconds(20)); close() }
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

/// A line that says nothing is here, and what to do about it: the old app's quiet icon, bold line and grey note.
struct Empty: View {
  var title: String
  var symbol: String
  var text = ""
  var body: some View {
    VStack(spacing: Theme.Space.sm) {
      Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(Theme.textFaint)
      Text(title).font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
      if !text.isEmpty { Text(text).font(.system(size: 14)).lineSpacing(3).foregroundStyle(Theme.textDim).multilineTextAlignment(.center).frame(maxWidth: 320) }
    }
    .padding(Theme.Space.lg).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bg)
  }
}
