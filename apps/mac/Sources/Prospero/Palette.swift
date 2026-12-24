import AppKit
import ProsperoKit

/// ⌘K commands and ⌘P sessions and projects. It is a separate panel, so the
/// main window keeps its focused terminal and gets the keyboard back on close.
final class Palette: NSPanel, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
  enum Mode { case commands, open, files, archived }
  private struct Entry { var title: String; var detail: String; var symbol: String; var stays = false; var run: () -> Void }
  private unowned let controller: WindowController
  private let mode: Mode
  private var commands: Bool { mode == .commands }
  private var files: [String]?, problem: String?
  private var loading: Task<Void, Never>?
  private let field = NSTextField()
  private let table = NSTableView()
  private let scroll = NSScrollView()
  private let count = NSTextField(labelWithString: "")
  private var entries: [Entry] = []
  private var closing = false

  init(_ controller: WindowController, _ mode: Mode) {
    self.controller = controller
    self.mode = mode
    super.init(contentRect: NSRect(x: 0, y: 0, width: 576, height: 480), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    isReleasedWhenClosed = false
    let back = Surface(Theme.popover, line: Theme.borderStrong, radius: 12), box = Surface(Theme.field, line: Theme.borderStrong, radius: 8)
    if Theme.glass {
      // Glass of this window's own; the colour only keeps the text clear.
      back.fill = Theme.popover.withAlphaComponent(0.55)
      let glass = Glass(radius: 12, outside: true)
      glass.frame = NSRect(x: 0, y: 0, width: 576, height: 480)
      glass.autoresizingMask = [.width, .height]
      back.addSubview(glass)
    }
    contentView = back
    appearance = controller.window?.effectiveAppearance
    field.placeholderString = switch mode {
    case .commands: L("Type a command or session", "输入命令或会话")
    case .open: L("Open a session or project", "打开会话或项目")
    case .files: L("Type a filename or path to open…", "输入文件名或路径跳转到文件…")
    case .archived: L("Search archived sessions", "搜索已归档的会话")
    }
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .ui(ofSize: 14)
    field.textColor = Theme.text
    field.delegate = self
    table.addTableColumn(NSTableColumn(identifier: .init("main")))
    table.headerView = nil
    table.backgroundColor = .clear
    table.rowHeight = 50
    table.intercellSpacing = NSSize(width: 0, height: 2)
    table.style = .plain
    table.selectionHighlightStyle = .none
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(clicked)
    table.refusesFirstResponder = true
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    let glass = NSImageView(image: Icon.image("search", 16)), escape = NSTextField(labelWithString: "Esc")
    glass.contentTintColor = Theme.muted
    escape.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    escape.textColor = Theme.muted
    count.font = .ui(ofSize: 12)
    count.textColor = Theme.muted
    scroll.scrollerStyle = .overlay
    box.frame = NSRect(x: 9, y: 9, width: 558, height: 34)
    glass.frame = NSRect(x: 18, y: 18, width: 16, height: 16)
    field.frame = NSRect(x: 40, y: 17, width: 480, height: 19)
    escape.frame = NSRect(x: 532, y: 18, width: 28, height: 16)
    count.frame = NSRect(x: 17, y: 51, width: 300, height: 16)
    scroll.frame = NSRect(x: 9, y: 74, width: 558, height: 397)
    [box, glass, field, escape, count, scroll].forEach(back.addSubview)
    refresh()
  }
  override var canBecomeKey: Bool { true }

  func present(over window: NSWindow) {
    setFrameOrigin(NSPoint(x: window.frame.midX - 288, y: window.frame.maxY - 480 - min(108, max(10, (window.frame.height - 480) / 2))))
    window.addChildWindow(self, ordered: .above)
    controller.dim(true)
    makeKeyAndOrderFront(nil)
    makeFirstResponder(field)
  }

  override func resignKey() { super.resignKey(); if !closing { close() } }
  override func close() {
    guard !closing else { return }
    closing = true
    loading?.cancel()
    let owner = parent
    owner?.removeChildWindow(self)
    controller.dim(false)
    super.close()
    if NSApp.isActive { owner?.makeKeyAndOrderFront(nil) }
  }
  override func cancelOperation(_ sender: Any?) { close() }

  /// Every word must appear; a match at the start of the title comes first.
  static func score(_ query: String, _ title: String, _ detail: String) -> Int? {
    let title = title.lowercased(), all = title + " " + detail.lowercased()
    let words = query.lowercased().split(separator: " ")
    guard words.allSatisfy({ all.contains($0) }) else { return nil }
    guard let first = words.first else { return 0 }
    return title.hasPrefix(first) ? 0 : title.contains(" " + first) ? 1 : title.contains(first) ? 2 : 3
  }

  private func refresh() {
    let model = controller.model, app = model.app, typed = field.stringValue.trimmingCharacters(in: .whitespaces)
    // “/swarm” as in a conversation finds the command too.
    let query = commands && typed.hasPrefix("/") ? String(typed.dropFirst()) : typed
    if mode == .archived { return refreshArchived(query) }
    if mode == .files { return refreshFiles(query) }
    var all: [Entry] = []
    if commands {
      func add(_ title: String, _ keys: String, _ symbol: String, _ action: Selector) {
        all.append(Entry(title: title, detail: keys, symbol: symbol) { [controller] in _ = controller.perform(action, with: nil) })
      }
      add(L("New Terminal", "新建终端"), "⌘T", "square-terminal", #selector(WindowController.newTerminal(_:)))
      add(L("New Session…", "新建会话…"), "⌘N", "plus", #selector(WindowController.newSession(_:)))
      add(L("New Swarm…", "新建 Swarm…"), "", "users", #selector(WindowController.newSwarm(_:)))
      add(L("New Bot…", "新建 Bot…"), "", "bot", #selector(WindowController.newBot(_:)))
      add(L("New Browser Page", "新建网页"), "⇧⌘B", "globe", #selector(WindowController.newBrowser(_:)))
      if model.session != nil {
        add(L("Split Right", "向右分屏"), "⌘D", "columns-2", #selector(WindowController.splitRight(_:)))
        add(L("Split Down", "向下分屏"), "⇧⌘D", "rows-2", #selector(WindowController.splitDown(_:)))
        add(L("Rename Session…", "重命名会话…"), "", "pencil", #selector(WindowController.renameSession(_:)))
        add(L("Archive Session", "归档会话"), "", "archive", #selector(WindowController.archiveSession(_:)))
      }
      add(L("Archived Sessions…", "已归档的会话…"), "", "archive", #selector(WindowController.showArchived(_:)))
      add(L("Open File Quickly…", "快速打开文件…"), "⌘P", "file-search", #selector(WindowController.quickOpen(_:)))
      add(L("Search in Project", "搜索项目内容"), "⇧⌘F", "search", #selector(WindowController.searchProject(_:)))
      add(L("Toggle Tools", "显示或隐藏工具"), "", "panel-right", #selector(WindowController.toggleTools(_:)))
      add(L("Find…", "查找…"), "⌘F", "search", #selector(WindowController.find(_:)))
      add(L("Toggle Sidebar", "显示或隐藏侧栏"), "⌘B", "panel-left", #selector(WindowController.switchSidebar(_:)))
      add(L("Settings", "打开设置"), "⌘,", "settings", #selector(WindowController.showSettings(_:)))
      for page in Page.allCases where page != .general { all.append(Entry(title: page.title, detail: L("Settings", "设置"), symbol: page.icon) { model.show(page) }) }
      add(L("Focus Mode", "专注模式"), "⌥⌘F", "maximize-2", #selector(WindowController.toggleFocusMode(_:)))
    }
    if !commands || !query.isEmpty {
      for bot in app.bots.items { all.append(Entry(title: bot.name, detail: "Bot", symbol: "bot") { model.show(bot: bot.id) }) }
      for swarm in app.swarms.items where swarm.isActive || !query.isEmpty {
        all.append(Entry(title: swarm.title, detail: app.projectName(swarm.workspace) + (swarm.isActive ? "" : " · " + L("Archived", "已归档")), symbol: "users") { model.open(swarm.pane) })
      }
      for session in app.sorted(app.store.sessions.values.filter { !$0.isArchived && !app.isInner($0) }) {
        all.append(Entry(title: session.label, detail: app.projectName(session.workspace), symbol: "agent-" + session.agent.rawValue) { model.open(session.id) })
      }
      for path in app.places {
        if let remote = app.remotes.workspace(path) {
          all.append(Entry(title: app.projectName(path), detail: "\(app.remotes.host(remote.host)?.name ?? "") · \(remote.cwd)", symbol: "monitor") { model.open(remote) })
          continue
        }
        all.append(Entry(title: app.projectName(path), detail: (path as NSString).abbreviatingWithTildeInPath, symbol: "folder") { [controller] in
          let sessions = app.store.sessions.values.filter { $0.workspace == path && !$0.isArchived }
          if let last = model.layout.groups[path]?.current?.focused ?? sessions.max(by: { $0.updatedAt < $1.updatedAt })?.id { model.open(last) }
          else { controller.newSession(in: path) }
        })
      }
    }
    entries = Array(all.enumerated().compactMap { index, entry in Self.score(query, entry.title, entry.detail).map { ($0, index, entry) } }
      .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2).prefix(60))
    showEntries()
  }

  /// The list is read each time this opens; the words are matched here.
  private func refreshFiles(_ query: String) {
    guard let tools = controller.model.tools else { return }
    if files == nil, loading == nil {
      loading = Task {
        do { files = try await tools.access().files().paths } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        if !Task.isCancelled { refresh() }
      }
    }
    entries = FileTree.find(query, in: files ?? []).map { path in Entry(title: ProjectPath.name(path), detail: ProjectPath.parent(path), symbol: ProjectPath.look(path).icon) { [controller] in controller.openQuickly(path) } }
    showEntries()
    if let problem { count.stringValue = problem } else if files == nil { count.stringValue = L("Indexing project files…", "正在索引项目文件…") } else if entries.isEmpty { count.stringValue = L("No matching files", "没有匹配的文件") }
  }

  /// The daemon searches: archived sessions are not all kept here.
  private func refreshArchived(_ query: String, after: (cursor: String, shown: [Entry])? = nil) {
    loading?.cancel()
    let model = controller.model, app = model.app
    loading = Task {
      if !query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
      guard !Task.isCancelled else { return }
      let page: SessionPage
      do {
        guard let client = app.store.client else { throw URLError(.cannotConnectToHost) }
        page = try await client.sessions(archived: true, text: query.isEmpty ? nil : query, cursor: after?.cursor)
      } catch {
        if !Task.isCancelled {
          let shown = after?.shown ?? []
          entries = shown + [Entry(title: L("Try Again", "重试"), detail: error.localizedDescription, symbol: "refresh-cw", stays: true) { [weak self] in self?.refreshArchived(query, after: after) }]
          showEntries(at: shown.count)
          count.stringValue = L("The archived sessions could not be read", "无法读取已归档的会话")
        }
        return
      }
      guard !Task.isCancelled else { return }
      let dates = RelativeDateTimeFormatter()
      let more = page.items.map { session in
        let when = dates.localizedString(for: Date(timeIntervalSince1970: Double(session.updatedAt) / 1000), relativeTo: Date())
        return Entry(title: session.label, detail: "\(app.projectName(session.workspace)) · \(when)", symbol: "archive") { app.store.adopt(session); model.open(session.id) }
      }
      let shown = after?.shown ?? []
      entries = shown + more
      if let cursor = page.nextCursor, !more.isEmpty {
        let all = entries
        entries.append(Entry(title: L("Show More", "显示更多"), detail: "", symbol: "chevron-down", stays: true) { [weak self] in self?.refreshArchived(query, after: (cursor, all)) })
      }
      showEntries(at: shown.count)
    }
  }

  private func showEntries(at row: Int = 0) {
    let found = entries.count { !$0.stays }
    count.stringValue = L("\(found.of("result"))", "\(found) 项结果")
    table.reloadData()
    if entries.indices.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false); table.scrollRowToVisible(row) }
  }

  func controlTextDidChange(_ notification: Notification) { refresh() }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(moveDown(_:)): move(1)
    case #selector(moveUp(_:)): move(-1)
    case #selector(insertNewline(_:)): run(table.selectedRow)
    case #selector(cancelOperation(_:)): close()
    default: return false
    }
    return true
  }
  private func move(_ offset: Int) {
    guard !entries.isEmpty else { return }
    let row = (table.selectedRow + offset + entries.count) % entries.count
    table.selectRowIndexes([row], byExtendingSelection: false)
    table.scrollRowToVisible(row)
  }
  @objc private func clicked() { run(table.clickedRow) }
  private func run(_ row: Int) {
    guard entries.indices.contains(row) else { return }
    let action = entries[row].run
    if !entries[row].stays { close() }
    action()
  }

  func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
  func tableView(_ view: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
    let cell = PaletteRow(entries[row].title, entries[row].detail, Icon.image(entries[row].symbol, 16))
    cell.selected = row == table.selectedRow
    cell.onHover = { [weak table] in table?.selectRowIndexes([row], byExtendingSelection: false) }
    return cell
  }
  func tableViewSelectionDidChange(_ notification: Notification) {
    table.enumerateAvailableRowViews { row, index in (row.view(atColumn: 0) as? PaletteRow)?.selected = index == self.table.selectedRow }
  }
}

private final class PaletteRow: NSView {
  private let title: String, detail: String, icon: NSImage
  var selected = false { didSet { if selected != oldValue { needsDisplay = true } } }
  init(_ title: String, _ detail: String, _ icon: NSImage) {
    self.title = title; self.detail = detail; self.icon = icon
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel([title, detail].filter { !$0.isEmpty }.joined(separator: ", "))
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  var onHover: (() -> Void)?
  /// Only a mouse that moves chooses: rows also pass under one that rests.
  override func mouseMoved(with event: NSEvent) { if !selected { onHover?() } }
  override func draw(_ rect: NSRect) {
    if selected {
      Theme.accent.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
    let ink = selected ? Theme.onAccent : Theme.text, soft = selected ? Theme.onAccent.withAlphaComponent(0.75) : Theme.muted
    icon.drawTemplate(in: NSRect(x: 16, y: (bounds.height - 16) / 2, width: 16, height: 16), ink)
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    let width = bounds.width - 42 - 40
    (title as NSString).draw(in: NSRect(x: 42, y: detail.isEmpty ? 17 : 8, width: width, height: 18), withAttributes: [.font: NSFont.ui(ofSize: 13, weight: .semibold), .foregroundColor: ink, .paragraphStyle: style])
    (detail as NSString).draw(in: NSRect(x: 42, y: 27, width: width, height: 16), withAttributes: [.font: NSFont.ui(ofSize: 12), .foregroundColor: soft, .paragraphStyle: style])
    Icon.image("chevron-right", 16).drawTemplate(in: NSRect(x: bounds.width - 32, y: (bounds.height - 16) / 2, width: 16, height: 16), soft)
  }
}
