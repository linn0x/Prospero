import AppKit
import ProsperoKit
import WebKit

/// Toolbar and page. The page itself belongs to `Browser`.
final class BrowserPane: Pane, NSTextFieldDelegate {
  static let barHeight: CGFloat = 36
  private let page: BrowserPage
  private let bar = NSView()
  private let line = NSView()
  private let field = AddressField()
  private let notice = NSTextField(labelWithString: "")
  private let badge = NSTextField(labelWithString: L("Agent", "Agent 操作中"))
  private var watcher: Watcher?
  private let quick = NSStackView()
  var onClose: (() -> Void)?
  private lazy var shut = IconButton(nil, L("Close Tab", "关闭标签"), title: L("Close Tab", "关闭标签"), font: .ui(ofSize: 11)) { [weak self] in self?.onClose?() }
  private lazy var back = IconButton("arrow-left", L("Back", "后退")) { [page] in page.web.goBack() }
  private lazy var forward = IconButton("arrow-right", L("Forward", "前进")) { [page] in page.web.goForward() }
  private lazy var reload = IconButton("rotate-cw", L("Reload", "重新载入"), size: 14) { [page] in page.loading ? page.web.stopLoading() : page.reload() }
  private lazy var more = IconButton("ellipsis", L("More", "更多")) { [weak self] in self?.showMenu() }

