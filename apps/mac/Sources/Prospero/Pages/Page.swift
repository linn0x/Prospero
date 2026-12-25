import ProsperoKit
import SwiftUI

/// The settings, shown in place of the sessions.
enum Page: String, CaseIterable {
  case general, appearance, terminal, accounts, sources, skills, computers, mobile, service

  /// The list at the side, in groups.
  static var groups: [(String, [Page])] { [
    ("", [.general, .appearance, .terminal]),
    (L("Agents", "Agent"), [.accounts, .sources, .skills]),
    (L("Connections", "连接"), [.computers, .mobile]),
    (L("System", "系统"), [.service]),
  ] }
  var title: String {
    switch self {
    case .general: L("General", "通用")
    case .appearance: L("Appearance", "外观")
    case .terminal: L("Terminal", "终端")
    case .accounts: L("Accounts", "账号")
    case .sources: L("Model Sources", "模型源")
    case .skills: L("Skills", "技能")
    case .computers: L("Computers", "远程电脑")
    case .mobile: L("Phones", "手机")
    case .service: L("Service", "后台服务")
    }
  }
  var icon: String {
    switch self {
    case .general: "settings-2"; case .appearance: "palette"; case .terminal: "terminal"
    case .accounts: "user-round"; case .sources: "boxes"; case .skills: "book-open"; case .computers: "monitor"; case .mobile: "smartphone"; case .service: "server"
    }
  }
}

extension WindowModel {
  func show(_ page: Page) { focusMode = false; self.page = page }
}

/// The pages, in the sidebar in place of the sessions; beside the page while the sidebar is a strip.
struct PageList: View {
  let model: WindowModel
  var back = true
  @FocusState private var listed: Bool

  static func make(_ model: WindowModel) -> NSView {
    let view = NSHostingView(rootView: PageList(model: model))
    view.sizingOptions = []
    view.safeAreaRegions = []
    return view
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      if back { PageButton(title: L("Back", "返回"), icon: "chevron-left", chosen: false) { model.page = nil }.padding(.bottom, 8) }
      ForEach(Page.groups.indices, id: \.self) { index in
        let group = Page.groups[index]
        if !group.0.isEmpty { Text(group.0).font(.ui(size: 11, weight: .medium)).foregroundStyle(Color(Theme.muted)).padding(EdgeInsets(top: 16, leading: 8, bottom: 4, trailing: 0)) }
        ForEach(group.1, id: \.self) { page in PageButton(title: page.title, icon: page.icon, chosen: page == model.page, onPage: !back) { model.page = page; listed = true } }
      }
      Spacer(minLength: 0)
    }
    .foregroundStyle(Color(Theme.text))
    .focusable().focusEffectDisabled().focused($listed).onAppear { listed = true }
    .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .home, .end]) { press in
      let all = Page.groups.flatMap(\.1)
      guard let at = model.page.flatMap(all.firstIndex) else { return .ignored }
      model.page = switch press.key { case .home: all[0]; case .end: all[all.count - 1]; case .upArrow, .leftArrow: all[(at + all.count - 1) % all.count]; default: all[(at + 1) % all.count] }
      return .handled
    }
  }
}

struct PageView: View {
  let model: WindowModel

  static func make(_ model: WindowModel) -> NSView {
    let view = NSHostingView(rootView: PageView(model: model))
    view.sizingOptions = []
    view.safeAreaRegions = []
    return view
  }

