import AppKit
import ProsperoKit
import SwiftUI

extension ToolsDock.Tool {
  var title: String { switch self { case .files: L("Files", "文件"); case .search: L("Search", "搜索"); case .git: "Git"; case .terminal: L("Terminal", "终端"); case .details: L("Details", "详情") } }
  var icon: String { switch self { case .files: "files"; case .search: "search"; case .git: "git-branch"; case .terminal: "square-terminal"; case .details: "info" } }
}

/// Files, search and git of the project in front, at the right of its session.
final class ToolsPanel: Surface {
  private let model: WindowModel
  private let strip: ToolsStrip
  private var project: ProjectView?
  private var terminal: ShellView?, details: NSView?
  private let empty = NSTextField(wrappingLabelWithString: "")
  /// The session in front is at work: when it stops, its files have changed.
  private var working = false

  init(_ model: WindowModel) {
    self.model = model
    strip = ToolsStrip(model)
    super.init(Theme.panel, radius: 12)
    clipsToBounds = true
    empty.font = .ui(ofSize: 13)
    empty.textColor = Theme.muted
    empty.alignment = .center
    [strip, empty].forEach(addSubview)
    setAccessibilityRole(.group)
    setAccessibilityLabel(L("Tools", "工具"))
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  func update() {
    let tools = model.tools, dock = model.dock
    let busy = model.current.flatMap { model.app.store.sessions[$0] }.map { $0.status == .running } ?? false
    if working, !busy { tools?.refresh() }
    working = busy
    if project?.tools !== tools {
      project?.close()
      project = tools.map { ProjectView($0, model) }
      if let project { addSubview(project) }
    }
    strip.update(tools)
    let showsFile = tools?.showsFile == true && tools?.selected != nil
    let other = dock.active?.isProject == false && !showsFile
    project?.isHidden = other || dock.active == nil && !showsFile
    if let project, !project.isHidden { project.update(dock.active?.isProject == true ? dock.active : nil) }
    if let old = terminal, old.root != model.root { old.close(); terminal = nil }
    if other, dock.active == .terminal, terminal == nil, let root = model.root { let view = ShellView(root, model); terminal = view; addSubview(view) }
    terminal?.isHidden = !(other && dock.active == .terminal)
    terminal?.update()
    if other, dock.active == .details {
      if details == nil { let view = NSHostingView(rootView: DetailsView(model: model)); view.sizingOptions = []; view.safeAreaRegions = []; details = view; addSubview(view) }
    } else { details?.removeFromSuperview(); details = nil }
    empty.isHidden = project?.isHidden == false || details != nil || terminal?.isHidden == false
    empty.stringValue = tools == nil ? L("Add a workspace to browse its files.", "添加工作区后即可浏览文件。") : L("Tool tabs are closed. Open one with +.", "工具标签已关闭，点击 + 重新打开。")
    needsLayout = true
  }
  func close() { project?.close(); project = nil; terminal?.close(); terminal = nil; removeFromSuperview() }

  var shell: SessionPane? { terminal?.pane }

  var finder: NSTextView? { project?.finder }
  func focus(_ tool: ToolsDock.Tool) { if tool == .terminal { terminal?.takeFocus() } else { project?.focus(tool) } }
  func focusFile() { project?.focusFile() }

  override func layout() {
    super.layout()
    strip.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 36)
    project?.frame = NSRect(x: 1, y: 36, width: max(0, bounds.width - 2), height: max(0, bounds.height - 37))
    terminal?.frame = project?.frame ?? NSRect(x: 1, y: 36, width: max(0, bounds.width - 2), height: max(0, bounds.height - 37))
    details?.frame = NSRect(x: 1, y: 36, width: max(0, bounds.width - 2), height: max(0, bounds.height - 37))
    let size = empty.sizeThatFits(NSSize(width: max(60, bounds.width - 60), height: 200))
    empty.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
  }
}

/// Drag to resize; a double click restores the width.
final class ToolsHandle: Grip {
  private var hovering = false { didSet { needsDisplay = true } }
  init(_ model: WindowModel) {
    super.init(L("Resize the tools", "调整工具面板宽度"))
    let app = model.app
    // The panel is at the right: its width grows as the line goes left.
    stride = 20
    let most = { [unowned self] in min(ToolsDock.most, (superview?.bounds.width ?? 0) - 16 - ToolsDock.room - ToolsDock.gap) }
    spot = { [unowned self] in -(superview.map { $0.bounds.width - 16 - frame.minX } ?? 0) }
    range = { -max(ToolsDock.least, most())...(-ToolsDock.least) }
    read = { [unowned self] point in superview.map { -($0.bounds.width - 8 - $0.convert(point, from: nil).x - 4) } ?? 0 }
    move = { next in
      let width = min(max(ToolsDock.least, -next), most()).rounded()
      if model.toolsWide { model.widened(false) }
      if app.preferences.values.toolsWidth != width { app.preferences.values.toolsWidth = width }
    }
    restore = { model.widened(false); app.preferences.values.toolsWidth = 0 }
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }
  override func draw(_ rect: NSRect) {
    guard hovering else { return }
    Theme.accent.withAlphaComponent(0.65).setFill()
    NSBezierPath(roundedRect: NSRect(x: bounds.midX - 1.5, y: bounds.midY - 16, width: 3, height: 32), xRadius: 1.5, yRadius: 1.5).fill()
  }
}

// MARK: Tabs

/// The tools and the open files, in one row.
private final class ToolsStrip: NSView {
  private let model: WindowModel
  private let scroll = SidewaysScroll(), row = NSView(), line = Surface(Theme.hairline)
  private var tabs: [ToolTab] = [], files: [FileDocument] = []
  private var dragging: (document: FileDocument, offset: CGFloat)?, draggingTool: ToolsDock.Tool?
  private lazy var add = IconButton("plus", L("Open a tool", "打开工具标签"), size: 14) { [weak self] in self?.showMenu() }
  private lazy var wide = IconButton("maximize-2", L("Expand tools", "展开工具面板"), size: 13) { [model] in model.widened(!model.toolsWide) }
  private lazy var hide = IconButton("panel-right-close", L("Hide tools", "隐藏工具"), size: 14) { [model] in model.toggleTools() }

