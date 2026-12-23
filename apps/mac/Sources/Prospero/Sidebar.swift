import AppKit
import ProsperoKit

/// Projects and their sessions.
final class Sidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
  private final class Node: NSObject {
    enum Kind: Equatable { case header(String), project(String), session(String), more(String, Int), note(String) }
    let key: String
    var kind: Kind
    var children: [Node] = []
    init(_ key: String, _ kind: Kind) { self.key = key; self.kind = kind }
  }

  private let model: WindowModel
  private var app: AppModel { model.app }
  private let outline = SidebarOutline()
  private let search = NSSearchField()
  private let footer = NSButton(title: "", target: nil, action: nil)
  private var roots: [Node] = []
  private var nodes: [String: Node] = [:]
  private var shape: [String] = []
  private var expandedLists: Set<String> = []
  private var query = ""
  private var found: [Session] = []
  private var searching: Task<Void, Never>?
  private var watcher: Watcher?
  private static let preview = 6

  init(_ model: WindowModel) { self.model = model; super.init(nibName: nil, bundle: nil) }
  required init?(coder: NSCoder) { fatalError("not used") }

  override func loadView() {
    let root = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
    search.placeholderString = L("Search sessions", "搜索会话")
    search.delegate = self
    search.controlSize = .regular
    outline.addTableColumn(NSTableColumn(identifier: .init("main")))
    outline.outlineTableColumn = outline.tableColumns[0]
    outline.headerView = nil
    outline.style = .sourceList
    outline.rowSizeStyle = .custom
    outline.indentationPerLevel = 10
    outline.floatsGroupRows = false
    outline.dataSource = self
    outline.delegate = self
    outline.target = self
    outline.action = #selector(clicked)
    outline.doubleAction = #selector(doubleClicked)
    outline.onReturn = { [weak self] in self?.activate(self?.outline.selectedRow ?? -1) }
    outline.menuFor = { [weak self] row in self?.menu(row) }
    outline.setAccessibilityLabel(L("Sessions", "会话"))
    let scroll = NSScrollView()
    scroll.documentView = outline
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    let new = IconButton("square.and.pencil", L("New Session", "新建会话")) { [weak self] in self?.controller?.newSession(nil) }
    let add = IconButton("folder.badge.plus", L("Add Project", "添加项目")) { [weak self] in
      guard let self else { return }
      app.chooseProject(in: view.window)
    }
    footer.isBordered = false
    footer.refusesFirstResponder = true
    footer.target = self
    footer.action = #selector(footerClicked)
    footer.font = .systemFont(ofSize: 11)
    footer.contentTintColor = .secondaryLabelColor
    footer.alignment = .left
    for item in [search, scroll, new, add, footer] as [NSView] {
      item.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(item)
    }
    NSLayoutConstraint.activate([
      new.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8), new.topAnchor.constraint(equalTo: root.topAnchor, constant: 7),
      new.widthAnchor.constraint(equalToConstant: 26), new.heightAnchor.constraint(equalToConstant: 24),
      add.trailingAnchor.constraint(equalTo: new.leadingAnchor, constant: -2), add.centerYAnchor.constraint(equalTo: new.centerYAnchor),
      add.widthAnchor.constraint(equalToConstant: 26), add.heightAnchor.constraint(equalToConstant: 24),
      search.topAnchor.constraint(equalTo: root.topAnchor, constant: 40),
      search.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10), search.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
      scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),
      footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14), footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
      footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8), footer.heightAnchor.constraint(equalToConstant: 18),
    ])
    view = root
  }

  private var controller: WindowController? { view.window?.windowController as? WindowController }

  override func viewDidLoad() {
    super.viewDidLoad()
    watcher = Watcher { [weak self] in self?.rebuild() }
  }

  // MARK: Content

  private func node(_ key: String, _ kind: Node.Kind, _ children: [Node] = []) -> Node {
    let node = nodes[key] ?? Node(key, kind)
    node.kind = kind
    node.children = children
    nodes[key] = node
    return node
  }

  private func rebuild() {
    let values = app.preferences.values, sessions = app.store.sessions
    let live = app.sorted(sessions.values.filter { !$0.isArchived })
    var next: [Node] = []
    if !query.isEmpty {
      let local = app.sorted(sessions.values.filter { matches($0) })
      var seen = Set<String>()
      let hits = (local + found).filter { seen.insert($0.id).inserted }.prefix(120)
      next = hits.map { node("find/\($0.id)", .session($0.id)) }
      if next.isEmpty { next = [node("none", .note(L("No sessions found", "没有找到会话")))] }
    } else {
      let waiting = live.filter(\.needsAttention)
      if !waiting.isEmpty {
        next.append(node("h/attention", .header(L("Needs Attention", "等待处理"))))
        next += waiting.map { node("attention/\($0.id)", .session($0.id)) }
      }
      let pinned = live.filter { values.pinnedSessions.contains($0.id) }
      if !pinned.isEmpty {
        next.append(node("h/pinned", .header(L("Pinned", "已置顶"))))
        next += pinned.map { node("pinned/\($0.id)", .session($0.id)) }
      }
      next.append(node("h/projects", .header(L("Projects", "项目"))))
      let byProject = Dictionary(grouping: live) { $0.workspace }
      let projects = app.projects
      next += projects.map { path in
        let all = byProject[path] ?? []
        let important = all.prefix { $0.needsAttention || values.unreadSessions.contains($0.id) || $0.status == .running || values.pinnedSessions.contains($0.id) }.count
        let count = expandedLists.contains(path) ? all.count : min(all.count, max(important, Self.preview))
        var children = all.prefix(count).map { node("project/\(path)/\($0.id)", .session($0.id)) }
        if count < all.count { children.append(node("more/\(path)", .more(path, all.count - count))) }
        return node("project/\(path)", .project(path), children)
      }
      if projects.isEmpty, app.store.loaded { next.append(node("empty", .note(L("Add a project to begin", "添加一个项目开始使用")))) }
    }
    roots = next
    let newShape = next.flatMap { root in [root.key] + root.children.map(\.key) }
    if newShape != shape {
      shape = newShape
      let used = Set(newShape)
      nodes = nodes.filter { used.contains($0.key) }
      outline.reloadData()
      for root in next where !root.children.isEmpty && !values.collapsed.contains(root.key) { outline.expandItem(root) }
    } else {
      outline.enumerateAvailableRowViews { row, _ in self.configure(row) }
    }
    markSelection()
    footer.title = app.daemonStatus
    footer.toolTip = app.daemonProblem
  }

  private func matches(_ session: Session) -> Bool {
    session.title.localizedCaseInsensitiveContains(query) || app.projectName(session.workspace).localizedCaseInsensitiveContains(query)
  }

  private func markSelection() {
    let current = model.current
    var target = -1
    for row in 0..<outline.numberOfRows {
      if case .session(let id) = (outline.item(atRow: row) as? Node)?.kind, id == current {
        target = row
        // Prefer the row that is already selected, or the one in its project.
        if row == outline.selectedRow || (outline.item(atRow: row) as? Node)?.key.hasPrefix("project/") == true { break }
      }
    }
    if target != outline.selectedRow {
      if target >= 0 { outline.selectRowIndexes([target], byExtendingSelection: false) } else { outline.deselectAll(nil) }
    }
  }

  func controlTextDidChange(_ notification: Notification) {
    query = String(search.stringValue.trimmingCharacters(in: .whitespaces).prefix(500))
    found = []
    rebuild()
    searching?.cancel()
    let text = query
    guard !text.isEmpty, let client = app.store.client else { return }
    searching = Task {
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }
      async let active = try? client.sessions(archived: false, text: text, limit: 60)
      async let archived = try? client.sessions(archived: true, text: text, limit: 60)
      let result = (await active?.items ?? []) + (await archived?.items ?? [])
      guard !Task.isCancelled, text == query else { return }
      found = result
      result.forEach(app.store.adopt)
      rebuild()
    }
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.cancelOperation(_:)):
      search.stringValue = ""
      controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
      controller?.focusTerminal()
    case #selector(NSResponder.insertNewline(_:)):
      if let row = (0..<outline.numberOfRows).first(where: { if case .session = (outline.item(atRow: $0) as? Node)?.kind { true } else { false } }) { activate(row) }
    case #selector(NSResponder.moveDown(_:)): view.window?.makeFirstResponder(outline)
    default: return false
    }
    return true
  }

  func focusSearch() { view.window?.makeFirstResponder(search) }

  // MARK: Actions

  @objc private func footerClicked() { if app.store.link != .online { app.startDaemon() } }

  @objc private func clicked() { activate(outline.clickedRow) }
  @objc private func doubleClicked() {
    if case .session(let id) = (outline.item(atRow: outline.clickedRow) as? Node)?.kind, let session = app.store.sessions[id] {
      app.rename(session, in: view.window)
    }
  }

  private func activate(_ row: Int) {
    guard row >= 0, let node = outline.item(atRow: row) as? Node else { return }
    switch node.kind {
    case .session(let id):
      model.open(id)
      controller?.focusTerminal()
    case .project: toggle(node)
    case .more(let path, _): expandedLists.insert(path); rebuild()
    case .header, .note: break
    }
  }

  private func toggle(_ node: Node) {
    if outline.isItemExpanded(node) { outline.animator().collapseItem(node); app.preferences.values.collapsed.insert(node.key) }
    else { outline.animator().expandItem(node); app.preferences.values.collapsed.remove(node.key) }
    if let row = outline.view(atColumn: 0, row: outline.row(forItem: node), makeIfNecessary: false) as? SidebarRow { row.expanded = outline.isItemExpanded(node) }
    markSelection()
  }

  private func menu(_ row: Int) -> NSMenu? {
    guard let node = outline.item(atRow: row) as? Node else { return nil }
    let menu = NSMenu()
    switch node.kind {
    case .session(let id):
      guard let session = app.store.sessions[id] else { return nil }
      let unread = app.preferences.values.unreadSessions.contains(id), pinned = app.preferences.values.pinnedSessions.contains(id)
      menu.addItem(ActionItem(L("Open in New Window", "在新窗口打开")) { [app] in
        let window = app.openWindow()
        window.model.open(id)
      })
      menu.addItem(ActionItem(unread ? L("Mark as Read", "标为已读") : L("Mark as Unread", "标为未读")) { [app] in
        if unread { app.markRead(id) } else { app.preferences.values.unreadSessions.insert(id) }
      })
      menu.addItem(ActionItem(L("Rename…", "重命名…")) { [weak self] in self?.app.rename(session, in: self?.view.window) })
      menu.addItem(ActionItem(pinned ? L("Unpin", "取消置顶") : L("Pin", "置顶")) { [app] in app.togglePin(session: id) })
      menu.addItem(ActionItem(session.isArchived ? L("Resume", "恢复") : L("Archive", "归档")) { [app] in app.setArchived(session, !session.isArchived) })
      menu.addItem(.separator())
      menu.addItem(ActionItem(L("Reveal in Finder", "在访达中显示")) { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.workspace) })
    case .project(let path):
      let pinned = app.preferences.values.pinnedProjects.contains(path)
      menu.addItem(ActionItem(L("New Session…", "新建会话…")) { [weak self] in self?.controller?.newSession(in: path) })
      menu.addItem(ActionItem(L("New Terminal", "新建终端")) { [model] in model.app.newTerminal(in: path) { model.open($0.id) } })
      menu.addItem(.separator())
      menu.addItem(ActionItem(L("Reveal in Finder", "在访达中显示")) { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) })
      menu.addItem(ActionItem(L("Rename…", "重命名…")) { [weak self] in self?.app.renameProject(path, in: self?.view.window) })
      menu.addItem(ActionItem(pinned ? L("Unpin", "取消置顶") : L("Pin", "置顶")) { [app] in app.togglePin(project: path) })
      menu.addItem(.separator())
      for (title, byName) in [(L("Sort by Recent", "按最近使用排序"), false), (L("Sort by Name", "按名称排序"), true)] {
        let item = ActionItem(title) { [app] in app.preferences.values.sortByName = byName }
        item.state = app.preferences.values.sortByName == byName ? .on : .off
        menu.addItem(item)
      }
    default: return nil
    }
    return menu
  }

  // MARK: Outline

  func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Node)?.children.count ?? (item == nil ? roots.count : 0) }
  func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? Node)?.children[index] ?? roots[index] }
  func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { !((item as? Node)?.children.isEmpty ?? true) }
  func outlineView(_ view: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { false }
  func outlineView(_ view: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    if case .header = (item as? Node)?.kind { return 26 }
    return 28
  }
  func outlineView(_ view: NSOutlineView, shouldSelectItem item: Any) -> Bool {
    if case .session = (item as? Node)?.kind { true } else { false }
  }

  func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
    guard let node = item as? Node else { return nil }
    let cell = view.makeView(withIdentifier: SidebarRow.identifier, owner: nil) as? SidebarRow ?? SidebarRow()
    fill(cell, node)
    return cell
  }

  private func configure(_ row: NSTableRowView) {
    guard let cell = row.view(atColumn: 0) as? SidebarRow else { return }
    if let node = outline.item(atRow: outline.row(for: row)) as? Node { fill(cell, node) }
  }

  private func fill(_ cell: SidebarRow, _ node: Node) {
    switch node.kind {
    case .header(let title): cell.show(title, style: .header)
    case .note(let title): cell.show(title, style: .note)
    case .more(_, let count): cell.show(L("Show \(count) more", "再显示 \(count) 个"), style: .note)
    case .project(let path):
      let active = app.store.workspaces.first { $0.workspace == path }?.summary.active ?? 0
      cell.show(app.projectName(path), style: .project, detail: active > 0 ? String(active) : "", tip: path)
      cell.expanded = outline.isItemExpanded(node)
      cell.hover = ("plus", L("New Terminal", "新建终端"), { [model] in model.app.newTerminal(in: path) { model.open($0.id) } })
    case .session(let id):
      guard let session = app.store.sessions[id] else { return }
      let agent = Session.agentNames[session.agent.rawValue] ?? session.agent.rawValue
      let label = session.label, inProject = node.key.hasPrefix("project/")
      cell.show(label, style: .session, detail: inProject ? (label == agent ? "" : agent) : app.projectName(session.workspace),
        mark: Mark(session, unread: app.preferences.values.unreadSessions.contains(id)), tip: "\(session.title)\n\(session.workspace)")
      cell.hover = session.isArchived ? nil : ("archivebox", L("Archive", "归档"), { [app] in app.setArchived(session, true) })
    }
  }
}