  var body: some View {
    HStack(spacing: 0) {
      if model.rail { PageList(model: model, back: false).padding(.top, 8).padding(.bottom, 16).padding(.horizontal, 10).frame(width: 176) }
      // A new page starts at its top.
      VStack(spacing: 0) {
      if model.app.draft != nil {
        HStack(spacing: 10) {
          Text(L("Your new session is waiting.", "新建会话还没完成。")).font(.ui(size: 13))
          Spacer()
          Button(L("Discard", "放弃")) { model.app.draft = nil }.buttonStyle(PillStyle(small: true))
          Button(L("Continue", "继续创建")) { model.app.front?.newSession(nil) }.buttonStyle(PillStyle(prominent: true, small: true))
        }.padding(.horizontal, 16).padding(.vertical, 8).background(Color(Theme.secondary))
      }
      ScrollView {
        content.frame(maxWidth: 680, alignment: .leading).padding(EdgeInsets(top: 26, leading: 28, bottom: 36, trailing: 28)).frame(maxWidth: .infinity)
      }
      .id(model.page)
      }
    }
    .foregroundStyle(Color(Theme.text)).tint(Color(Theme.accent))
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  @ViewBuilder private var content: some View {
    let app = model.app
    switch model.page {
    case .general: GeneralPage(app: app)
    case .appearance: AppearancePage(app: app)
    case .terminal: TerminalPage(app: app)
    case .accounts: AccountsPage(window: model)
    case .sources: SourcesPage(window: model)
    case .skills: SkillsPage(app: app, folder: model.folder ?? "")
    case .computers: ComputersPage(window: model)
    case .mobile: MobilePage(app: app)
    case .service: ServicePage(app: app)
    case nil: EmptyView()
    }
  }
}

private struct PageButton: View {
  let title, icon: String
  let chosen: Bool
  /// White does not show on a page.
  var onPage = false
  let action: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(nsImage: Icon.image(icon, 15)).opacity(chosen ? 1 : 0.8)
        Text(title).font(.ui(size: 13)).lineLimit(1)
        Spacer(minLength: 0)
      }
      .foregroundStyle(Color(Theme.text))
      .padding(.horizontal, 8).frame(height: 30)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(chosen ? onPage ? Theme.strong : Theme.pill : hovering ? Theme.hover : .clear)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).onHover { hovering = $0 }
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }
}

/// One request at a time for a page, and what came of it.
@MainActor @Observable
final class Work {
  private(set) var busy: String?
  /// The name of the request that failed.
  private(set) var failed: String?
  var error: String?
  var notice: String?
  @ObservationIgnored private let app: AppModel
  init(_ app: AppModel) { self.app = app }

  /// `work` answers with what to tell the user, if anything.
  func run(_ name: String, _ work: @escaping @MainActor (DaemonClient) async throws -> String?) {
    guard busy == nil else { return }
    busy = name
    error = nil
    notice = nil
    Task {
      do {
        guard let client = app.store.client else { throw DaemonError(status: 0, code: "offline", message: L("The background service is not running.", "后台服务没有运行。"), retryable: true) }
        let done = try await work(client)
        notice = done
        if done != nil { Task { try? await Task.sleep(for: .seconds(5)); if notice == done { notice = nil } } }
      } catch { self.error = describe(error); failed = name }
      busy = nil
    }
  }
}

// MARK: Parts of the pages

struct PageHeader<Actions: View>: View {
  let title, about: String
  @ViewBuilder let actions: Actions
  var body: some View {
    HStack(alignment: .center, spacing: 8) {
      VStack(alignment: .leading, spacing: 5) {
        Text(title).font(.ui(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
        if !about.isEmpty { Text(about).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).fixedSize(horizontal: false, vertical: true) }
      }
      Spacer(minLength: 8)
      actions
    }
    .padding(.bottom, 20)
  }
}
extension PageHeader where Actions == EmptyView { init(title: String, about: String = "") { self.init(title: title, about: about) {} } }

/// Rows in a box, under a small title.
struct Section<Content: View, Actions: View>: View {
  var title = ""
  var icon: NSImage?
  var about = ""
  @ViewBuilder let content: Content
  @ViewBuilder let actions: Actions
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if !title.isEmpty {
        HStack(alignment: .center, spacing: 6) {
          if let icon { Image(nsImage: icon).accessibilityHidden(true) }
          Text(title).font(.ui(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
          Spacer(minLength: 8)
          actions.frame(height: 18)
        }
      }
      // Each row draws the line above it; the first one's is cut off.
      VStack(spacing: 0) { content }.padding(.top, -1).clipped()
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(Theme.raised).opacity(0.5)))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(Theme.border)))
      if !about.isEmpty { Text(about).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).fixedSize(horizontal: false, vertical: true) }
    }
    .padding(.bottom, 24)
  }
}
extension Section where Actions == EmptyView {
  init(_ title: String = "", icon: NSImage? = nil, about: String = "", @ViewBuilder content: () -> Content) { self.init(title: title, icon: icon, about: about, content: content) {} }
}

