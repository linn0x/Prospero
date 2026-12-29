import AppKit
import ProsperoKit

/// Projects and their sessions.
final class Sidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
  private final class Node: NSObject {
    enum Kind: Equatable { case header(String), project(String), session(String), swarm(String), bot(String), more(String, Int), note(String), act(String) }
    let key: String
    var kind: Kind
    var children: [Node] = []
    init(_ key: String, _ kind: Kind) { self.key = key; self.kind = kind }
  }

  private let model: WindowModel
  private var app: AppModel { model.app }
  private let outline = SidebarOutline()
  private let search = NSTextField()
  private var frame: SidebarFrame { view as! SidebarFrame }
  var pages: NSView? { frame.pages }
  func pose(open: CGFloat, full: CGFloat, top: CGFloat) { frame.pose(open: open, full: full, top: top) }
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
    search.placeholderAttributedString = NSAttributedString(string: L("Search sessions, status or path", "搜索会话、状态或路径"),
      attributes: [.font: NSFont.ui(ofSize: 12), .foregroundColor: Theme.muted])
    search.font = .ui(ofSize: 12)
    search.textColor = Theme.text
    search.isBordered = false
    search.drawsBackground = false
    search.focusRingType = .none
    search.cell?.isScrollable = true
    search.cell?.usesSingleLineMode = true
    search.delegate = self
    search.setAccessibilityLabel(L("Search sessions", "搜索会话"))
    outline.addTableColumn(NSTableColumn(identifier: .init("main")))
    outline.outlineTableColumn = outline.tableColumns[0]
    outline.headerView = nil
    outline.style = .plain
    outline.backgroundColor = .clear
    outline.selectionHighlightStyle = .none
    outline.intercellSpacing = .zero
    outline.rowSizeStyle = .custom
    outline.indentationPerLevel = 0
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
    scroll.automaticallyAdjustsContentInsets = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    let ink = Theme.text
    view = SidebarFrame(search: search, scroll: scroll,
      new: IconButton("plus", L("New Session", "新建会话"), title: L("New Session", "新建会话"), size: 15, font: .ui(ofSize: 13, weight: .medium), radius: 8, tint: ink) { [weak self] in if let self { if app.preferences.values.assistantMode { controller?.newBot(nil) } else { controller?.newSession(nil) } } },
      coding: IconButton(nil, L("Coding", "编码"), title: L("Coding", "编码"), font: .ui(ofSize: 12, weight: .medium), radius: 7, tint: ink) { [weak self] in self?.setMode(assistant: false) },
      assistant: IconButton(nil, L("Assistant", "助理"), title: L("Assistant", "助理"), font: .ui(ofSize: 12, weight: .medium), radius: 7, tint: ink) { [weak self] in self?.setMode(assistant: true) },
      toggle: IconButton("panel-left", L("Toggle Sidebar (⌘B)", "收起或展开侧边栏 (⌘B)"), radius: 8) { [weak self] in self?.controller?.switchSidebar(nil) },
      find: IconButton("search", L("Search sessions", "搜索会话"), radius: 8) { [weak self] in if let self { if frame.searching { endSearch() } else { focusSearch() } } },
      add: IconButton("folder-plus", L("Add Workspace", "新增工作区")) { [weak self] in if let self { app.chooseProject(in: view.window) } },
      more: IconButton("ellipsis", L("Workspace Actions", "工作区更多操作")) { [weak self] in self?.showMore() },
      daemon: IconButton(nil, "Daemon", title: "Daemon", font: .ui(ofSize: 12), radius: 8) { [weak self] in self?.daemonClicked() },
      settings: IconButton("settings", L("Settings (⌘,)", "设置 (⌘,)"), title: L("Settings", "设置"), size: 16, font: .ui(ofSize: 13), radius: 8, tint: ink) { [weak self] in if let self { if model.page == nil { controller?.showSettings(nil) } else { model.page = nil } } })
  }

  private func setMode(assistant: Bool) {
    guard app.preferences.values.assistantMode != assistant else { return }
    if !query.isEmpty { endSearch() }
    app.preferences.values.assistantMode = assistant
    rebuild()
  }

  private func showMore() {
    let menu = NSMenu()
    menu.addItem(.sectionHeader(title: L("Workspaces", "工作区")))
    menu.addItem(ActionItem(L("New Swarm…", "新建 Swarm…"), icon: "users") { [weak self] in self?.controller?.newSwarm(nil) })
    menu.addItem(ActionItem(L("Archived Sessions", "已归档聊天"), icon: "archive") { [weak self] in self?.controller?.showArchived(nil) })
    menu.addItem(ActionItem(L("Add Workspace", "添加工作区"), icon: "folder-plus") { [weak self] in if let self { app.chooseProject(in: view.window) } })
    menu.addItem(ActionItem(L("Add Remote Folder", "添加远程文件夹"), icon: "monitor") { [model] in model.show(.computers) })
    menu.addItem(ActionItem(L("Expand All", "全部展开"), icon: "chevrons-up-down") { [weak self] in self?.expandAll(true) })
    menu.addItem(ActionItem(L("Collapse All", "全部折叠"), icon: "chevrons-down-up") { [weak self] in self?.expandAll(false) })
    menu.addItem(.separator())
    menu.addItem(.sectionHeader(title: L("Sort By", "排序方式")))
    for (title, icon, byName) in [(L("Recent", "最近使用"), "clock-3", false), (L("Name", "名称"), "arrow-down-a-z", true)] {
      let item = ActionItem(title, icon: icon) { [app] in app.preferences.values.sortByName = byName }
      item.state = app.preferences.values.sortByName == byName ? .on : .off
      menu.addItem(item)
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4 - menu.size.height), in: frame.more)
  }

  private func expandAll(_ open: Bool) {
    let keys = Set((app.places + [Bot.place]).map { "project/\($0)" })
    if open { app.preferences.values.collapsed.subtract(keys) } else { app.preferences.values.collapsed.formUnion(keys) }
    for root in roots where !root.children.isEmpty { if open { outline.expandItem(root) } else { outline.collapseItem(root) } }
    outline.enumerateAvailableRowViews { row, _ in self.configure(row) }
    markSelection()
  }

  private func daemonClicked() {
    if app.store.link == .online { model.show(.service) } else { app.startDaemon() }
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

  private var searchFailed = false
  private func rebuild() {
    let values = app.preferences.values, sessions = app.store.sessions
    let live = app.sorted(sessions.values.filter { !$0.isArchived })
    var next: [Node] = []
    if values.assistantMode {
      // The assistant's side: only the Bots, as the phone keeps them apart from coding.
      let bots = app.bots.items.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
      next = bots.map { node("bot/\($0.id)", .bot($0.id)) }
      if next.isEmpty {
        let text = !query.isEmpty ? L("No Bots found", "没有找到 Bot") : app.bots.problem != nil && app.store.link == .online ? L("Bots could not be loaded", "无法加载 Bot") : app.bots.loaded ? L("Create a Bot to begin", "新建一个 Bot 开始使用") : ""
        if !text.isEmpty { next = [node("bots", .note(text))] }
      }
    } else if !query.isEmpty {
      let local = app.sorted(sessions.values.filter { matches($0) })
      var seen = Set<String>()
      let hits = (local + found).filter { seen.insert($0.id).inserted }.prefix(120)
      next = app.swarms.items.filter { $0.title.localizedCaseInsensitiveContains(query) }.map { node("find/\($0.id)", .swarm($0.id)) }
        + hits.map { node("find/\($0.id)", .session($0.id)) }
      if searchFailed { next.append(node("act/search", .act(L("Older sessions could not be searched. Try again", "未能搜索较早的会话，点击重试")))) }
      else if next.isEmpty { next = [node("none", .note(L("No sessions found", "没有找到会话")))] }
    } else {
      let waiting = live.prefix { app.attention(for: $0).rank < 2 }
      if !waiting.isEmpty {
        next.append(node("h/attention", .header(L("Needs Attention", "等待处理") + "  \(waiting.count)")))
        if !values.collapsed.contains("h/attention") { next += waiting.map { node("attention/\($0.id)", .session($0.id)) } }
      }
      let pinned = live.dropFirst(waiting.count).filter { values.pinnedSessions.contains($0.id) }
      if !pinned.isEmpty {
        next.append(node("h/pinned", .header(L("Pinned", "已置顶"))))
        next += pinned.map { node("pinned/\($0.id)", .session($0.id)) }
      }
      // The heading above the list is enough when nothing comes before the workspaces.
      if !next.isEmpty { next.append(node("h/projects", .header(L("Workspaces", "工作区")))) }
      let byProject = Dictionary(grouping: live.filter { !app.isInner($0) }) { $0.workspace }
      let projects = app.places
      next += projects.map { path in
        if let remote = app.remotes.workspace(path) {
          return node("project/\(path)", .project(path), app.remotes.terminals(in: remote).map { node("project/\(path)/\($0.id)", .session(RemoteSession.id($0.id, on: remote.host))) })
        }
        let all = byProject[path] ?? []
        let important = all.prefix { app.attention(for: $0).rank < 3 || values.pinnedSessions.contains($0.id) }.count
        let count = expandedLists.contains(path) ? all.count : min(all.count, max(important, Self.preview))
        var children = all.prefix(count).map { node("project/\(path)/\($0.id)", .session($0.id)) }
        children = app.swarms.active(in: path).map { node("project/\(path)/\($0.id)", .swarm($0.id)) } + children
        if count < all.count { children.append(node("more/\(path)", .more(path, all.count - count))) }
        else if expandedLists.contains(path), all.count > max(important, Self.preview) { children.append(node("act/fewer/\(path)", .act(L("Show fewer", "收起")))) }
        return node("project/\(path)", .project(path), children)
      }
      if projects.isEmpty, app.store.loaded { next.append(node("empty", .note(L("Add a workspace to begin", "添加一个工作区开始使用")))) }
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
    let link = app.store.link, starting = link != .online && (app.daemonState == .starting || link == .connecting)
    frame.update(assistant: values.assistantMode, rail: model.rail, settings: model.page != nil, pages: { [model] in PageList.make(model) }, daemon: link == .online ? Theme.green : starting ? Theme.yellow : Theme.red,
      online: link == .online, status: app.daemonStatus, problem: app.daemonProblem)
  }

  private func matches(_ session: Session) -> Bool {
    session.title.localizedCaseInsensitiveContains(query) || session.workspace.localizedCaseInsensitiveContains(query)
      || Mark(session, app.attention(for: session)).spoken.localizedCaseInsensitiveContains(query) || app.projectName(session.workspace).localizedCaseInsensitiveContains(query)
  }

  private func markSelection() {
    let current = model.page == nil ? model.current : nil
    var target = -1
    for row in 0..<outline.numberOfRows {
      let shown: String? = switch (outline.item(atRow: row) as? Node)?.kind { case .session(let id): id; case .swarm(let id): SwarmSummary.pane(id); case .bot(let id): Bot.pane(id); default: nil }
      if let shown, shown == current {
        target = row
        // Prefer the row that is already selected, or the one in its project.
        if row == outline.selectedRow || (outline.item(atRow: row) as? Node)?.key.hasPrefix("project/") == true { break }
      }
    }
    if target != outline.selectedRow {
      if target >= 0 { outline.selectRowIndexes([target], byExtendingSelection: false) } else { outline.deselectAll(nil) }
    }
  }

  func controlTextDidChange(_ notification: Notification) { look() }
  private func look() {
    query = String(search.stringValue.trimmingCharacters(in: .whitespaces).prefix(500))
    found = []
    searchFailed = false
    rebuild()
    searching?.cancel()
    let text = query
    guard !text.isEmpty, !app.preferences.values.assistantMode, let client = app.store.client else { return }
    searching = Task {
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }
      async let active = try? client.sessions(archived: false, text: text, limit: 60)
      async let archived = try? client.sessions(archived: true, text: text, limit: 60)
      let both = (await active, await archived), result = (both.0?.items ?? []) + (both.1?.items ?? [])
      guard !Task.isCancelled, text == query else { return }
      searchFailed = both.0 == nil || both.1 == nil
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

  func focusSearch() { frame.searching = true; frame.layoutSubtreeIfNeeded(); view.window?.makeFirstResponder(search) }
  private func endSearch() {
    if !search.stringValue.isEmpty { search.stringValue = ""; controlTextDidChange(Notification(name: NSControl.textDidChangeNotification)) }
    if search.currentEditor() != nil { view.window?.makeFirstResponder(nil) }
    frame.searching = false
  }
  func controlTextDidEndEditing(_ notification: Notification) { if search.stringValue.isEmpty { frame.searching = false } }

  // MARK: Actions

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
      model.visit(id)
      controller?.focusTerminal()
    case .swarm(let id): model.open(SwarmSummary.pane(id))
    case .bot(let id): model.show(bot: id)
    case .project(let path):
      if node.children.isEmpty, let remote = app.remotes.workspace(path) { model.open(remote) } else { toggle(node) }
    case .more(let path, _): expandedLists.insert(path); rebuild()
    case .act:
      if node.key == "act/search" { look() } else { expandedLists.remove(String(node.key.dropFirst("act/fewer/".count))); rebuild() }
    case .header where node.key == "h/attention":
      if app.preferences.values.collapsed.remove(node.key) == nil { app.preferences.values.collapsed.insert(node.key) }
    case .header, .note: break
    }
  }

  private func toggle(_ node: Node) {
    if outline.isItemExpanded(node) { outline.animator().collapseItem(node); app.preferences.values.collapsed.insert(node.key) }
    else { outline.animator().expandItem(node); app.preferences.values.collapsed.remove(node.key) }
    if let row = outline.view(atColumn: 0, row: outline.row(forItem: node), makeIfNecessary: false) as? SidebarRow { fill(row, node) }
    markSelection()
  }

  private func menu(_ row: Int) -> NSMenu? {
    guard let node = outline.item(atRow: row) as? Node else { return nil }
    let menu = NSMenu()
    switch node.kind {
    case .session(let id) where RemoteSession.parse(id) != nil:
      menu.addItem(.sectionHeader(title: app.name(id) ?? ""))
      menu.addItem(ActionItem(L("End Terminal…", "结束终端…"), icon: "circle-stop") { [app] in app.remotes.end(id) })
    case .session(let id):
      guard let session = app.store.sessions[id] else { return nil }
      let state = app.attention(for: session), pinned = app.preferences.values.pinnedSessions.contains(id)
      menu.addItem(.sectionHeader(title: session.label))
      if (state.waiting || state.finished) && !app.isVisible(id) {
        menu.addItem(ActionItem(state.unread ? L("Mark as Read", "标记为已读") : L("Mark as Unread", "标记为未读"), icon: state.unread ? "mail-open" : "mail") { [app] in
          if state.unread { app.markRead(id) } else { app.preferences.values.sessionReadAt[id] = nil }
        })
      }
      menu.addItem(ActionItem(L("Rename…", "编辑名称"), icon: "pencil") { [weak self] in self?.app.rename(session, in: self?.view.window) })
      menu.addItem(ActionItem(L("Open in New Window", "在新窗口打开"), icon: "app-window") { [app] in app.openWindow().model.open(id) })
      if model.canPlace(id) {
        menu.addItem(ActionItem(L("Open to the Right", "在右侧打开"), icon: "columns-2") { [model] in model.place(id, .right) })
        menu.addItem(ActionItem(L("Open Below", "在下方打开"), icon: "rows-2") { [model] in model.place(id, .down) })
      }
      if ![.shell, .custom].contains(session.agent) {
        menu.addItem(ActionItem(L("Branch Chat", "从此对话分支"), icon: "git-branch") { [app, model] in
          app.perform(L("Could not branch the chat", "无法创建对话分支")) { client in
            let new = try await client.fork(id)
            app.store.adopt(new)
            model.open(new.id)
          }
        })
      }
      if session.agent != .custom {
        menu.addItem(ActionItem(L("New Session with These Settings", "按此配置新建会话"), icon: "copy") { [app, model] in app.duplicate(session) { model.open($0) } })
      }
      menu.addItem(.separator())
      menu.addItem(ActionItem(pinned ? L("Unpin", "取消置顶") : L("Pin", "置顶"), icon: pinned ? "pin-off" : "pin") { [app] in app.togglePin(session: id) })
      if !(session.isArchived && session.agent == .custom) {
        menu.addItem(ActionItem(session.isArchived ? L("Resume Session", "恢复会话") : L("Archive Session", "归档会话"), icon: session.isArchived ? "archive-restore" : "archive", enabled: !app.busy.contains(id)) { [app] in app.setArchived(session, !session.isArchived) })
      }
      menu.addItem(ActionItem(L("Reveal in Finder", "在访达中显示"), icon: "folder-open") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.workspace) })
      if session.status == .running, !session.isArchived {
        menu.addItem(.separator())
        menu.addItem(ActionItem(L("Stop This Turn", "停止本轮"), icon: "circle-stop") { [app] in app.interrupt(session) })
      }
    case .bot(let id):
      guard let bot = app.bots[id] else { return nil }
      menu.addItem(.sectionHeader(title: bot.name))
      menu.addItem(ActionItem(L("New Chat", "新对话"), icon: "plus") { [model, app] in model.show(bot: id); app.bots.room(id).newChat() })
      menu.addItem(ActionItem(L("Tasks", "定时任务"), icon: "calendar-clock") { [model, app] in app.bots.room(id).tab = .tasks; model.show(bot: id) })
      menu.addItem(ActionItem(L("Settings", "设置"), icon: "settings-2") { [model, app] in app.bots.room(id).tab = .settings; model.show(bot: id) })
    case .project(Bot.place):
      menu.addItem(ActionItem(L("New Bot…", "新建 Bot…"), icon: "plus") { [weak self] in self?.controller?.newBot(nil) })
    case .project(let path):
      let pinned = app.preferences.values.pinnedProjects.contains(path)
      menu.addItem(.sectionHeader(title: app.projectName(path)))
      let remote = app.remotes.workspace(path)
      if remote == nil { menu.addItem(ActionItem(L("New Session…", "新建会话"), icon: "message-square") { [weak self] in self?.controller?.newSession(in: path) }) }
      menu.addItem(ActionItem(L("New Terminal", "新建终端"), icon: "square-terminal") { [model] in model.app.newTerminal(in: path) { model.open($0) } })
      if remote == nil {
        menu.addItem(ActionItem(L("New Swarm…", "新建 Swarm…"), icon: "users") { [weak self] in if let controller = self?.controller { SwarmForms.create(in: path, controller) } })
        let past = app.swarms.archived(in: path)
        if !past.isEmpty {
          let item = NSMenuItem(title: L("Archived Swarms", "已归档的 Swarm"), action: nil, keyEquivalent: ""), list = NSMenu()
          item.image = Icon.image("archive", 15)
          for swarm in past.prefix(30) { list.addItem(ActionItem(swarm.title) { [model] in model.open(swarm.pane) }) }
          item.submenu = list
          menu.addItem(item)
        }
      }
      if let remote {
        if app.remotes.state(remote.host) != .idle { menu.addItem(ActionItem(L("Disconnect", "断开连接"), icon: "unplug") { [app] in app.remotes.disconnect(remote.host) }) }
      } else {
      menu.addItem(ActionItem(L("Reveal in Finder", "在访达中显示"), icon: "folder-open") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) })
      menu.addItem(ActionItem(L("Open in Terminal", "在终端中打开"), icon: "terminal") { [app] in app.openInTerminal(path) })
      }
      menu.addItem(.separator())
      menu.addItem(ActionItem(L("Rename…", "编辑名称"), icon: "pencil") { [weak self] in self?.app.renameProject(path, in: self?.view.window) })
      menu.addItem(ActionItem(pinned ? L("Unpin Workspace", "取消置顶工作区") : L("Pin Workspace", "置顶工作区"), icon: pinned ? "pin-off" : "pin") { [app] in app.togglePin(project: path) })
      if let remote { menu.addItem(ActionItem(L("Remove from List", "从列表移除"), icon: "x") { [app] in app.forget(remote) }) }
      // One that has sessions would come back by itself.
      else if app.preferences.values.projects.contains(path), !app.store.workspaces.contains(where: { $0.workspace == path }) {
        menu.addItem(ActionItem(L("Remove from List", "从列表移除"), icon: "x") { [app] in
          app.windows.forEach { $0.model.leave(path) }
          app.preferences.values.projects.removeAll { $0 == path }
        })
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
    switch (item as? Node)?.kind {
    case .session, .swarm, .bot, .more, .act: 30
    default: 28
    }
  }
  func outlineView(_ view: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { SidebarRowView() }
  func outlineView(_ view: NSOutlineView, shouldSelectItem item: Any) -> Bool {
    switch (item as? Node)?.kind { case .session, .swarm, .bot: true; default: false }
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

  /// How long ago, as short as it gets.
  static func ago(_ milliseconds: Int64) -> String {
    let minutes = max(0, Int(Date().timeIntervalSince1970 - Double(milliseconds) / 1000) / 60)
    return minutes < 1 ? L("now", "刚刚") : minutes < 60 ? L("\(minutes)m", "\(minutes) 分") : minutes < 1440 ? L("\(minutes / 60)h", "\(minutes / 60) 小时") : L("\(minutes / 1440)d", "\(minutes / 1440) 天")
  }

  private func fill(_ cell: SidebarRow, _ node: Node) {
    cell.selected = outline.isRowSelected(outline.row(forItem: node))
    cell.open = switch node.kind { case .note: nil; case .header where node.key != "h/attention": nil; default: { [weak self, weak node] in if let self, let node { activate(outline.row(forItem: node)) } } }
    switch node.kind {
    case .header(let title): cell.show(title, style: .header)
    case .act(let title): cell.show(title, style: node.key == "act/search" ? .action : .more)
    case .note(let title): cell.show(title, style: .note)
    case .more(_, let count): cell.show(L("Show \(count) more", "再显示 \(count) 个"), style: .more)
    case .project(let path) where RemoteWorkspace.isRemote(path):
      guard let remote = app.remotes.workspace(path) else { return }
      let state = app.remotes.state(remote.host), busy = app.remotes.opening.contains(path)
      cell.show(app.projectName(path), style: .project, icon: Icon.image("monitor", 16), detail: busy ? "…" : node.children.isEmpty ? "" : String(node.children.count),
        tip: "\(app.remotes.host(remote.host)?.name ?? "") · \(remote.cwd)\n\(app.remotes.describe(remote.host))")
      cell.faded = !state.isOnline
      cell.actions = [("plus", L("New terminal in \(app.projectName(path))", "在 \(app.projectName(path)) 中新建终端"), false, { [model] in model.app.newTerminal(in: path) { model.open($0) } })]
    case .project(Bot.place):
      cell.show("Bots", style: .project, icon: Icon.image("bot", 16), mark: outline.isItemExpanded(node) ? .none : app.bots.items.map(app.bots.mark).min { Mark.order.firstIndex(of: $0) ?? 9 < Mark.order.firstIndex(of: $1) ?? 9 } ?? .none)
      cell.actions = [("plus", L("New Bot", "新建 Bot"), false, { [weak self] in self?.controller?.newBot(nil) })]
    case .bot(let id):
      guard let bot = app.bots[id] else { return }
      cell.show(bot.name, style: .nested, icon: Icon.sign(bot.avatar), detail: bot.unread > 0 ? String(bot.unread) : bot.conversations.map(\.updatedAt).max().map(Self.ago) ?? "", mark: app.bots.mark(bot), unread: bot.unread > 0, tip: ([[Session.agentNames[bot.agent] ?? bot.agent, bot.model].compactMap { $0 }.joined(separator: " · "), bot.threads.max { $0.updatedAt < $1.updatedAt }.map(BotWords.title) ?? bot.description] + (bot.feishu.enabled ? [L("Feishu: ", "飞书：") + (bot.feishuStatus.state == "connected" ? L("connected", "已连接") : bot.feishuStatus.lastError ?? L("not connected", "未连接"))] : [])).filter { !$0.isEmpty }.joined(separator: "\n"))
      cell.actions = [("plus", L("New chat with \(bot.name)", "与 \(bot.name) 新建对话"), false, { [model, app] in model.show(bot: id); app.bots.room(id).newChat() })]
    case .project(let path):
      let active = app.store.sessions.values.count { $0.workspace == path && !$0.isArchived && !app.isInner($0) } + app.swarms.active(in: path).count
      cell.show(app.projectName(path), style: .project, icon: Icon.image(outline.isItemExpanded(node) ? "folder-open" : "folder", 16),
        detail: active > 0 ? String(active) : "", tip: path)
      cell.pinned = app.preferences.values.pinnedProjects.contains(path)
      cell.actions = [("plus", L("New session in \(app.projectName(path))", "在 \(app.projectName(path)) 中新建会话"), false, { [weak self] in self?.controller?.newSession(in: path) })]
    case .swarm(let id):
      guard let swarm = app.swarms[id] else { return }
      cell.show(swarm.title, style: .nested, icon: Icon.image("users", 15), detail: swarm.waitingCount > 0 ? L("\(swarm.waitingCount) waiting", "\(swarm.waitingCount) 个等待") : swarm.workingCount > 0 ? "\(swarm.workingCount)/\(swarm.memberCount)" : "",
        mark: app.store.sessions.values.contains { $0.needsAttention && app.swarms.of($0.id)?.id == id } ? .input : swarm.workingCount > 0 ? .working : .idle, tip: swarm.goal)
    case .session(let id) where RemoteSession.parse(id) != nil:
      cell.show(app.name(id) ?? "", style: .nested, icon: Icon.agent(app.remotes.session(id)?.agent.rawValue ?? "shell"), tip: app.remotes.session(id)?.cwd)
    case .session(let id):
      guard let session = app.store.sessions[id] else { return }
      let nested = node.key.hasPrefix("project/"), values = app.preferences.values
      let state = app.attention(for: session), pinned = values.pinnedSessions.contains(id)
      let member = app.inner(session)
      cell.show(member?.name ?? session.label, style: nested ? .nested : .session, icon: Icon.agent(session.agent.rawValue), detail: nested ? "" : member?.group ?? app.projectName(session.workspace),
        mark: Mark(session, state), unread: state.unread, tip: "\(session.label)\n\(session.workspace)")
      if !session.isArchived {
        cell.actions = [
          (pinned ? "pin-off" : "pin", pinned ? L("Unpin", "取消置顶") : L("Pin", "置顶"), false, { [app] in app.togglePin(session: id) }),
          ("archive", L("Archive", "归档"), false, { [app] in app.setArchived(session, true) }),
        ]
      }
    }
  }
}

/// The sidebar's floating card: buttons above, the list, the service below.
/// Collapsed it is a narrow strip with only the buttons.
final class SidebarFrame: NSView {
  private let card = Surface(Theme.sidebar, line: Theme.glass ? nil : Theme.edge, radius: 16)
  private let pane = Theme.glass ? Glass(radius: 16) : nil
  private let pill = Surface(Theme.field, radius: 15)
  /// Behind the two modes.
  private let track = Surface(Theme.field, radius: 9)
  private let glass = NSImageView(image: Icon.image("search", 13))
  private let search: NSTextField, scroll: NSScrollView
  private let new, toggle, find, add, daemon, settings, coding, assistant: IconButton
  let more: IconButton
  private let dot = Surface(Theme.red, radius: 3.5), halo = Surface(Theme.red.withAlphaComponent(0.12), radius: 6.5)
  private var rail = false, mode = false
  /// From 0, only the buttons, to 1. `full` is the width when it is open: the
  /// list keeps it on the way, so its names are not cut anew on every frame.
  private var open: CGFloat = 1, full: CGFloat = 0, top: CGFloat = 8
  private let drawer = Drawer()
  private final class Drawer: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
  }
  func pose(open: CGFloat, full: CGFloat, top: CGFloat) {
    guard open != self.open || full != self.full || top != self.top else { return }
    self.open = open; self.full = full; self.top = top
    update()
  }
  /// The pages of the settings, while they are open.
  private(set) var pages: NSView?
  /// The search field is there only while it is used.
  var searching = false { didSet { if searching != oldValue { update() } } }

  init(search: NSTextField, scroll: NSScrollView, new: IconButton, coding: IconButton, assistant: IconButton, toggle: IconButton, find: IconButton, add: IconButton, more: IconButton, daemon: IconButton, settings: IconButton) {
    self.search = search; self.scroll = scroll; self.new = new; self.toggle = toggle; self.find = find
    self.add = add; self.more = more; self.daemon = daemon; self.settings = settings; self.coding = coding; self.assistant = assistant
    super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
    glass.contentTintColor = Theme.muted
    new.leftAligned = true
    if let pane { addSubview(pane) }
    drawer.clipsToBounds = true
    drawer.addSubview(scroll)
    ([card, drawer, track, pill, glass, search, coding, assistant, new, toggle, find, add, more, daemon, settings, halo, dot] as [NSView]).forEach(addSubview)
    update()
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { true }

  func update(assistant mode: Bool, rail: Bool, settings open: Bool, pages make: () -> NSView, daemon color: NSColor, online: Bool, status: String, problem: String?) {
    self.rail = rail
    settings.chosen = open
    coding.chosen = !mode; assistant.chosen = mode
    new.label = mode ? L("New Bot", "新建 Bot") : L("New Session", "新建会话")
    new.toolTip = new.label; new.setAccessibilityLabel(new.label)
    for item in [add, more] as [NSView] { item.isHidden = mode }
    self.mode = mode
    if open, !rail, pages == nil { let list = make(); pages = list; drawer.addSubview(list); window?.makeFirstResponder(list) }
    else if !open || rail, let list = pages { list.removeFromSuperview(); pages = nil }
    // A service that runs is only a dot; anything else says what is wrong.
    daemon.label = rail || online ? "" : "     " + status
    daemon.leftAligned = !daemon.label.isEmpty
    daemon.toolTip = [L("Background service: ", "后台服务：") + status, problem, online ? nil : L("Click to start it", "点击启动")].compactMap { $0 }.joined(separator: "\n")
    daemon.setAccessibilityLabel("Daemon, \(status)")
    dot.fill = color
    halo.fill = color.withAlphaComponent(0.12)
    update()
  }
  private func update() {
    // On its way it is neither: the list fades.
    let list = open > 0 && pages == nil && !(rail && settings.chosen)
    for item in [scroll, find] as [NSView] { item.isHidden = !list }
    for item in [add, more] as [NSView] { item.isHidden = !list || mode }
    // The modes go with the names: the rail has no room for them.
    for item in [track, coding, assistant] as [NSView] { item.isHidden = pages != nil || open < 0.6 }
    drawer.isHidden = open == 0
    if drawer.alphaValue != open { drawer.alphaValue = open }
    // Gone before there is no room for them.
    let late = max(0, open * 2 - 1)
    for item in [add, more, find] as [NSView] where item.alphaValue != late { item.alphaValue = late }
    for item in [pill, glass, search] as [NSView] { item.isHidden = rail || pages != nil || !searching }
    new.isHidden = pages != nil
    find.chosen = searching
    let named = open > 0.6
    if new.showsLabel != named { new.showsLabel = named }
    settings.showsLabel = false
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let width = bounds.width, height = bounds.height
    card.frame = NSRect(x: 8, y: top, width: width - 8, height: height - top - 8)
    pane?.frame = card.frame
    func between(_ closed: NSRect, _ opened: NSRect) -> NSRect {
      func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * open }
      return NSRect(x: mix(closed.minX, opened.minX), y: mix(closed.minY, opened.minY), width: mix(closed.width, opened.width), height: mix(closed.height, opened.height))
    }
    let foot = height - 42, column = (8 + RootView.rail) / 2 - 14
    func button(_ y: CGFloat) -> NSRect { NSRect(x: column, y: y, width: 28, height: 28) }
    toggle.frame = between(button(top + 8), NSRect(x: width - 38, y: 6, width: 28, height: 28))
    let half = ((max(28, width - 27) - 4) / 2).rounded(.down)
    track.frame = NSRect(x: 17, y: 44, width: half * 2 + 4, height: 28)
    coding.frame = NSRect(x: 19, y: 46, width: half, height: 24)
    assistant.frame = NSRect(x: 19 + half, y: 46, width: half, height: 24)
    new.frame = between(button(top + 40), NSRect(x: 17, y: 80, width: max(28, width - 27), height: 32))
    settings.frame = between(button(height - 44), NSRect(x: 15, y: foot, width: 28, height: 28))
    let room = max(28, width - 68 - 47 - 4)
    daemon.frame = between(button(height - 76), NSRect(x: 47, y: foot, width: daemon.label.isEmpty ? 28 : min(room, daemon.wantedWidth), height: 28))
    find.frame = toggle.frame.offsetBy(dx: -32, dy: 0)
    more.frame = NSRect(x: width - 38, y: foot, width: 28, height: 28)
    add.frame = NSRect(x: width - 68, y: foot, width: 28, height: 28)
    let under: CGFloat = searching ? 38 : 0
    pill.frame = NSRect(x: 17, y: 118, width: max(0, width - 27), height: 30)
    glass.frame = NSRect(x: 26, y: 126, width: 14, height: 14)
    search.frame = NSRect(x: 45, y: 125, width: max(0, width - 27 - 28 - 10), height: 16)
    // Closed, the list keeps its size for the next time.
    drawer.frame = NSRect(x: 9, y: 0, width: max(0, width - 11), height: height)
    let whole = full > 0 ? full : width
    scroll.frame = NSRect(x: 0, y: new.frame.maxY + 8 + under, width: whole - 11, height: max(0, height - 46 - 120 - under))
    pages?.frame = NSRect(x: 8, y: toggle.frame.maxY + 12, width: whole - 27, height: max(0, foot - 46 - 8))
    let center = NSPoint(x: daemon.frame.minX + 14, y: daemon.frame.midY)
    halo.frame = NSRect(x: center.x - 6.5, y: center.y - 6.5, width: 13, height: 13)
    dot.frame = NSRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7)
  }
  /// The dot belongs to its button.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === dot || hit === halo ? daemon : hit === pill || hit === glass ? search : hit
  }
}