  init(_ model: WindowModel) {
    self.model = model
    super.init(frame: .zero)
    scroll.documentView = row
    scroll.drawsBackground = false
    scroll.hasHorizontalScroller = false
    scroll.horizontalScrollElasticity = .none
    scroll.verticalScrollElasticity = .none
    scroll.automaticallyAdjustsContentInsets = false
    [scroll, add, wide, hide, line].forEach(addSubview)
    setAccessibilityRole(.tabGroup)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }

  func update(_ tools: ProjectTools?) {
    let dock = model.dock
    files = tools?.documents ?? []
    let count = dock.tools.count + files.count
    while tabs.count > count { tabs.removeLast().removeFromSuperview() }
    while tabs.count < count { let tab = ToolTab(); tabs.append(tab); row.addSubview(tab) }
    let onFile = tools?.showsFile == true && tools?.selected != nil
    var chosen: ToolTab?
    for (tab, tool) in zip(tabs, dock.tools) {
      let selected = dock.active == tool && !(onFile && tools?.showsList == false) && !(onFile && !model.toolsBeside)
      tab.show(tool.title, icon: tool.icon, tint: nil, note: "", dirty: false, small: !files.isEmpty, selected: selected)
      tab.onSelect = { [weak self] in self?.show(tool) }
      tab.onClose = { [model] in model.closeTool(tool) }
      tab.onDrag = { [weak self, weak tab] event, ended in if let self, let tab { drag(tool, tab, event, ended) } }
      if selected { chosen = tab }
    }
    for (tab, file) in zip(tabs.dropFirst(dock.tools.count), files) {
      let look = ProjectPath.look(file.path), selected = onFile && tools?.selected === file
      if file.isReview { tab.show(L("Review", "审查"), icon: "git-compare", tint: nil, note: "", dirty: false, small: false, selected: selected) }
      else { tab.show(ProjectPath.name(file.path), icon: look.icon, tint: look.tint, note: file.staged.map { $0 ? L("Staged", "已暂存") : "Diff" } ?? "", dirty: file.dirty, small: false, selected: selected) }
      tab.toolTip = file.isReview ? L("Review the changes", "审查改动") : file.path
      tab.onSelect = { [weak tools] in tools?.select(file) }
      tab.onClose = { [weak self] in (self?.window?.windowController as? WindowController)?.closeFile(file) }
      tab.onDrag = { [weak self, weak tab] event, ended in if let self, let tab, let tools { drag(file, tab, event, ended, tools) } }
      if selected { chosen = tab }
    }
    wide.icon = Icon.image(model.toolsWide ? "minimize-2" : "maximize-2", 13)
    wide.toolTip = model.toolsWide ? L("Restore width", "恢复宽度") : L("Expand tools", "展开工具面板")
    wide.setAccessibilityLabel(wide.toolTip)
    wide.isHidden = model.toolsOver
    needsLayout = true
    layoutSubtreeIfNeeded()
    if let chosen { row.scrollToVisible(chosen.frame) }
  }

  private func show(_ tool: ToolsDock.Tool) { (window?.windowController as? WindowController)?.showTool(tool) }
  private func showMenu() {
    let menu = NSMenu()
    for tool in ToolsDock.Tool.allCases {
      let item = ActionItem(tool.title, icon: tool.icon) { [weak self] in self?.show(tool) }
      item.state = model.dock.tools.contains(tool) ? .on : .off
      menu.addItem(item)
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: add.bounds.maxY + 4), in: add)
  }

  private func drag(_ file: FileDocument, _ tab: ToolTab, _ event: NSEvent, _ ended: Bool, _ tools: ProjectTools) {
    let x = row.convert(event.locationInWindow, from: nil).x
    if ended { dragging = nil; needsLayout = true; return }
    if dragging == nil { dragging = (file, x - tab.frame.minX) }
    let file = dragging?.document ?? file, tab = files.firstIndex { $0 === file }.map { tabs[model.dock.tools.count + $0] } ?? tab
    let middle = x - (dragging?.offset ?? 0) + tab.frame.width / 2, others = tabs.dropFirst(model.dock.tools.count).filter { $0 !== tab }
    let target = others.filter { $0.frame.midX < middle }.count
    if files.firstIndex(where: { $0 === file }) != target { tools.move(file, to: target) }
  }

  private func drag(_ tool: ToolsDock.Tool, _ tab: ToolTab, _ event: NSEvent, _ ended: Bool) {
    // The tabs are filled again after every move, so what is dragged is kept here.
    let tool = draggingTool ?? tool
    draggingTool = ended ? nil : tool
    if ended { return }
    let x = row.convert(event.locationInWindow, from: nil).x, list = model.dock.tools
    let target = min(list.count - 1, tabs.prefix(list.count).filter { $0.frame.maxX <= x }.count)
    if list.firstIndex(of: tool) != target { model.dock.move(tool, to: target) }
  }

  override func layout() {
    super.layout()
    line.frame = NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    var end = bounds.width - 8
    for button in [hide, wide, add] where !button.isHidden { end -= 26; button.frame = NSRect(x: end, y: 5, width: 26, height: 26); end -= 2 }
    scroll.frame = NSRect(x: 8, y: 0, width: max(0, end - 10), height: bounds.height - 1)
    let gaps = CGFloat(max(0, tabs.count - 1)) * 2, natural = tabs.map(\.wantedWidth), sum = natural.reduce(0, +)
    let scale = sum > 0 ? min(1, (scroll.frame.width - gaps) / sum) : 1
    var x: CGFloat = 0
    for (tab, width) in zip(tabs, natural) {
      let width = tab.small ? 28 : scale < 1 ? max(min(width, 104), (width * scale).rounded(.down)) : width
      tab.frame = NSRect(x: x, y: 5, width: width, height: 26)
      x += width + 2
    }
    row.frame = NSRect(x: 0, y: 0, width: max(0, x - 2), height: scroll.frame.height)
  }
}