/// Anything as one row of a section.
struct Row<Content: View>: View {
  @ViewBuilder let content: Content
  var body: some View {
    VStack(spacing: 0) {
      Rectangle().fill(Color(Theme.hairline)).frame(height: 1)
      content.padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
  }
}

struct SettingRow<Control: View>: View {
  let title: String
  var about = ""
  @ViewBuilder let control: Control
  var body: some View {
    Row {
      HStack(spacing: 20) {
        VStack(alignment: .leading, spacing: 3) {
          Text(title).font(.ui(size: 13))
          if !about.isEmpty { Text(about).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).fixedSize(horizontal: false, vertical: true) }
        }
        Spacer(minLength: 0)
        control.labelsHidden()
      }
    }
  }
}

struct Notice: View {
  enum Kind { case error, warning, done, info }
  let kind: Kind
  let text: String
  // First, so that a closure after the call is this one.
  var close: (() -> Void)?
  var retry: (() -> Void)?
  var body: some View {
    let color = kind == .error ? Theme.red : kind == .warning ? Theme.yellow : kind == .done ? Theme.green : Theme.muted
    HStack(alignment: .top, spacing: 8) {
      Image(nsImage: Icon.image(kind == .done ? "check" : kind == .info ? "info" : "circle-alert", 14)).foregroundStyle(Color(color)).padding(.top, 1)
      Text(text).font(.ui(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if let retry { Button(L("Try Again", "重试"), action: retry).buttonStyle(PillStyle(small: true)).frame(height: 16) }
      if let close { PlainIcon(icon: "x", name: L("Dismiss", "关闭提示"), size: 13, action: close).frame(height: 16) }
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(color).opacity(0.08)))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(color).opacity(0.25)))
  }
}

/// The outcome of a page's last request.
struct Outcome: View {
  let work: Work
  /// Names of requests whose errors a row shows itself.
  var elsewhere: [String] = []
  var body: some View {
    if let error = work.error, !elsewhere.contains(work.failed ?? "") { Notice(kind: .error, text: error) { work.error = nil }.padding(.bottom, 12) }
    if let notice = work.notice { Notice(kind: .done, text: notice) { work.notice = nil }.padding(.bottom, 12) }
  }
}

/// The error of one row, in it.
struct RowError: View {
  let work: Work
  let name: String
  var body: some View { if work.failed == name, let error = work.error { Notice(kind: .error, text: error) { work.error = nil } } }
}

private struct Boxed: ViewModifier {
  var padding: CGFloat = 12
  func body(content: Content) -> some View {
    content.padding(padding)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(Theme.raised).opacity(0.5)))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(Theme.border)))
  }
}
extension View { func card(_ padding: CGFloat = 12) -> some View { modifier(Boxed(padding: padding)) } }

struct Tag: View {
  let text: String
  var color = Theme.muted
  var body: some View {
    Text(text).font(.ui(size: 11)).lineLimit(1).foregroundStyle(Color(color)).padding(.horizontal, 6).padding(.vertical, 2)
      .background(RoundedRectangle(cornerRadius: 6).fill(Color(Theme.secondary))).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(Theme.border)))
  }
}