/// What a session is doing, as a dot.
enum Mark: Equatable {
  /// `completed` waits to be read; `ended` is only over.
  case none, idle, ended, running, working, completed, failed, approval, input
  /// The one that stands for a tab with several panes.
  static let order: [Mark] = [.approval, .input, .failed, .completed, .working, .running, .ended, .idle]

  init(_ session: Session, _ state: SessionAttention) {
    if session.isArchived { self = .none }
    else if state.waiting { self = session.status == .waitingPermission || session.status == .waitingApproval ? .approval : .input }
    else if state.working { self = .working }
    else if state.finished { self = state.unread ? (session.status == .failed ? .failed : .completed) : .ended }
    else { self = session.status == .running ? .running : .idle }
  }
  /// Whether a dot says so.
  var isNews: Bool { ![.none, .idle, .ended, .running].contains(self) }
  var color: NSColor {
    switch self {
    case .none, .idle, .ended: Theme.muted
    case .running, .working, .completed: Theme.green
    case .failed: Theme.red
    case .approval, .input: Theme.accent
    }
  }
  var spoken: String {
    switch self {
    case .none: ""
    case .idle: L("Idle", "空闲")
    case .running, .working: L("Running", "运行中")
    case .completed, .ended: L("Completed", "已完成")
    case .failed: L("Stopped", "已终止")
    case .approval: L("Needs approval", "需要授权")
    case .input: L("Needs input", "需要输入")
    }
  }
}