/// The dot in front of a session.
enum Mark: Equatable {
  case none, waiting, running, unread, failed
  init(_ session: Session, unread: Bool) {
    self = session.needsAttention ? .waiting : session.busySince != nil || session.status == .starting ? .running
      : session.status == .failed && !session.isArchived ? .failed : unread ? .unread : .none
  }
  var color: NSColor? {
    switch self {
    case .none: nil
    case .waiting: .systemOrange
    case .running: .systemGreen
    case .unread: .controlAccentColor
    case .failed: .systemRed
    }
  }
  var spoken: String {
    switch self {
    case .none: ""
    case .waiting: L("waiting for you", "等待你处理")
    case .running: L("working", "运行中")
    case .unread: L("unread", "未读")
    case .failed: L("failed", "失败")
    }
  }
}

final class SidebarOutline: NSOutlineView {
  var onReturn: (() -> Void)?
  var menuFor: ((Int) -> NSMenu?)?
  override func keyDown(with event: NSEvent) { if event.keyCode == 36 { onReturn?() } else { super.keyDown(with: event) } }
  override func menu(for event: NSEvent) -> NSMenu? { menuFor?(row(at: convert(event.locationInWindow, from: nil))) }
  /// Sidebar rows are commands. The terminal keeps the keyboard on a click.
  override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { responder is NSControl }
}