private final class ToolTab: NSView {
  var onSelect: (() -> Void)?, onClose: (() -> Void)?, onDrag: ((NSEvent, Bool) -> Void)?
  private(set) var small = false
  private var name = "", note = "", icon = "file", tint: NSColor?, dirty = false, selected = false, moved = false, start: NSPoint?
  private var hovering = false { didSet { refresh() } }
  private lazy var close = IconButton("x", L("Close Tab", "关闭标签"), size: 11, radius: 5) { [weak self] in self?.onClose?() }

  init() {
    super.init(frame: .zero)
    addSubview(close)
    setAccessibilityElement(true)
    setAccessibilityRole(.radioButton)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func accessibilityPerformPress() -> Bool { onSelect?(); return true }
  override func accessibilityChildren() -> [Any]? { [close] }

  func show(_ name: String, icon: String, tint: NSColor?, note: String, dirty: Bool, small: Bool, selected: Bool) {
    self.name = name; self.icon = icon; self.tint = tint; self.note = note; self.dirty = dirty; self.small = small; self.selected = selected
    toolTip = name
    setAccessibilityLabel([name, note, dirty ? L("unsaved", "未保存") : ""].filter { !$0.isEmpty }.joined(separator: ", "))
    setAccessibilityValue(selected)
    close.setAccessibilityLabel(L("Close ", "关闭 ") + name)
    refresh()
  }
  private var font: NSFont { .ui(ofSize: 12, weight: selected ? .medium : .regular) }
  private func width(_ text: String, _ font: NSFont) -> CGFloat { text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: font]).width) }
  var wantedWidth: CGFloat { small ? 28 : min(180, 27 + width(name, .ui(ofSize: 12, weight: .medium)) + (note.isEmpty ? 0 : width(note, .ui(ofSize: 10)) + 6) + 26) }
  private func refresh() { close.isHidden = small || !(hovering || selected && !dirty); needsDisplay = true }
  override func layout() { super.layout(); close.frame = NSRect(x: bounds.width - 21, y: 4, width: 18, height: 18) }

  override func draw(_ rect: NSRect) {
    if selected {
      let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5)
      Theme.raised.setFill(); path.fill()
      (Theme.glass ? Theme.border : Theme.borderStrong.withAlphaComponent(0.68)).setStroke(); path.stroke()
    } else if hovering { Theme.hover.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill() }
    let ink = selected || hovering ? Theme.text : Theme.muted
    Icon.image(icon, 13).drawTemplate(in: NSRect(x: small ? 7.5 : 8, y: 6.5, width: 13, height: 13), tint ?? ink)
    if small { return }
    let style = NSMutableParagraphStyle(), tail = NSFont.ui(ofSize: 10), noted = width(note, tail)
    style.lineBreakMode = .byTruncatingMiddle
    let end = bounds.width - 23, roomy = noted > 0 && end - 32 - noted >= 48
    (name as NSString).draw(with: NSRect(x: 26, y: 5, width: max(0, end - 26 - (roomy ? noted + 6 : 0)), height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style])
    if roomy { (note as NSString).draw(at: NSPoint(x: end - noted, y: 7), withAttributes: [.font: tail, .foregroundColor: Theme.muted]) }
    if dirty, close.isHidden { Theme.accent.setFill(); NSBezierPath(ovalIn: NSRect(x: bounds.width - 15, y: 10, width: 6, height: 6)).fill() }
  }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }
  override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { onClose?() } }
  override func mouseDown(with event: NSEvent) { start = event.locationInWindow; moved = false; onSelect?() }
  override func mouseDragged(with event: NSEvent) {
    guard let start, moved || abs(event.locationInWindow.x - start.x) >= 6 else { return }
    moved = true
    onDrag?(event, false)
  }
  override func mouseUp(with event: NSEvent) { if moved { onDrag?(event, true) }; start = nil }
}

// MARK: Project