  init(_ page: BrowserPage, onFocus: @escaping () -> Void) {
    self.page = page
    super.init(page.id)
    ready = true
    layer?.backgroundColor = Theme.content.cgColor
    field.placeholderString = L("Address", "输入网址")
    field.font = .ui(ofSize: 12)
    field.bezelStyle = .roundedBezel
    field.controlSize = .small
    field.lineBreakMode = .byTruncatingTail
    field.cell?.isScrollable = true
    field.delegate = self
    field.onFocus = onFocus
    field.beforeEditing = { [weak self] in if let self { field.stringValue = full } }
    page.web.onFocus = onFocus
    badge.font = .ui(ofSize: 10, weight: .medium)
    badge.textColor = Theme.accent
    notice.font = .ui(ofSize: 11)
    notice.textColor = Theme.red
    notice.lineBreakMode = .byTruncatingTail
    line.wantsLayer = true
    line.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
    [back, forward, reload, field, badge, more, notice, line].forEach(bar.addSubview)
    addSubview(bar, positioned: .below, relativeTo: subviews.first)
    page.web.autoresizingMask = []
    addSubview(page.web, positioned: .below, relativeTo: subviews.first)
    page.wake()
    for port in [3000, 5173, 8080] {
      quick.addArrangedSubview(PillButton("localhost:\(port)", .plain) { [weak self] in self?.page.go(URL(string: "http://localhost:\(port)")!); self?.window?.makeFirstResponder(self?.page.web) })
    }
    quick.spacing = 8
    addSubview(quick)
    bar.addSubview(shut)
    watcher = Watcher { [weak self] in self?.update() }
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  /// A page without an address starts in the address field.
  override var focusTarget: NSView? { page.url == nil ? field : page.web }

  private func update() {
    back.isEnabled = page.canGoBack
    forward.isEnabled = page.canGoForward
    reload.icon = Icon.image(page.loading ? "x" : "rotate-cw", 14)
    if field.currentEditor() == nil { field.stringValue = short }
    notice.stringValue = page.lastError ?? ""
    notice.toolTip = page.lastError
    line.isHidden = !page.loading
    shut.isHidden = page.lastError == nil
    quick.isHidden = page.url != nil || page.loading || page.lastError != nil
    if let activity = page.browser.activity { badge.stringValue = "Agent · " + Self.name(activity.action); badge.toolTip = activity.detail }
    badge.isHidden = page.browser.activity == nil || page.browser.active != page.id
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    paint()
  }
  private func paint() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = Theme.content.cgColor
      line.layer?.backgroundColor = Theme.accent.cgColor
    }
  }

  override func layout() {
    super.layout()
    let height = Self.barHeight + (notice.stringValue.isEmpty ? 0 : 20), width = bounds.width
    bar.frame = NSRect(x: 0, y: 0, width: width, height: height)
    // The bar is not flipped: y counts from its bottom.
    let y = height - 30
    back.frame = NSRect(x: 6, y: y, width: 24, height: 24)
    forward.frame = NSRect(x: 30, y: y, width: 24, height: 24)
    reload.frame = NSRect(x: 54, y: y, width: 24, height: 24)
    more.frame = NSRect(x: width - 30, y: y, width: 24, height: 24)
    let tag = badge.isHidden ? 0 : badge.fittingSize.width + 6
    badge.frame = NSRect(x: width - 34 - tag, y: y + 5, width: tag, height: 14)
    field.frame = NSRect(x: 84, y: y + 2, width: max(20, width - 84 - 36 - tag), height: 20)
    let closing = shut.isHidden ? 0 : shut.wantedWidth + 8
    notice.frame = NSRect(x: 12, y: 3, width: max(0, width - 24 - closing), height: 16)
    shut.frame = NSRect(x: width - 8 - shut.wantedWidth, y: 1, width: shut.wantedWidth, height: 20)
    let links = quick.fittingSize
    quick.frame = NSRect(x: ((width - links.width) / 2).rounded(), y: height + 40, width: links.width, height: 30)
    line.frame = NSRect(x: 0, y: 0, width: width * page.progress, height: 2)
    // Never empty, so the page keeps a usable size while its pane is folded.
    if page.web.superview === self, width > 1 { page.web.frame = NSRect(x: 0, y: height, width: width, height: max(1, bounds.height - height)) }
  }

  static func name(_ action: String) -> String {
    switch action {
    case "navigate", "open", "newTab", "new_tab": L("opening", "打开网页")
    case "click": L("clicking", "点击")
    case "type", "fill", "press", "key": L("typing", "输入")
    case "scroll": L("scrolling", "滚动")
    case "snapshot", "text", "html": L("reading", "读取网页")
    case "screenshot": L("taking a picture", "截图")
    case "eval": L("running a script", "执行脚本")
    case "wait": L("waiting", "等待")
    default: action
    }
  }
  private var full: String { page.url?.absoluteString ?? "" }
  /// Without the scheme, so a narrow pane still shows the site.
  private var short: String { full.replacing(/^https?:\/\//, with: "").replacing(/^([^\/]+)\/$/) { $0.1 } }

  override var findTop: CGFloat { bar.frame.maxY + 8 }
  private var needle = ""
  override func find(_ text: String) { needle = text; findNext(1) }
  override func findNext(_ step: Int) {
    guard !needle.isEmpty else { return }
    let configuration = WKFindConfiguration()
    configuration.backwards = step < 0
    page.web.find(needle, configuration: configuration) { [weak self] in self?.finder?.show($0.matchFound ? "" : L("Not found", "没有结果")) }
  }

  func editAddress() { window?.makeFirstResponder(field); field.selectText(nil) }

  func controlTextDidEndEditing(_ notification: Notification) { DispatchQueue.main.async { [weak self] in self?.update() } }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(insertNewline(_:)) {
      do {
        page.go(try BrowserRules.normalize(field.stringValue))
        window?.makeFirstResponder(page.web)
      } catch { page.lastError = error.localizedDescription }
      return true
    }
    if selector == #selector(cancelOperation(_:)) {
      field.stringValue = page.url?.absoluteString ?? ""
      window?.makeFirstResponder(page.web)
      return true
    }
    return false
  }

  private func showMenu() {
    let browser = page.browser, menu = NSMenu()
    menu.autoenablesItems = false
    menu.addItem(ActionItem(L("Open in Default Browser", "用默认浏览器打开")) { [page] in if let url = page.url { NSWorkspace.shared.open(url) } })
    menu.addItem(ActionItem(L("Copy Address", "拷贝网址")) { [page] in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(page.url?.absoluteString ?? "", forType: .string)
    })
    menu.addItem(ActionItem(L("Web Inspector", "网页检查器")) { [page] in page.showInspector() })
    menu.addItem(.separator())
    let developer = ActionItem(L("Let Agents Run Scripts on localhost", "允许 Agent 在 localhost 执行脚本")) { browser.developer.toggle() }
    developer.state = browser.developer ? .on : .off
    menu.addItem(developer)
    for site in browser.trusted.sorted() {
      menu.addItem(ActionItem(L("Stop Trusting \(site)", "不再信任 \(site)")) { browser.trusted.remove(site) })
    }
    menu.addItem(.separator())
    menu.addItem(ActionItem(L("Clear Cookies and Site Data…", "清除 Cookie 和网站数据…")) { [weak self] in
      guard let window = self?.window else { return }
      let alert = NSAlert()
      alert.messageText = L("Clear all cookies and site data?", "清除所有 Cookie 和网站数据？")
      alert.informativeText = L("You will be signed out of every site in the built-in browser.", "内置浏览器里的所有网站都会退出登录。")
      alert.addButton(withTitle: L("Clear", "清除"))
      alert.addButton(withTitle: L("Cancel", "取消"))
      alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { browser.clearData() } }
    })
    menu.popUp(positioning: nil, at: NSPoint(x: more.frame.minX, y: more.frame.minY - 4), in: bar)
  }

  /// The page stays alive in `Browser`; only its place on screen goes.
  override func close() {
    watcher?.stop()
    if page.web.superview === self { page.web.removeFromSuperview() }
    super.close()
  }
}