struct Empty<Actions: View>: View {
  let icon, title, about: String
  @ViewBuilder let actions: Actions
  var body: some View {
    VStack(spacing: 8) {
      Image(nsImage: Icon.image(icon, 24)).foregroundStyle(Color(Theme.muted)).padding(.bottom, 4)
      Text(title).font(.ui(size: 14, weight: .medium))
      if !about.isEmpty { Text(about).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).multilineTextAlignment(.center) }
      actions
    }
    .padding(24).frame(maxWidth: .infinity, minHeight: 180)
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(Theme.borderStrong), style: StrokeStyle(dash: [4, 4])))
  }
}
extension Empty where Actions == EmptyView { init(icon: String, title: String, about: String = "") { self.init(icon: icon, title: title, about: about) {} } }

/// A text field with a frame. Return and leaving it both `commit`.
struct Field: View {
  let name: String
  @Binding var text: String
  var prompt = ""
  var secret = false
  var mono = false
  var invalid = false
  var limit = 2000
  var autofocus = false
  /// For searches: an X, and Esc, empty it.
  var clears = false
  var cancel: (() -> Void)?
  var commit: (() -> Void)?
  @FocusState private var focused: Bool
  var body: some View {
    Group {
      if secret { SecureField(name, text: $text, prompt: Text(prompt)) } else { TextField(name, text: $text, prompt: Text(prompt)) }
    }
    .textFieldStyle(.plain).labelsHidden().font(mono ? .system(size: 13, design: .monospaced) : .ui(size: 13)).autocorrectionDisabled()
    .padding(.trailing, clears && !text.isEmpty ? 20 : 0)
    .overlay(alignment: .trailing) { if clears, !text.isEmpty { PlainIcon(icon: "x", name: L("Clear Search", "清除搜索"), size: 12) { text = "" }.frame(width: 20, height: 20) } }
    .focused($focused).onSubmit { commit?() }.onAppear { if autofocus { focused = true } }.modifier(OnEscape(action: cancel ?? (clears && !text.isEmpty ? { text = "" } : nil)))
    .onChange(of: focused) { if !focused { commit?() } }
    .onChange(of: text) { if text.count > limit { text = String(text.prefix(limit)) } }
    .padding(.horizontal, 10).frame(height: 32)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(Theme.content).opacity(0.7)))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(invalid ? Theme.red : focused ? Theme.accent : Theme.borderStrong)))
    .accessibilityLabel(name)
  }
}

/// Leaves Esc alone where nothing is to be cancelled.
private struct OnEscape: ViewModifier {
  let action: (() -> Void)?
  func body(content: Content) -> some View { if let action { content.onExitCommand(perform: action) } else { content } }
}

/// A field under its name.
struct Labeled<Content: View>: View {
  let name: String
  var hint = ""
  @ViewBuilder let content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(name).font(.ui(size: 12, weight: .medium)).accessibilityHidden(true)
      content
      if !hint.isEmpty { Text(hint).font(.ui(size: 11)).foregroundStyle(Color(Theme.muted)).fixedSize(horizontal: false, vertical: true) }
    }
  }
}

struct Check: View {
  let name: String
  @Binding var on: Bool
  var body: some View { Toggle(isOn: $on) { Text(name).font(.ui(size: 13)) }.toggleStyle(.checkbox) }
}

struct PlainIcon: View {
  let icon, name: String
  var size: CGFloat = 15
  var danger = false
  let action: () -> Void
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled
  var body: some View {
    Button(action: action) {
      Image(nsImage: Icon.image(icon, size)).foregroundStyle(Color(danger ? Theme.red : hovering ? Theme.text : Theme.muted)).frame(width: 28, height: 28)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(hovering ? Theme.hover : .clear))).contentShape(Rectangle())
    }
    .buttonStyle(.plain).opacity(enabled ? 1 : 0.4).onHover { hovering = $0 }.help(name).accessibilityLabel(name)
  }
}

struct IconLabel: View {
  let text, icon: String
  init(_ text: String, _ icon: String) { self.text = text; self.icon = icon }
  var body: some View { HStack(spacing: 6) { Image(nsImage: Icon.image(icon, 14)); Text(text) } }
}

extension Font {
  /// The interface font.
  static func ui(size: CGFloat, weight: NSFont.Weight = .regular) -> Font { Font(NSFont.ui(ofSize: size, weight: weight)) }
}