/// The list of a tool and the open file, beside each other or one at a time.
private final class ProjectView: NSView {
  let tools: ProjectTools
  private let model: WindowModel
  private let side = Surface(.clear), sideLine = Surface(Theme.border), headLine = Surface(Theme.border), backLine = Surface(Theme.border)
  private let name = NSTextField(labelWithString: ""), folder = NSImageView(image: Icon.image("folder-open", 14))
  private var lists: [ToolsDock.Tool: ToolList] = [:], active: ToolsDock.Tool?
  private var file: (any DocumentView)?
  private var controller: WindowController? { window?.windowController as? WindowController }
  private lazy var pick = IconButton("chevron-down", L("Choose the project", "选择项目"), size: 13) { [weak self] in self?.choose() }
  private func choose() {
    let menu = NSMenu()
    for path in model.app.projects where !RemoteWorkspace.isRemote(path) {
      let item = ActionItem(model.app.projectName(path)) { [model] in model.layout.workspace = path }
      item.state = path == tools.root ? .on : .off
      item.toolTip = path
      menu.addItem(item)
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: pick.bounds.maxY + 4), in: pick)
  }
  private lazy var opened = IconButton(nil, "", title: "", font: .ui(ofSize: 12)) { [tools] in tools.showsFile = true }
  private lazy var quick = IconButton("file-search", L("Quick Open (⌘P)", "快速打开文件 (⌘P)"), size: 14) { [weak self] in self?.controller?.quickOpen(nil) }
  private lazy var newFile = IconButton("file-plus-2", L("New file", "新建文件"), size: 14) { [weak self] in if let self { controller?.create(in: tools, at: "", folder: false) } }
  private lazy var newFolder = IconButton("folder-plus", L("New folder", "新建文件夹"), size: 14) { [weak self] in if let self { controller?.create(in: tools, at: "", folder: true) } }
  private lazy var reload = IconButton("refresh-cw", L("Refresh project", "刷新项目"), size: 14) { [tools] in tools.refresh(); if !tools.query.text.isEmpty { tools.search() } }
  private lazy var back = IconButton("arrow-left", "", title: " ", size: 14, font: .ui(ofSize: 12)) { [tools] in tools.showsFile = false; tools.showsList = true }

  init(_ tools: ProjectTools, _ model: WindowModel) {
    self.tools = tools; self.model = model
    super.init(frame: .zero)
    clipsToBounds = true
    folder.contentTintColor = Theme.muted
    name.font = .ui(ofSize: 13, weight: .medium)
    name.textColor = Theme.muted
    name.lineBreakMode = .byTruncatingTail
    name.toolTip = tools.root
    [folder, name, pick, opened, quick, newFile, newFolder, reload, headLine].forEach(side.addSubview)
    [side, sideLine, back, backLine].forEach(addSubview)
    tools.refresh()
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }

  func close() { file?.close(); lists.values.forEach { $0.close() }; removeFromSuperview() }
  private var beside: Bool { bounds.width >= 620 }

  func update(_ tool: ToolsDock.Tool?) {
    name.stringValue = model.app.projectName(tools.root)
    // With no session in front, the project of the tools can be chosen.
    pick.isHidden = model.tab != nil || model.app.projects.filter { !RemoteWorkspace.isRemote($0) }.count < 2
    if let tool, tool != active {
      active = tool
      let list = lists[tool] ?? {
        let new: ToolList = switch tool { case .files: FilesList(tools); case .search: SearchList(tools); case .git: GitList(tools); case .terminal, .details: fatalError("not a list") }
        lists[tool] = new
        side.addSubview(new)
        return new
      }()
      for view in lists.values { view.isHidden = view !== list }
      if tool == .git { tools.gitWanted = true }
    }
    if file?.document !== tools.selected {
      let held = file.map { view in (window?.firstResponder as? NSView)?.isDescendant(of: view) == true } ?? false
      file?.close()
      file = tools.selected.map { document -> any DocumentView in if document.isReview { ReviewView(document, tools) } else { FileView(document, tools) } }
      if let file { addSubview(file) }
      if held { DispatchQueue.main.async { [weak self] in self?.focusFile() } }
    }
    let count = tools.documents.count
    opened.label = L("Open files (\(count))", "打开的文件 (\(count))")
    opened.setAccessibilityLabel(opened.label)
    let title = switch active { case .search: L("Back to results", "返回搜索结果"); case .git: L("Back to changes", "返回变更"); default: L("Back to files", "返回文件") }
    back.label = title
    back.toolTip = title
    back.setAccessibilityLabel(title)
    [newFile, newFolder].forEach { $0.isHidden = active != .files }
    needsLayout = true
  }

  var finder: NSTextView? { file?.isHidden == false ? file?.finder : nil }
  func focusFile() { layoutSubtreeIfNeeded(); if let target = file?.focusTarget { window?.makeFirstResponder(target) } }
  func focus(_ tool: ToolsDock.Tool) { layoutSubtreeIfNeeded(); if let list = lists[tool], !side.isHidden { list.takeFocus() } }

  override func layout() {
    super.layout()
    let hasFile = file != nil && tools.showsFile, both = hasFile && beside
    let listWidth = both ? tools.showsList && active != nil ? min(280, max(200, (bounds.width * 0.3).rounded())) : 0 : bounds.width
    side.isHidden = hasFile && !both || both && listWidth == 0
    file?.isHidden = !hasFile
    file?.wide = both
    let left = both ? bounds.width - listWidth : 0
    side.frame = NSRect(x: left, y: 0, width: listWidth, height: bounds.height)
    sideLine.isHidden = !both || listWidth == 0
    sideLine.frame = NSRect(x: left - 1, y: 0, width: 1, height: bounds.height)
    let bar: CGFloat = hasFile && !both ? 39 : 0
    back.isHidden = bar == 0 || active == nil
    backLine.isHidden = back.isHidden
    back.frame = NSRect(x: 6, y: 6, width: back.wantedWidth, height: 26)
    backLine.frame = NSRect(x: 0, y: 38, width: bounds.width, height: 1)
    let top = back.isHidden ? 0 : bar
    file?.frame = NSRect(x: 0, y: top, width: both ? left - (listWidth > 0 ? 1 : 0) : bounds.width, height: max(0, bounds.height - top))
    var x = listWidth - 8
    opened.isHidden = tools.documents.isEmpty || both
    for button in [reload, newFolder, newFile, quick, opened] where !button.isHidden {
      let width = button === opened ? opened.wantedWidth : 26
      x -= width
      button.frame = NSRect(x: x, y: 7, width: width, height: 26)
      x -= 2
    }
    folder.frame = NSRect(x: 12, y: 13, width: 14, height: 14)
    let room = max(0, x - 36), wide = pick.isHidden ? room : min(max(0, room - 24), ceil(name.intrinsicContentSize.width) + 2)
    name.frame = NSRect(x: 33, y: 12, width: wide, height: 17)
    pick.frame = NSRect(x: 33 + wide + 2, y: 9, width: 22, height: 22)
    headLine.frame = NSRect(x: 0, y: 39, width: listWidth, height: 1)
    for list in lists.values { list.frame = NSRect(x: 0, y: 40, width: listWidth, height: max(0, bounds.height - 40)) }
    if model.toolsBeside != beside { DispatchQueue.main.async { [model, weak self] in if let self { model.toolsBeside = self.beside } } }
  }
}

private class ToolList: NSView {
  let tools: ProjectTools
  private var watcher: Watcher?
  init(_ tools: ProjectTools) { self.tools = tools; super.init(frame: .zero) }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }
  final func watch() { watcher = Watcher { [weak self] in self?.update() } }
  func close() { watcher?.stop(); removeFromSuperview() }
  func update() {}
  func takeFocus() {}
  var controller: WindowController? { window?.windowController as? WindowController }
  /// Rows of text depend on the width.
  private var width: CGFloat = 0
  override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); if size.width != width { width = size.width; resized() } }
  func resized() {}
}