final class StatusDot: Surface {
  init() { super.init(Theme.muted, radius: 3.5); isHidden = true }
  required init?(coder: NSCoder) { fatalError("not used") }
  private var was: Mark?
  func forget() { was = nil }
  func show(_ mark: Mark, breathes: Bool = false) {
    // Rest, and a terminal that merely exists, are not news.
    isHidden = !mark.isNews
    fill = mark.color
    // Three beats when a session begins to wait; nothing on screen moves for longer than that.
    if [.approval, .input].contains(mark), was != mark, was != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let beat = CABasicAnimation(keyPath: "opacity")
      beat.fromValue = 1; beat.toValue = 0.15; beat.duration = 0.35; beat.autoreverses = true; beat.repeatCount = 3
      layer?.add(beat, forKey: "beat")
    }
    was = mark
    let on = breathes && mark == .working && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    guard on else { layer?.removeAnimation(forKey: "breathe"); return }
    guard layer?.animation(forKey: "breathe") == nil else { return }
    let animation = CABasicAnimation(keyPath: "opacity")
    animation.fromValue = 1; animation.toValue = 0.3; animation.duration = 1.2
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    animation.autoreverses = true; animation.repeatCount = .infinity
    layer?.add(animation, forKey: "breathe")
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

/// Rows draw their own selection.
final class SidebarRowView: NSTableRowView {
  override var isSelected: Bool { didSet { (numberOfColumns > 0 ? view(atColumn: 0) as? SidebarRow : nil)?.selected = isSelected } }
  override func drawSelection(in rect: NSRect) {}
  override func drawBackground(in rect: NSRect) {}
}

final class SidebarRow: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("row")
  enum Style { case header, project, session, nested, more, action, note }
  private func showMenu() {
    var view = superview
    while let next = view, !(next is SidebarOutline) { view = next.superview }
    guard let outline = view as? SidebarOutline else { return }
    outline.menuFor?(outline.row(for: self))?.popUp(positioning: nil, at: NSPoint(x: 24, y: bounds.maxY), in: self)
  }
  /// What the mouse can do with the row, for those who do not use one.
  override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
    guard let open else { return nil }
    return [NSAccessibilityCustomAction(name: L("Open", "打开")) { open(); return true }, NSAccessibilityCustomAction(name: L("Menu", "菜单")) { [weak self] in
      // The caller does not wait for the menu to close.
      DispatchQueue.main.async { self?.showMenu() }
      return true
    }] + actions.map { item in NSAccessibilityCustomAction(name: item.label) { item.action(); return true } }
  }
  private let title = NSTextField(labelWithString: "")
  var open: (() -> Void)?
  private let detail = NSTextField(labelWithString: "")
  private let dot = StatusDot()
  private var buttons: [IconButton] = []
  private var icon: NSImage?
  private var style = Style.note
  private var hovering = false { didSet { if hovering != oldValue { updateHover() } } }
  /// A computer that is not connected.
  var faded = false { didSet { title.alphaValue = faded ? 0.6 : 1 } }
  var selected = false { didSet { if selected != oldValue { needsDisplay = true } } }
  /// A small pin after the name.
  var pinned = false { didSet { if pinned != oldValue { needsDisplay = true } } }
  var actions: [(symbol: String, label: String, always: Bool, action: () -> Void)] = [] { didSet { updateHover() } }

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    for label in [title, detail] { label.lineBreakMode = .byTruncatingTail; label.cell?.usesSingleLineMode = true }
    detail.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    detail.textColor = Theme.muted
    detail.alignment = .right
    [title, detail, dot].forEach(addSubview)
    textField = title
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }

  func show(_ text: String, style: Style, icon: NSImage? = nil, detail more: String = "", mark: Mark = .none, unread: Bool = false, tip: String? = nil) {
    self.style = style
    self.icon = icon
    faded = false
    pinned = false
    actions = []
    title.stringValue = text
    detail.stringValue = more
    toolTip = tip
    title.font = .ui(ofSize: style == .header ? 11 : 13, weight: style == .header || unread ? .medium : .regular)
    title.textColor = [.header, .note, .more, .action].contains(style) ? Theme.muted : Theme.text
    dot.show(mark)
    setAccessibilityLabel([text, more, mark.spoken, unread ? L("unread", "未读") : ""].filter { !$0.isEmpty }.joined(separator: ", "))
    needsLayout = true
    needsDisplay = true
  }

  private func updateHover() {
    buttons.forEach { $0.removeFromSuperview() }
    buttons = hovering ? actions.map { item in IconButton(item.symbol, item.label, size: 14, action: item.action) } : []
    buttons.forEach(addSubview)
    detail.isHidden = !buttons.isEmpty
    dot.alphaValue = buttons.isEmpty ? 1 : 0
    needsLayout = true
    needsDisplay = true
  }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }
  override func prepareForReuse() { super.prepareForReuse(); hovering = false; dot.forget() }

  /// Sessions stand under the name of their workspace.
  private var lead: CGFloat { style == .nested || style == .more ? 23 : 0 }
  private var box: NSRect {
    let tall: CGFloat = 28, left: CGFloat = 8
    return NSRect(x: left, y: (bounds.height - tall) / 2, width: max(0, bounds.width - left - 8), height: tall)
  }

  override func draw(_ rect: NSRect) {
    guard style != .header, style != .note else { return }
    if selected { box.fillPill(radius: 10) }
    else if hovering { Theme.hover.setFill(); NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill() }
    if let icon {
      let size = icon.size
      icon.drawTemplate(in: NSRect(x: box.minX + 8 + lead, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height), selected || style == .project ? Theme.text : Theme.muted, style == .project ? 0.72 : 1)
    }
    if pinned { drawPin() }
  }

  private func drawPin() {
    let end = title.frame.minX + min(title.frame.width, ceil(title.intrinsicContentSize.width)) + 3
    if end + 11 < (detail.stringValue.isEmpty ? box.maxX - 8 : detail.frame.minX) { Icon.image("pin", 11).drawTemplate(in: NSRect(x: end, y: ((bounds.height - 11) / 2).rounded(), width: 11, height: 11), Theme.muted) }
  }

  override func layout() {
    super.layout()
    let box = box, middle = bounds.midY
    let left = box.minX + 8 + lead + (icon == nil ? 0 : 23)
    let wanted = detail.stringValue.isEmpty ? 0 : min(ceil(detail.intrinsicContentSize.width) + 4, box.width * 0.4)
    let end = box.maxX - 8
    dot.frame = NSRect(x: end - 7, y: middle - 3.5, width: 7, height: 7)
    let edge = dot.isHidden ? end : end - 13
    var x = box.maxX - 3
    for button in buttons.reversed() { x -= 23; button.frame = NSRect(x: x, y: middle - 12, width: 23, height: 24) }
    let right = buttons.isEmpty ? edge - (wanted > 0 ? wanted + 6 : 0) : x - 4
    let height = title.intrinsicContentSize.height, small = detail.intrinsicContentSize.height
    title.frame = NSRect(x: left - 2, y: ((bounds.height - height) / 2).rounded(), width: max(0, right - left + 2), height: height)
    detail.frame = NSRect(x: edge - wanted + 2, y: ((bounds.height - small) / 2).rounded(), width: wanted, height: small)
  }
}