private final class AddressField: NSTextField {
  var onFocus: (() -> Void)?
  var beforeEditing: (() -> Void)?
  override func becomeFirstResponder() -> Bool {
    beforeEditing?()
    let accepted = super.becomeFirstResponder()
    if accepted { onFocus?() }
    return accepted
  }
}

/// Asks for an agent, over the top of every window. It never takes the
/// keyboard, so typing cannot approve anything.
final class BrowserRequestBar: NSView {
  private let browser: Browser
  private let title = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: "")
  private let stack = NSStackView()
  private var shown: UUID?
  private let note = NSTextField()

  init(_ browser: Browser) {
    self.browser = browser
    super.init(frame: .zero)
    wantsLayer = true
    title.font = .ui(ofSize: 12, weight: .semibold)
    detail.font = .ui(ofSize: 11)
    title.textColor = Theme.text
    detail.textColor = Theme.muted
    layer?.cornerRadius = 12
    layer?.borderWidth = 1
    for label in [title, detail] {
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    [title, detail, stack].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }

  func update() {
    let approval = browser.approval, handoff = browser.handoff
    let id = approval?.id ?? handoff?.id
    isHidden = id == nil
    guard let id, id != shown else { shown = id; return }
    shown = id
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    func button(_ text: String, _ action: @escaping () -> Void) {
      let button = ClosureButton(text, action)
      button.refusesFirstResponder = true
      stack.addArrangedSubview(button)
    }
    if let approval {
      let site = BrowserRules.site(approval.url)
      let who = approval.session.flatMap { browser.app.store.sessions[$0]?.label } ?? L("An agent", "Agent")
      title.stringValue = L("\(who) wants to use \(site)", "\(who) 想要操作 \(site)")
      detail.stringValue = approval.detail
      button(L("Deny", "拒绝")) { [browser] in browser.answer(id, .deny) }
      if approval.action != "eval", !site.isEmpty { button(L("Always Allow This Site", "始终允许此网站")) { [browser] in browser.answer(id, .site) } }
      button(L("Allow Once", "允许一次")) { [browser] in browser.answer(id, .once) }
    } else if let handoff {
      title.stringValue = L("Your turn", "需要你操作")
      detail.stringValue = handoff.reason
      button(L("Cancel", "取消")) { [browser] in browser.answer(id, .deny) }
      button(L("Show Page", "显示网页")) { [browser] in browser.reveal(handoff.page) }
      note.stringValue = ""
      note.placeholderString = L("Note for the agent, optional", "给 Agent 的备注，可不填")
      note.setAccessibilityLabel(note.placeholderString)
      note.font = .ui(ofSize: 12)
      note.controlSize = .small
      note.bezelStyle = .roundedBezel
      note.widthAnchor.constraint(equalToConstant: 170).isActive = true
      stack.insertArrangedSubview(note, at: 0)
      button(L("Done, Continue", "已完成，继续")) { [browser, note] in browser.answer(id, .once, note: note.stringValue) }
    }
    detail.toolTip = detail.stringValue
    needsLayout = true
  }

  override func layout() {
    super.layout()
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = Theme.popover.cgColor
      layer?.borderColor = Theme.borderStrong.cgColor
    }
    let size = stack.fittingSize
    stack.frame = NSRect(x: bounds.width - size.width - 12, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    let room = max(0, stack.frame.minX - 26)
    title.frame = NSRect(x: 14, y: 8, width: room, height: 16)
    detail.frame = NSRect(x: 14, y: 25, width: room, height: 15)
  }
}

private final class ClosureButton: NSButton {
  private let run: () -> Void
  init(_ title: String, _ run: @escaping () -> Void) {
    self.run = run
    super.init(frame: .zero)
    self.title = title
    bezelStyle = .rounded
    controlSize = .small
    target = self
    action = #selector(fire)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  @objc private func fire() { run() }
}