// MARK: Files

private final class FilesList: ToolList {
  private let filter = FieldBox(L("Filter files…", "筛选文件…"), icon: "search"), list = RowList(L("Files", "文件"))
  private var rows: [FileTree.Row] = []

  override init(_ tools: ProjectTools) {
    super.init(tools)
    filter.field.stringValue = tools.filter
    filter.onChange = { tools.filter = $0.trimmingCharacters(in: .whitespaces) }
    filter.onKey = { [weak self] key in
      if key == #selector(NSResponder.cancelOperation(_:)) { self?.filter.field.stringValue = ""; tools.filter = ""; return true }
      if key == #selector(NSResponder.moveDown(_:)) || key == #selector(NSResponder.insertNewline(_:)) { self?.takeFocus(); return true }
      return false
    }
    list.onKey = { [weak self] event, row in self?.key(event, row) ?? false }
    list.menuFor = { [weak self] in self?.menu($0) }
    [filter, list].forEach(addSubview)
    watch()
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override func takeFocus() { window?.makeFirstResponder(list.focusTarget) }
  override func layout() {
    super.layout()
    filter.frame = NSRect(x: 10, y: 9, width: max(0, bounds.width - 20), height: 30)
    list.frame = NSRect(x: 0, y: 42, width: bounds.width, height: max(0, bounds.height - 42))
  }

  override func update() {
    let next = tools.tree.rows(filter: tools.filter), shown = tools.selected.flatMap { tools.showsFile && $0.staged == nil ? $0.path : nil }
    defer { selected = shown }
    if next == rows, shown == selected { return }
    let same = next == rows
    rows = next
    if same { list.freshen() } else { reload() }
  }
  private var selected: String?
  override func resized() { if rows.contains(where: { if case .failed = $0 { true } else { false } }) { reload() } }
  private func reload() {
    let width = bounds.width
    list.show(rows.count, height: { [weak self] in if let self, case .failed(_, let reason, _) = self.rows[$0] { RowView.height(reason, width - 38) } else { 31 } }, look: { [weak self] in self?.look($0) ?? RowLook() })
  }

  private func look(_ index: Int) -> RowLook {
    guard rows.indices.contains(index) else { return RowLook() }
    func note(_ text: String, _ depth: Int) -> RowLook { RowLook(title: text, ink: Theme.muted, indent: CGFloat(depth) * 14 + (depth > 0 ? 21 : 0)) }
    switch rows[index] {
    case .loading(let depth): return note(L("Loading…", "正在读取…"), depth)
    case .empty(let depth): return note(L("Empty folder", "空文件夹"), depth)
    case .more(let depth): return note(L("Showing the first 2,000 entries", "仅显示前 2,000 项"), depth)
    case .failed(let path, let reason, let depth):
      var look = note(reason, depth)
      look.ink = Theme.red
      look.wraps = true
      look.action = ("refresh-cw", L("Retry", "重试"), true, { [tools] in tools.read(path) })
      return look
    case .entry(let path, let file, let depth, let open):
      let folder = file.kind == "dir", kind = ProjectPath.look(path)
      var look = RowLook(title: file.name + (file.kind == "symlink" ? "  ↗" : ""), icon: folder ? open ? "folder-open" : "folder" : kind.icon, tint: folder ? Theme.muted : kind.tint, indent: CGFloat(depth) * 14 + (folder ? 0 : 21), open: folder ? open : nil)
      look.selected = tools.showsFile && tools.selected?.path == path && tools.selected?.staged == nil
      look.tip = path
      look.press = { [tools] in if folder { tools.setFolder(path, open: !open) } else { tools.open(path) } }
      return look
    }
  }
  private func key(_ event: NSEvent, _ row: Int) -> Bool {
    guard rows.indices.contains(row), case .entry(let path, let file, let depth, let open) = rows[row], [123, 124].contains(event.keyCode) else { return false }
    if event.keyCode == 124, file.kind == "dir" { tools.setFolder(path, open: true) }
    else if event.keyCode == 123, open { tools.setFolder(path, open: false) }
    else if event.keyCode == 123, depth > 0, let up = rows.firstIndex(where: { $0.path == ProjectPath.parent(path) }) { list.choose(up) }
    return true
  }
  private func menu(_ row: Int) -> NSMenu? {
    guard rows.indices.contains(row), case .entry(let path, let file, _, _) = rows[row] else { return nil }
    let menu = NSMenu(), tools = tools
    if file.kind == "dir" {
      menu.addItem(ActionItem(L("New File", "新建文件"), icon: "file-plus-2") { [weak self] in self?.controller?.create(in: tools, at: path, folder: false) })
      menu.addItem(ActionItem(L("New Folder", "新建文件夹"), icon: "folder-plus") { [weak self] in self?.controller?.create(in: tools, at: path, folder: true) })
    }
    menu.addItem(ActionItem(L("Copy Relative Path", "复制相对路径"), icon: "copy") { Clipboard.set(path) })
    menu.addItem(ActionItem(L("Reveal in Finder", "在访达中显示"), icon: "folder-open") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: tools.root).appendingPathComponent(path)]) })
    menu.addItem(ActionItem(L("Rename", "重命名"), icon: "pencil", enabled: file.kind != "symlink") { [weak self] in self?.controller?.rename(path, in: tools) })
    menu.addItem(ActionItem(L("Move to Trash", "移入回收站"), icon: "trash-2", enabled: file.kind != "symlink") { [weak self] in self?.controller?.trash(path, in: tools) })
    return menu
  }
}

// MARK: Search

