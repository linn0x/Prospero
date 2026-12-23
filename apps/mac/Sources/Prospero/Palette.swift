import AppKit
import ProsperoKit

/// ⌘K commands and ⌘P sessions and projects. It is a separate panel, so the
/// main window keeps its focused terminal and gets the keyboard back on close.
final class Palette: NSPanel, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
  enum Mode { case commands, open, archived }
  private struct Entry { var title: String; var detail: String; var symbol: String; var run: () -> Void }
  private unowned let controller: WindowController
  private let mode: Mode
  private var commands: Bool { mode == .commands }
  private var archived: [Session] = []
  private var loading: Task<Void, Never>?
  private let field = NSTextField()
  private let table = NSTableView()
  private let scroll = NSScrollView()
  private var entries: [Entry] = []
  private var closing = false

  init(_ controller: WindowController, _ mode: Mode) {
    self.controller = controller
    self.mode = mode
    super.init(contentRect: NSRect(x: 0, y: 0, width: 580, height: 380), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    isReleasedWhenClosed = false
    let back = NSVisualEffectView()
    back.material = .menu
    back.state = .active
    back.wantsLayer = true
    back.layer?.cornerRadius = 12
    back.layer?.masksToBounds = true
    contentView = back
    field.placeholderString = switch mode {
    case .commands: L("Type a command or session", "输入命令或会话")
    case .open: L("Open a session or project", "打开会话或项目")
    case .archived: L("Search archived sessions", "搜索已归档的会话")
    }
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: 17)
    field.delegate = self
    table.addTableColumn(NSTableColumn(identifier: .init("main")))
    table.headerView = nil
    table.backgroundColor = .clear
    table.rowHeight = 32
    table.style = .inset
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(clicked)
    table.refusesFirstResponder = true
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    field.frame = NSRect(x: 18, y: 336, width: 544, height: 26)
    scroll.frame = NSRect(x: 0, y: 6, width: 580, height: 320)
    back.addSubview(field)
    back.addSubview(scroll)
    refresh()
  }
  override var canBecomeKey: Bool { true }

  func present(over window: NSWindow) {
    setFrameOrigin(NSPoint(x: window.frame.midX - 290, y: window.frame.maxY - 380 - min(120, window.frame.height * 0.14)))
    window.addChildWindow(self, ordered: .above)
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
    let model = controller.model, app = model.app, query = field.stringValue.trimmingCharacters(in: .whitespaces)
    if mode == .archived { return refreshArchived(query) }
    var all: [Entry] = []
    if commands {
      func add(_ title: String, _ keys: String, _ symbol: String, _ action: Selector) {
        all.append(Entry(title: title, detail: keys, symbol: symbol) { [controller] in _ = controller.perform(action, with: nil) })
      }
      add(L("New Terminal", "新建终端"), "⌘T", "terminal", #selector(WindowController.newTerminal(_:)))
      add(L("New Session…", "新建会话…"), "⌘N", "square.and.pencil", #selector(WindowController.newSession(_:)))
      add(L("New Browser Page", "新建网页"), "⇧⌘B", "globe", #selector(WindowController.newBrowser(_:)))
      if model.session != nil {
        add(L("Split Right", "向右分屏"), "⌘D", "rectangle.split.2x1", #selector(WindowController.splitRight(_:)))
        add(L("Split Down", "向下分屏"), "⇧⌘D", "rectangle.split.1x2", #selector(WindowController.splitDown(_:)))
        add(L("Rename Session…", "重命名会话…"), "", "pencil", #selector(WindowController.renameSession(_:)))
        add(L("Archive Session", "归档会话"), "", "archivebox", #selector(WindowController.archiveSession(_:)))
      }
      add(L("Archived Sessions…", "已归档的会话…"), "", "archivebox", #selector(WindowController.showArchived(_:)))
      add(L("Find…", "查找…"), "⌘F", "magnifyingglass", #selector(WindowController.find(_:)))
      add(L("Toggle Sidebar", "显示或隐藏侧栏"), "⌘B", "sidebar.left", #selector(WindowController.toggleSidebar(_:)))
      add(L("Focus Mode", "专注模式"), "⌥⌘F", "rectangle.center.inset.filled", #selector(WindowController.toggleFocusMode(_:)))
    }
    if !commands || !query.isEmpty {
      for session in app.sorted(app.store.sessions.values.filter { !$0.isArchived }) {
        all.append(Entry(title: session.label, detail: app.projectName(session.workspace), symbol: session.kind == .pty ? "terminal" : "bubble.left") { model.open(session.id) })
      }
      for path in app.projects {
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

  /// The daemon searches: archived sessions are not all kept here.
  private func refreshArchived(_ query: String) {
    loading?.cancel()
    let model = controller.model, app = model.app
    loading = Task {
      if !query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
      guard !Task.isCancelled, let page = try? await app.store.client?.sessions(archived: true, text: query.isEmpty ? nil : query), !Task.isCancelled else { return }
      let dates = RelativeDateTimeFormatter()
      entries = page.items.map { session in
        let when = dates.localizedString(for: Date(timeIntervalSince1970: Double(session.updatedAt) / 1000), relativeTo: Date())
        return Entry(title: session.label, detail: "\(app.projectName(session.workspace)) · \(when)", symbol: "archivebox") { app.store.adopt(session); model.open(session.id) }
      }
      showEntries()
    }
  }

  private func showEntries() {
    table.reloadData()
    if !entries.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false); table.scrollRowToVisible(0) }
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
    close()
    action()
  }

  func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
  func tableView(_ view: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
    let entry = entries[row]
    let icon = NSImageView(image: NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil) ?? NSImage())
    icon.contentTintColor = .secondaryLabelColor
    icon.setContentHuggingPriority(.required, for: .horizontal)
    icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
    let title = NSTextField(labelWithString: entry.title), detail = NSTextField(labelWithString: entry.detail)
    title.lineBreakMode = .byTruncatingTail
    title.setContentHuggingPriority(.defaultLow, for: .horizontal)
    detail.textColor = .tertiaryLabelColor
    detail.lineBreakMode = .byTruncatingHead
    detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let stack = NSStackView(views: [icon, title, detail])
    stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 8)
    return stack
  }
}