final class SidebarRow: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("row")
  enum Style { case header, project, session, note }
  private let title = NSTextField(labelWithString: "")
  private let detail = NSTextField(labelWithString: "")
  private let dot = NSView()
  private let chevron = NSImageView()
  private var button: IconButton?
  private var hovering = false { didSet { updateHover() } }
  private var style = Style.note
  var hover: (symbol: String, label: String, action: () -> Void)? { didSet { updateHover() } }
  var expanded = false { didSet { chevron.frameCenterRotation = 0; needsLayout = true
    chevron.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold)) } }

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    dot.wantsLayer = true
    dot.layer?.cornerRadius = 3.5
    chevron.contentTintColor = .tertiaryLabelColor
    for label in [title, detail] { label.lineBreakMode = .byTruncatingTail; label.cell?.usesSingleLineMode = true }
    detail.font = .systemFont(ofSize: 11)
    detail.textColor = .tertiaryLabelColor
    detail.alignment = .right
    [title, detail, dot, chevron].forEach(addSubview)
    textField = title
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  func show(_ text: String, style: Style, detail more: String = "", mark: Mark = .none, tip: String? = nil) {
    self.style = style
    hover = nil
    title.stringValue = text
    detail.stringValue = more
    toolTip = tip
    title.font = .systemFont(ofSize: style == .header ? 11 : 13, weight: style == .header ? .semibold : style == .project ? .medium : .regular)
    title.textColor = style == .header || style == .note ? .secondaryLabelColor : .labelColor
    dot.isHidden = mark == .none
    dot.layer?.backgroundColor = mark.color?.cgColor
    chevron.isHidden = style != .project
    pulse(mark == .running)
    setAccessibilityLabel([text, more, mark.spoken].filter { !$0.isEmpty }.joined(separator: ", "))
    needsLayout = true
  }

  private func pulse(_ on: Bool) {
    let key = "pulse"
    if !on || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { dot.layer?.removeAnimation(forKey: key); return }
    guard dot.layer?.animation(forKey: key) == nil else { return }
    let animation = CABasicAnimation(keyPath: "opacity")
    animation.fromValue = 1; animation.toValue = 0.35; animation.duration = 0.9
    animation.autoreverses = true; animation.repeatCount = .infinity
    dot.layer?.add(animation, forKey: key)
  }

  private func updateHover() {
    if hovering, let hover {
      if button == nil {
        let new = IconButton(hover.symbol, hover.label, size: 11) { [weak self] in self?.hover?.action() }
        button = new
        addSubview(new)
        needsLayout = true
      }
    } else { button?.removeFromSuperview(); button = nil }
    detail.isHidden = button != nil
  }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }
  override func prepareForReuse() { super.prepareForReuse(); hovering = false }

  override func layout() {
    super.layout()
    let middle = bounds.midY
    let left: CGFloat = style == .header ? 2 : style == .note ? 18 : 18
    chevron.frame = NSRect(x: 0, y: middle - 7, width: 14, height: 14)
    dot.frame = NSRect(x: 4, y: middle - 3.5, width: 7, height: 7)
    let wanted = detail.stringValue.isEmpty ? 0 : min(detail.intrinsicContentSize.width + 4, bounds.width * 0.4)
    let right = button != nil ? 28 : wanted
    let height = title.intrinsicContentSize.height
    title.frame = NSRect(x: left, y: middle - height / 2, width: max(0, bounds.width - left - right - (right > 0 ? 6 : 0)), height: height)
    detail.frame = NSRect(x: bounds.width - wanted, y: middle - 7, width: wanted, height: 14)
    button?.frame = NSRect(x: bounds.width - 26, y: middle - 11, width: 26, height: 22)
  }
}