private final class SearchList: ToolList {
  private enum Row { case file(String), match(SearchMatch), note(String) }
  private let text = FieldBox(L("Search text in files…", "搜索文件中的文本…"), icon: "search"), filter = FieldBox(L("Path contains, e.g. src/ or .tsx", "文件路径包含，例如 src/ 或 .tsx"))
  private let summary = NSTextField(labelWithString: ""), line = Surface(Theme.border), list = RowList(L("Results", "搜索结果"))
  private lazy var matchCase = IconButton("case-sensitive", L("Match case", "区分大小写"), size: 17) { [tools] in tools.query.matchCase.toggle() }
  private lazy var wholeWord = IconButton("whole-word", L("Whole word", "全字匹配"), size: 17) { [tools] in tools.query.wholeWord.toggle() }
  private lazy var again = PillButton(L("Try Again", "重试"), .plain) { [tools] in tools.search() }
  private var rows: [Row] = [], shown: SearchResult?, shownNote: String?

  override init(_ tools: ProjectTools) {
    super.init(tools)
    text.field.stringValue = tools.query.text
    filter.field.stringValue = tools.query.filter
    text.onChange = { tools.query.text = String($0.prefix(256)) }
    filter.onChange = { tools.query.filter = String($0.prefix(256)) }
    text.onKey = { [weak self] key in
      if key == #selector(NSResponder.insertNewline(_:)) { tools.search(); return true }
      if key == #selector(NSResponder.moveDown(_:)), let self { window?.makeFirstResponder(list.focusTarget); return true }
      return false
    }
    summary.font = .ui(ofSize: 12)
    summary.textColor = Theme.muted
    summary.lineBreakMode = .byTruncatingTail
    [text, filter, matchCase, wholeWord, summary, line, list, again].forEach(addSubview)
    watch()
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override func takeFocus() { window?.makeFirstResponder(text.field); text.field.selectText(nil) }
  override func layout() {
    super.layout()
    let width = max(0, bounds.width - 24)
    text.frame = NSRect(x: 12, y: 11, width: width, height: 30)
    filter.frame = NSRect(x: 12, y: 49, width: max(0, width - 64), height: 30)
    matchCase.frame = NSRect(x: bounds.width - 12 - 58, y: 50, width: 28, height: 28)
    wholeWord.frame = NSRect(x: bounds.width - 12 - 28, y: 50, width: 28, height: 28)
    line.frame = NSRect(x: 0, y: 91, width: bounds.width, height: 1)
    summary.frame = NSRect(x: 14, y: 100, width: max(0, bounds.width - 28), height: 16)
    list.frame = NSRect(x: 0, y: 122, width: bounds.width, height: max(0, bounds.height - 122))
    again.frame = NSRect(x: bounds.width - 12 - again.wantedWidth, y: 95, width: again.wantedWidth, height: 26)
  }

  override func update() {
    let query = tools.query, found = tools.found
    again.isHidden = tools.searchError == nil || tools.searching
    matchCase.chosen = query.matchCase
    wholeWord.chosen = query.wholeWord
    let files = Set(found?.matches.map(\.path) ?? []).count
    summary.stringValue = tools.searching ? L("Searching…", "正在搜索…") : found.map { L("\($0.matches.count.of("result")) in \(files.of("file"))", "\($0.matches.count) 条结果 · \(files) 个文件") } ?? L("Skips dependencies, build outputs and binary files", "自动忽略依赖、构建产物和二进制文件")
    let note = tools.searchError ?? (found == nil ? (tools.searching ? "" : L("Search text files throughout this project. Select a result to jump to its line.", "搜索当前项目的所有文本文件，点击结果跳转到对应行。"))
      : found!.matches.isEmpty ? L("No matches. Try another query or adjust the search options.", "没有匹配结果。试试其他关键词，或调整搜索选项。") : nil)
    if found == shown, note == shownNote, !rows.isEmpty { return }
    shown = found
    shownNote = note
    rows = []
    if let note { if !note.isEmpty { rows.append(.note(note)) } }
    if let found {
      if found.truncated { rows.append(.note(L("Search limit reached. Refine your query or path filter.", "搜索达到限制，请缩小关键词或路径范围。"))) }
      if found.skipped > 0 { rows.append(.note(L("Skipped \(found.skipped) large, binary or unreadable files", "已跳过 \(found.skipped) 个过大、二进制或无法读取的文件"))) }
      var last: String?
      for match in found.matches { if match.path != last { rows.append(.file(match.path)); last = match.path }; rows.append(.match(match)) }
    }
    reload()
  }
  override func resized() { reload() }
  private func reload() {
    let width = bounds.width
    list.show(rows.count, height: { [weak self] in switch self?.rows[$0] { case .note(let text): RowView.height(text, width); case .file: 32; default: 26 } }, look: { [weak self, tools] in
      switch self?.rows[$0] {
      case .note(let text): return RowLook(title: text, ink: tools.searchError == nil ? Theme.muted : Theme.red, wraps: true)
      case .file(let path): return RowLook(title: path, bold: true, tip: path)
      case .match(let match): return RowLook(title: match.text.trimmingCharacters(in: .whitespaces), number: match.line, mono: true, tip: "\(match.path):\(match.line):\(match.column)", press: { tools.open(match.path, line: match.line) })
      case nil: return RowLook()
      }
    })
  }
}

// MARK: Git

private final class GitList: ToolList {
  private enum Row { case head(String, Int, [GitFile]?, Bool), file(GitFile, Bool), commit(GitCommit), note(String) }
  private lazy var branch = IconButton("git-branch", L("Switch branch", "切换分支"), title: "", size: 14, font: .ui(ofSize: 13, weight: .semibold), tint: Theme.text) { [weak self] in self?.chooseBranch() }
  private lazy var pull = IconButton("arrow-down", L("Pull", "拉取"), title: "", size: 13, font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular)) { [tools] in tools.sync("pull") }
  private lazy var push = IconButton("arrow-up", L("Push", "推送"), title: "", size: 13, font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular)) { [tools] in tools.sync("push") }
  private lazy var review = IconButton("git-compare", L("Review the changes", "审查改动"), size: 14) { [tools] in tools.showReview() }
  private let caption = NSTextField(labelWithString: L("Commit message", "提交说明")), box = Surface(Theme.field, line: Theme.border, radius: 9), scroll = NSScrollView(), message = CommitText()
  private let hint = NSTextField(labelWithString: L("Describe your changes…", "描述本次更改…")), note = NSTextField(wrappingLabelWithString: ""), list = RowList(L("Changes", "变更"))
  private lazy var commit = PillButton(L("Commit staged changes", "提交已暂存的更改"), .primary, icon: "check", radius: 8) { [tools] in tools.commit() }
  private lazy var retry = PillButton(L("Retry", "重试"), .plain, radius: 7) { [tools] in tools.changeError = nil; tools.refreshGit() }
  private var rows: [Row] = []

  override init(_ tools: ProjectTools) {
    super.init(tools)
    branch.leftAligned = true
    branch.opens = true
    caption.font = .ui(ofSize: 13, weight: .medium)
    caption.textColor = Theme.text
    hint.font = .ui(ofSize: 13)
    hint.textColor = Theme.muted
    note.font = .ui(ofSize: 12)
    message.font = .ui(ofSize: 13)
    message.textColor = Theme.text
    message.insertionPointColor = Theme.accent
    message.drawsBackground = false
    message.isRichText = false
    message.allowsUndo = true
    message.textContainerInset = NSSize(width: 3, height: 7)
    message.isVerticallyResizable = true
    message.autoresizingMask = [.width]
    message.string = tools.message
    message.setAccessibilityLabel(L("Commit message", "提交说明"))
    message.onChange = { tools.message = String($0.prefix(4000)) }
    message.onCommit = { tools.commit() }
    scroll.documentView = message
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    commit.font = .ui(ofSize: 13, weight: .medium)
    retry.font = .ui(ofSize: 12, weight: .medium)
    [box, scroll, hint].forEach(addSubview)
    [branch, pull, push, review, caption, commit, note, retry, list].forEach(addSubview)
    list.menuFor = { [weak self] in self?.menu($0) }
    watch()
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override func takeFocus() { window?.makeFirstResponder(list.focusTarget) }

  override func update() {
    let status = tools.status, busy = tools.gitBusy, repository = status?.branch != nil
    branch.label = status?.branch ?? ""
    branch.toolTip = L("Switch branch", "切换分支")
    branch.setAccessibilityLabel(L("Branch ", "分支 ") + (status?.branch ?? ""))
    let ahead = status?.ahead ?? 0, behind = status?.behind ?? 0, tracked = tools.branches?.branches.first { $0.name == tools.branches?.current }?.upstream != nil
    pull.label = behind > 0 ? String(behind) : ""
    pull.toolTip = behind > 0 ? L("Pull \(behind.of("commit"))", "拉取 \(behind) 个提交") : L("Pull", "拉取")
    push.label = ahead > 0 ? String(ahead) : ""
    push.toolTip = ahead > 0 ? L("Push \(ahead.of("commit"))", "推送 \(ahead) 个提交") : tracked ? L("Push", "推送") : L("Push and track this branch", "推送并跟踪这个分支")
    pull.setAccessibilityLabel(L("Pull", "拉取"))
    push.setAccessibilityLabel(L("Push", "推送"))
    pull.tint = behind > 0 ? Theme.text : Theme.muted
    push.tint = ahead > 0 ? Theme.text : Theme.muted
    // Nothing is brought from where the branch is not kept.
    pull.isEnabled = !busy && tracked
    push.isEnabled = !busy && tools.branches?.current != nil
    [branch, pull, push, review, caption, box, scroll, commit].forEach { $0.isHidden = !repository }
    if message.string != tools.message { message.string = tools.message }
    message.isEditable = !busy
    hint.isHidden = !repository || !tools.message.isEmpty
    commit.isEnabled = repository && !busy && !(status?.staged.isEmpty ?? true) && !tools.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    commit.title = busy ? L("Working…", "正在处理…") : L("Commit staged changes", "提交已暂存的更改")
    let problem = tools.changeError ?? tools.gitError
    note.stringValue = problem ?? tools.gitNotice ?? (status == nil ? L("Loading repository…", "正在读取仓库…") : repository ? "" : L("No Git repository\nSelect a Git project to review changes and commit history.", "不是 Git 仓库\n选择一个 Git 项目，即可查看变更和提交历史。"))
    note.textColor = problem == nil ? tools.gitNotice == nil ? Theme.muted : Theme.green : Theme.red
    note.isHidden = note.stringValue.isEmpty
    retry.isHidden = problem == nil
    list.isHidden = !repository
    rows = []
    if let status, repository {
      for (files, staged) in [(status.staged, true), (status.changes, false)] {
        rows.append(.head(staged ? L("Staged changes", "已暂存") : L("Changes", "工作区变更"), files.count, files, staged))
        rows += files.map { .file($0, staged) }
        if files.isEmpty { rows.append(.note(staged ? L("No staged files", "暂无暂存的文件") : L("Working tree clean", "工作区干净"))) }
      }
      rows.append(.head(L("Recent commits", "最近提交"), tools.history.count, nil, false))
      rows += tools.history.map { .commit($0) }
      if tools.history.isEmpty { rows.append(.note(L("No commits yet", "尚无提交"))) }
    }
    _ = tools.selected
    _ = tools.showsFile
    list.show(rows.count, height: { [weak self] in switch self?.rows[$0] { case .head: 38; case .commit: 44; case .file(let file, _): file.path.contains("/") ? 42 : 32; default: 32 } }, look: { [weak self] in self?.look($0) ?? RowLook() })
    needsLayout = true
  }

  /// The branches to go to, a new one, and the page where a pull request is made.
  private func chooseBranch() {
    let menu = NSMenu(), known = tools.branches, busy = tools.gitBusy
    for entry in known?.branches ?? [] {
      let item = ActionItem(entry.name, enabled: !busy && entry.name != known?.current) { [tools] in tools.switchTo(entry.name, create: false) }
      item.state = entry.name == known?.current ? .on : .off
      menu.addItem(item)
    }
    if menu.items.count > 0 { menu.addItem(.separator()) }
    menu.addItem(ActionItem(L("New Branch…", "新建分支…"), icon: "plus", enabled: !busy) { [weak self, tools] in tools.ask(L("Name of the new branch", "新分支的名称"), in: self?.window) { tools.switchTo($0, create: true) } })
    menu.addItem(ActionItem(L("Fetch", "获取远程更新"), icon: "refresh-cw", enabled: !busy) { [tools] in tools.sync("fetch") })
    if let web = known?.web, let current = known?.current, let page = URL(string: web + "/compare/" + (current.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? current) + "?expand=1") {
      menu.addItem(.separator())
      menu.addItem(ActionItem(L("Create Pull Request on GitHub", "在 GitHub 上创建 PR"), icon: "git-pull-request") { NSWorkspace.shared.open(page) })
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: branch.bounds.maxY + 4), in: branch)
  }
  private func menu(_ index: Int) -> NSMenu? {
    guard rows.indices.contains(index), case .file(let file, let staged) = rows[index] else { return nil }
    let menu = NSMenu(), tools = tools, free = !tools.gitBusy
    menu.addItem(ActionItem(staged ? L("Unstage", "取消暂存") : L("Stage", "暂存"), icon: staged ? "minus" : "plus", enabled: free) { tools.stage([file], undo: staged) })
    if file.worktree != "D" || staged { menu.addItem(ActionItem(L("Open File", "打开文件"), icon: "external-link") { [weak self] in self?.controller?.openFile(file.path) }) }
    // What git does not know yet has nothing to go back to.
    if !staged, !file.untracked {
      menu.addItem(.separator())
      let name = ProjectPath.name(file.path)
      menu.addItem(ActionItem(L("Discard Changes…", "还原改动…"), icon: "undo-2", enabled: free) { [weak self] in tools.confirm(L("Discard the changes of \(name)?", "还原 \(name) 的改动？"), L("Discard", "还原"), in: self?.window) { tools.discard(file.path) } })
    }
    return menu
  }

  private static let read = ISO8601DateFormatter()
  private func look(_ index: Int) -> RowLook {
    guard rows.indices.contains(index) else { return RowLook() }
    let tools = tools, free = !tools.gitBusy
    switch rows[index] {
    case .note(let text): return RowLook(title: text, ink: Theme.muted)
    case .head(let title, let count, let files, let staged):
      var look = RowLook(title: title, badge: String(count), icon: files == nil ? "git-commit-horizontal" : nil, bold: true, topLine: true)
      if let files { look.action = (staged ? "minus" : "plus", staged ? L("Unstage all", "取消全部暂存") : L("Stage all", "暂存全部"), free && !files.isEmpty, { tools.stage(files, undo: staged) }) }
      return look
    case .file(let file, let staged):
      var look = RowLook(title: ProjectPath.name(file.path), small: ProjectPath.parent(file.path), badge: file.untracked ? "U" : staged ? file.index : file.worktree)
      look.tip = file.originalPath.map { "\($0) → \(file.path)" } ?? file.path
      look.selected = tools.showsFile && tools.selected?.path == file.path && tools.selected?.staged == staged
      look.action = (staged ? "minus" : "plus", (staged ? L("Unstage ", "取消暂存 ") : L("Stage ", "暂存 ")) + file.path, free, { tools.stage([file], undo: staged) })
      look.press = { tools.open(file.path, staged: staged) }
      return look
    case .commit(let commit):
      let date = Self.read.date(from: commit.date).map { $0.formatted(date: .numeric, time: .omitted) } ?? commit.date
      return RowLook(title: commit.subject, small: "\(commit.author) · \(date)", tail: commit.hash, icon: "git-commit-horizontal", tip: "\(commit.hash) · \(commit.author) · \(commit.date)")
    }
  }

  override func resized() { needsLayout = true }
  override func layout() {
    super.layout()
    let width = max(0, bounds.width - 24)
    var y: CGFloat = 0
    if !branch.isHidden {
      var end = bounds.width - 8
      for button in [push, pull, review] { let wide = max(26, button.wantedWidth); end -= wide; button.frame = NSRect(x: end, y: 7, width: wide, height: 26); end -= 2 }
      branch.frame = NSRect(x: 8, y: 7, width: min(branch.wantedWidth, max(0, end - 12)), height: 26)
      caption.frame = NSRect(x: 12, y: 40, width: width, height: 17)
      box.frame = NSRect(x: 12, y: 62, width: width, height: 66)
      scroll.frame = box.frame.insetBy(dx: 5, dy: 1)
      hint.frame = NSRect(x: 25, y: 70, width: max(0, width - 26), height: 17)
      commit.frame = NSRect(x: 12, y: 137, width: width, height: 30)
      y = 179
    }
    if !note.isHidden {
      let height = ceil(note.sizeThatFits(NSSize(width: width, height: 400)).height)
      note.frame = NSRect(x: 14, y: y + (y == 0 ? 14 : 0), width: max(0, width - 4), height: height)
      y = note.frame.maxY + 8
      if !retry.isHidden { retry.frame = NSRect(x: 12, y: y, width: retry.wantedWidth, height: 26); y += 34 }
    }
    list.frame = NSRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y))
  }
}

private final class CommitText: NSTextView {
  var onChange: ((String) -> Void)?, onCommit: (() -> Void)?
  override func didChangeText() { super.didChangeText(); onChange?(string) }
  override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
    item.action == #selector(paste(_:)) ? NSPasteboard.shared.string(forType: .string) != nil : super.validateUserInterfaceItem(item)
  }
  override func paste(_ sender: Any?) { if let text = NSPasteboard.shared.string(forType: .string) { insertText(text, replacementRange: selectedRange()) } }
  /// Tab goes on to the next control, ⌘Return commits.
  override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if window?.firstResponder === self, event.keyCode == 36, event.modifierFlags.contains(.command) { onCommit?(); return true }
    return super.performKeyEquivalent(with: event)
  }
}
