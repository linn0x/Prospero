import AppKit
import ProsperoKit

/// A conversation: its turns below each other and the message field.
final class ChatView: NSView, LinkOpener {
  let id: String
  var onFocus: (() -> Void)?
  var onReady: (() -> Void)?
  /// How many were found, which one is shown, whether there may be more in older messages, and whether those are being read.
  var onFind: ((_ count: Int, _ at: Int?, _ more: Bool, _ busy: Bool) -> Void)?
  let composer: Composer
  private let app: AppModel, store: TimelineStore
  /// The requests that the master Bot works on beside its conversation.
  private let talk: BotTalk?
  private let scroll = NSScrollView(), list = List(), notice = NSTextField(labelWithString: "")
  private let nav = Nav()
  private lazy var latest = PillButton(L("Jump to Latest", "回到最新"), .float, icon: "arrow-down") { [weak self] in self?.jump() }
  private var turns: [(turn: Turn, view: TurnView)] = [], views: [String: TurnView] = [:], tops: [CGFloat] = []
  private var heights: [String: (width: CGFloat, height: CGFloat)] = [:]
  private var watcher: Watcher?
  private var revision: Int64 = -1, ready = false, arranging = false, refining = false
  /// The newest text stays in view until the user scrolls away from it.
  private var follows = true
  private static var drafts: [String: Composer.Draft] = [:]

  private final class List: NSView { override var isFlipped: Bool { true } }

  /// A short line for every question; a click goes there.
  private final class Nav: NSView {
    var count = 0, current = 0
    var go: ((Int) -> Void)?
    var title: ((Int) -> String)?
    init() {
      super.init(frame: .zero)
      setAccessibilityElement(true)
      setAccessibilityRole(.slider)
      setAccessibilityLabel(L("Questions", "提问导航"))
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func accessibilityValue() -> Any? { count == 0 ? "" : L("\(current + 1) of \(count)", "第 \(current + 1) 个，共 \(count) 个") + (title.map { ": " + $0(current) } ?? "") }
    override func accessibilityPerformIncrement() -> Bool { if current + 1 < count { go?(current + 1) }; return true }
    override func accessibilityPerformDecrement() -> Bool { if current > 0 { go?(current - 1) }; return true }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      trackingAreas.forEach(removeTrackingArea)
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) {
      let index = Int((convert(event.locationInWindow, from: nil).y - top) / 16)
      toolTip = count > 1 && (0..<shown).contains(index) ? title?(index + first) : nil
    }
    override var isFlipped: Bool { true }
    /// The part of a long conversation around what is on screen.
    private var first: Int { min(max(0, current - shown / 2), count - shown) }
    private var shown: Int { min(count, Int(bounds.height / 16)) }
    private var top: CGFloat { (bounds.height - CGFloat(shown) * 16) / 2 }
    override func draw(_ rect: NSRect) {
      guard count > 1 else { return }
      for index in 0..<shown {
        let on = index + first == current, wide: CGFloat = on ? 16 : 8
        (on ? Theme.accent : Theme.borderStrong).setFill()
        NSBezierPath(roundedRect: NSRect(x: (bounds.width - wide) / 2, y: top + CGFloat(index) * 16 + 6.5, width: wide, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
      }
    }
    override func mouseDown(with event: NSEvent) {
      let index = Int((convert(event.locationInWindow, from: nil).y - top) / 16)
      if count > 1, (0..<shown).contains(index) { go?(index + first) }
    }
  }

  static func of(_ view: NSView) -> ChatView? {
    var next = view.superview
    while let view = next { if let chat = view as? ChatView { return chat }; next = view.superview }
    return nil
  }

  init(_ session: Session, app: AppModel) {
    id = session.id
    self.app = app
    store = TimelineStore(session.id, endpoint: app.endpoint)
    let place = app.bots.of(session.id)
    talk = place?.bot.isMaster == true && place?.thread?.isDesktop == true ? app.bots.talk(session.id) : nil
    composer = Composer(Self.drafts[session.id] ?? .init(text: app.preferences.values.drafts[session.id]?.text ?? ""))
    super.init(frame: .zero)
    wantsLayer = true
    composer.owner = self
    scroll.drawsBackground = false
    scroll.wantsLayer = true
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.automaticallyAdjustsContentInsets = false
    scroll.documentView = list
    scroll.contentView.postsBoundsChangedNotifications = true
    notice.font = .ui(ofSize: 13)
    notice.textColor = Theme.muted
    notice.alignment = .center
    latest.font = .ui(ofSize: 13, weight: .medium)
    latest.isHidden = true
    nav.go = { [weak self] in self?.show(turn: $0) }
    nav.title = { [weak self] index in self.flatMap { chat in chat.turns.indices.contains(index) ? chat.turns[index].turn.users.first.map { String(BotText.plain(chat.store.text($0)).prefix(120)) } : nil } ?? "" }
    [scroll, nav, notice, composer, latest, composer.skills].forEach(addSubview)
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    store.onChange = { [weak self] in self?.update() }
    talk?.onChange = { [weak self] in self?.update() }
    // What is said in Feishu is answered there.
    composer.isHidden = place?.thread?.isDesktop == false
    watcher = Watcher { [weak self] in self?.sessionChanged() }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }

  func close() { watcher?.stop(); store.stop(); talk?.stop(); NotificationCenter.default.removeObserver(self) }

  /// The text itself fades at the edges: there is no one colour behind it.
  private func soften() {
    guard let layer = scroll.layer, scroll.bounds.height > 40 else { return }
    let mask = layer.mask as? CAGradientLayer ?? CAGradientLayer()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    mask.frame = layer.bounds
    let share = Double(24 / scroll.bounds.height), down = layer.isGeometryFlipped || scroll.isFlipped
    mask.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)
    mask.locations = [0, share, 1 - share, 1].map { NSNumber(value: $0) }
    mask.startPoint = CGPoint(x: 0.5, y: down ? 1 : 0)
    mask.endPoint = CGPoint(x: 0.5, y: down ? 0 : 1)
    if layer.mask == nil { layer.mask = mask }
    CATransaction.commit()
  }

  // Only a conversation on screen listens for changes.
  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); listen() }
  override func viewDidHide() { super.viewDidHide(); listen() }
  override func viewDidUnhide() { super.viewDidUnhide(); listen() }
  private func listen() { if window != nil, !isHiddenOrHasHiddenAncestor { store.start(); talk?.start(); loadQueue() } else { store.stop(); talk?.stop() } }

  // MARK: Data

  private struct Offline: LocalizedError { var errorDescription: String? { L("The Prospero daemon is not running.", "Prospero 后台服务没有运行。") } }
  func client() throws -> DaemonClient { guard let client = app.store.client else { throw Offline() }; return client }

  private func sessionChanged() {
    guard let session = app.store.sessions[id] else { return }
    composer.busy = [.running, .waitingPermission, .waitingInput].contains(session.status)
    composer.archived = session.isArchived
    composer.starting = session.status == .starting
    composer.setModel(session.model.map { String($0.prefix(28)) })
    composer.setOptions(session.agent.chatApprovals ? Self.policy(session.approvalPolicy) : L("No tool prompts", "工具免审批"))
    if session.revision != revision { revision = session.revision; loadQueue() }
  }
  static func policy(_ name: String?) -> String {
    switch name { case "yolo": L("Auto", "自动"); case "standard": L("Tiered", "分级"); default: L("Strict", "严格") }
  }

  private var queueLoads = 0
  private func loadQueue() {
    guard window != nil, !isHiddenOrHasHiddenAncestor else { return }
    queueLoads += 1
    let load = queueLoads
    Task { if let items = try? await client().queue(id).items, load == queueLoads { composer.setQueue(items) } }
  }
  /// Out of the queue first: what has already left for the agent is not offered for a change.
  func editQueued(_ item: QueuedMessage) {
    Task {
      do { try await client().queue(id, item.id, guide: false); composer.takeBack(item.text) } catch { composer.report(error.localizedDescription) }
      loadQueue()
    }
  }
  func changeQueue(_ item: String, guide: Bool) {
    Task { do { try await client().queue(id, item, guide: guide) } catch { composer.report(error.localizedDescription) }; loadQueue() }
  }

  func resume() async throws { app.store.adopt(try await client().resume(id)) }

  func skills(_ query: String) async -> [SkillSuggestion] { (try? await client().skills(id, query)) ?? [] }

  var workspace: String { app.store.sessions[id]?.workspace ?? "" }
  func stop() { if let session = app.store.sessions[id] { app.interrupt(session) } }
  /// What the user asked last, as it was written.
  func lastPrompt() -> String? {
    for turn in store.turns.reversed() { if let asked = turn.users.last(where: { !$0.isChildReport }) { return store.text(asked) } }
    return nil
  }

  /// The files of the workspace are read once for a while; every letter typed looks among them.
  private var known: (paths: [String], at: Date)?, reading: Task<[String], Never>?
  func files(_ query: String) async -> [SkillSuggestion] {
    if known == nil || Date().timeIntervalSince(known!.at) > 20 {
      let task = reading ?? Task { [weak self, id] in
        guard let client = self?.app.store.client else { return [] }
        return (try? await ProjectAccess(client, session: id).files().paths) ?? []
      }
      reading = task
      let paths = await task.value
      reading = nil
      if !paths.isEmpty || known == nil { known = (paths, Date()) }
    }
    return FileTree.find(query, in: known?.paths ?? [], limit: 30).map { SkillSuggestion(value: $0, label: ProjectPath.name($0), detail: ProjectPath.parent($0)) }
  }

  private var commandList: [(name: String, detail: String, run: (ChatView) -> Void)] {
    let controller = { (chat: ChatView) in chat.window?.windowController as? WindowController }
    return [
      ("new", L("Start a new session", "新建会话"), { controller($0)?.newSession(nil) }),
      ("model", L("Choose the model", "选择模型"), { $0.composer.showModels() }),
      ("review", L("Review the changes", "审查改动"), { controller($0)?.showTool(.git) }),
      ("files", L("Show the files", "查看文件"), { controller($0)?.showTool(.files) }),
      ("terminal", L("Open a terminal here", "打开终端"), { controller($0)?.showTool(.terminal) }),
      ("child", L("Hand part of the work to a child session", "派发子会话"), { $0.startChild() }),
      ("stop", L("Stop this turn", "停止本轮"), { $0.stop() }),
      ("rename", L("Rename this session", "重命名会话"), { chat in if let session = chat.app.store.sessions[chat.id] { chat.app.rename(session, in: chat.window) } }),
      ("pin", L("Pin or unpin this session", "置顶或取消置顶"), { $0.app.togglePin(session: $0.id) }),
      ("archive", L("Archive this session", "归档会话"), { chat in if let session = chat.app.store.sessions[chat.id] { chat.app.setArchived(session, true) } }),
    ]
  }
  /// What the app itself can do from the message field. Anything else that begins with a slash goes to the agent.
  func commands(_ query: String) -> [SkillSuggestion] {
    let query = query.lowercased()
    return commandList.filter { query.isEmpty || $0.name.hasPrefix(query) }.map { SkillSuggestion(value: $0.name, detail: $0.detail) }
  }
  func run(command name: String) { commandList.first { $0.name == name }?.run(self) }

  func say(_ draft: Composer.Draft, steer: Bool) async throws {
    if let talk, try await talk.say(draft, after: store.turns.last?.id ?? "") { return jump() }
    try await client().say(id, draft.text, steer: steer, attachments: draft.pictures)
    loadQueue()
    jump()
  }

  /// Stops, goes on with or repeats a request.
  func control(_ verb: String, _ job: String) {
    Task { do { try await talk?.control(verb, job); composer.report(nil) } catch { composer.report(describe(error)) } }
  }
  func answered() { talk?.look() }
  private var voices: TurnView.Voices {
    guard let place = app.bots.of(id) else { return .init() }
    return .init(agent: place.bot.name, thread: place.thread?.title, speaker: place.bot.speaker)
  }

  func keepDraft() {
    let draft = composer.draft
    Self.drafts[id] = draft == .init() ? nil : draft
    var kept = app.preferences.values.drafts
    let now = Date().timeIntervalSince1970
    kept[id] = draft.text.isEmpty ? nil : .init(text: String(draft.text.prefix(Composer.longest)), at: now)
    kept = kept.filter { now - $1.at < 7 * 86_400 }
    while kept.count > 40, let oldest = kept.min(by: { $0.value.at < $1.value.at }) { kept[oldest.key] = nil }
    app.preferences.values.drafts = kept
  }

  /// The whole text of an entry, up to a size that can still be shown well.
  func body(of record: TimelineRecord) async throws -> String {
    var text = "", part: Int? = 0
    while let next = part, text.utf8.count < TimelineStore.longest {
      let page = try await client().text(id, record.id, part: next, generation: nil)
      text += page.text
      part = page.nextPart
    }
    return part == nil ? text : text + "\n…"
  }

  func openLink(_ link: String) {
    if let url = ChatLink.url(link) { NSWorkspace.shared.open(url) }
    else if let folder = app.store.sessions[id]?.workspace, let file = ChatLink.file(link, in: folder) {
      var directory: ObjCBool = false
      if FileManager.default.fileExists(atPath: file.path, isDirectory: &directory), directory.boolValue { NSWorkspace.shared.activateFileViewerSelecting([file]) }
      else { openFile(String(file.path.dropFirst(URL(fileURLWithPath: folder).resolvingSymlinksInPath().path.count + 1)), line: ChatLink.line(link)) }
    }
    else { composer.report(L("This link cannot be opened: ", "无法打开这个链接：") + link.prefix(200)) }
  }

  /// Beside the conversation, in the tools.
  func openFile(_ path: String, line: Int? = nil) { (window?.windowController as? WindowController)?.openFile(path, line: line) }

  // MARK: Choices

  private struct Models: Decodable {
    struct Model: Decodable { var id, label: String; var supportedEfforts: [String] }
    var models: [Model]
    var currentModel, currentEffort: String?
  }
  private struct Modes: Decodable { struct Mode: Decodable { var id, label: String }; var modes: [Mode]; var currentMode: String }
  private struct Ignored: Decodable {}

  private func change(_ path: String, _ body: [String: String]) {
    Task {
      do { let _: Ignored = try await client().post("/v1/agent-sessions/\(id)/\(path)", body); composer.report(nil) } catch { composer.report(error.localizedDescription) }
    }
  }
  private func pop(_ menu: NSMenu, _ view: NSView) { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4 - menu.size.height), in: view) }

  func chooseModel(from view: PillButton) {
    view.isEnabled = false
    Task {
      defer { view.isEnabled = true }
      do {
        if let session = app.store.sessions[id], session.accountId != nil {
          await app.providers.readSources()
          if app.providers.accounts?.contains(where: { $0.id == session.accountId }) != true { await app.providers.readAccounts() }
          if app.providers.accounts?.first(where: { $0.id == session.accountId })?.isSubscription == false, composer.busy {
            return composer.report(L("Another model can be chosen when this turn is over.", "本轮结束后才能更换模型。"))
          }
          if let menu = app.modelMenu(session, { [weak self] in self?.composer.report($0.map(describe)) }) { return pop(menu, view) }
        }
        let found: Models = try await client().get("/v1/agent-sessions/\(id)/models")
        let menu = NSMenu()
        // Antigravity lists one of these for every model that can plan.
        let planners = NSMenu(), isPlanner = { (id: String) in id.hasPrefix("gemini-pro-orchestrator") }
        for model in found.models {
          let planner = isPlanner(model.id)
          let item = ActionItem(planner ? model.label.replacing(/^Orchestrator\s*(·\s*)?/, with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ()")) : model.label) { [weak self] in self?.change("models", ["model": model.id]) }
          item.state = model.id == found.currentModel ? .on : .off
          if !model.supportedEfforts.isEmpty {
            // An item with a menu of its own cannot be clicked.
            let efforts = NSMenu()
            efforts.addItem(ActionItem(L("Default effort", "默认强度")) { [weak self] in self?.change("models", ["model": model.id]) })
            efforts.addItem(.separator())
            for effort in model.supportedEfforts {
              let choice = ActionItem(effort) { [weak self] in self?.change("models", ["model": model.id, "effort": effort]) }
              choice.state = model.id == found.currentModel && effort == found.currentEffort ? .on : .off
              efforts.addItem(choice)
            }
            item.submenu = efforts
          }
          if planner {
            if planners.items.isEmpty { let group = NSMenuItem(title: "Orchestrator", action: nil, keyEquivalent: ""); group.submenu = planners; menu.addItem(group) }
            planners.addItem(item)
          } else { menu.addItem(item) }
        }
        if let group = menu.items.first(where: { $0.submenu === planners }) { group.state = found.currentModel.map(isPlanner) == true ? .on : .off }
        if found.models.isEmpty { menu.addItem(ActionItem(L("No models to choose from", "没有可选的模型"), enabled: false) {}) }
        pop(menu, view)
      } catch { composer.report(error.localizedDescription) }
    }
  }
  /// Hands part of the work to a session of any agent.
  fileprivate func startChild() {
    guard let session = app.store.sessions[id], let controller = window?.windowController as? WindowController else { return }
    controller.newChild(of: session)
  }
  func open(_ session: String) { (window?.windowController as? WindowController)?.open(session) }
  func work(of helper: String) async throws -> String { try await client().work(of: helper, in: id) }

  func chooseOptions(from view: IconButton) {
    Task {
      let menu = NSMenu(), current = app.store.sessions[id]?.approvalPolicy ?? "strict"
      if app.store.sessions[id]?.agent.chatApprovals == false {
        menu.addItem(.sectionHeader(title: L("Antigravity runs tools without asking outside Plan mode.", "Antigravity 执行模式下直接调用工具。")))
      } else {
        menu.addItem(.sectionHeader(title: L("Approvals", "审批")))
        for policy in ["strict", "standard", "yolo"] {
          let item = ActionItem(Self.policy(policy)) { [weak self] in self?.change("approval-policy", ["policy": policy]) }
          item.state = policy == current ? .on : .off
          menu.addItem(item)
        }
      }
      if let modes: Modes = try? await client().get("/v1/agent-sessions/\(id)/modes"), !modes.modes.isEmpty {
        menu.addItem(.sectionHeader(title: L("Mode", "模式")))
        for mode in modes.modes {
          let item = ActionItem(mode.label) { [weak self] in self?.change("modes", ["mode": mode.id]) }
          item.state = mode.id == modes.currentMode ? .on : .off
          menu.addItem(item)
        }
      }
      menu.addItem(.separator())
      menu.addItem(ActionItem(L("Start a Child Session…", "派发子会话…"), icon: "bot") { [weak self] in self?.startChild() })
      pop(menu, view)
    }
  }

  // MARK: Turns

  private func update() {
    let workspace = app.store.sessions[id]?.workspace ?? "", old = Dictionary(uniqueKeysWithValues: turns.map { ($0.turn.id, $0.turn) })
    let voices = voices
    keepingPlace {
      var kept: Set<String> = []
      turns = Turn.merge(store.turns, talk?.turns ?? [], hasOlder: store.hasOlder).map { turn in
        let view = views[turn.id] ?? TurnView()
        views[turn.id] = view
        kept.insert(turn.id)
        if old[turn.id] != turn { view.show(turn, store, workspace: workspace, voices); heights[turn.id] = nil }
        return (turn, view)
      }
      for (id, view) in views where !kept.contains(id) { view.removeFromSuperview(); views[id] = nil; heights[id] = nil }
    }
    notice.stringValue = store.problem != nil ? L("Reconnecting to the conversation…", "正在重新连接会话…") : talk?.problem == true ? L("The latest requests could not be read. Trying again…", "无法读取最新的任务，正在重试…") : store.loaded && turns.isEmpty ? L("Say what you want to do.", "说说你想做什么。") : ""
    notice.isHidden = notice.stringValue.isEmpty
    needsLayout = true
    if store.loaded, !ready {
      ready = true
      onReady?()
      #if BENCH
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startBench() }
      #endif
    }
  }

  /// After something in a turn was opened or closed.
  func refresh(_ view: TurnView) {
    guard let turn = turns.first(where: { $0.view === view })?.turn else { return }
    follows = false
    keepingPlace { view.show(turn, store, workspace: app.store.sessions[id]?.workspace ?? "", voices); heights[turn.id] = nil }
  }
  func resized() { follows = false; keepingPlace { for item in turns where item.view.superview != nil { heights[item.turn.id] = nil } } }

  var column: (x: CGFloat, width: CGFloat) {
    let gutter = min(64, max(28, bounds.width * 0.05)), width = max(120, min(840, bounds.width - 2 * gutter)).rounded(.down)
    return (((bounds.width - width) / 2).rounded(.down), width)
  }
  private var bottom: CGFloat { max(0, list.frame.height - scroll.contentView.bounds.height) }

  /// Changes the turns so that what the user reads does not move.
  private func keepingPlace(_ change: () -> Void) {
    let y = scroll.contentView.bounds.minY
    var anchor: (turn: String, entry: NSUserInterfaceItemIdentifier?, offset: CGFloat)?
    if !follows, let index = tops.indices.last(where: { tops[$0] <= y }) ?? tops.indices.first {
      let item = turns[index], entry = item.view.entry(at: y - tops[index])
      anchor = (item.turn.id, entry?.identifier, y - tops[index] - (entry?.frame.minY ?? 0))
    }
    change()
    arrange(near: anchor?.turn)
    arranging = true
    if follows { scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom)) }
    else if let anchor, let index = turns.firstIndex(where: { $0.turn.id == anchor.turn }) {
      let entry = turns[index].view.entry(anchor.entry)
      // An entry that was folded away leaves its turn in view.
      let target = tops[index] + (entry.map { $0.frame.minY + anchor.offset } ?? min(anchor.offset, turns[index].view.frame.height - 40))
      scroll.contentView.scroll(to: NSPoint(x: 0, y: min(bottom, max(0, target))))
    }
    scroll.reflectScrolledClipView(scroll.contentView)
    arranging = false
    reveal()
  }

  /// Turns far from the screen keep their old height until there is time.
  private func arrange(near anchor: String?) {
    let (x, width) = column, height = scroll.contentView.bounds.height
    if width != arranged { arranged = width; turned = CACurrentMediaTime() }
    let center = anchor.flatMap { id in turns.firstIndex { $0.turn.id == id } } ?? turns.count - 1
    func measure(_ index: Int) -> CGFloat {
      let item = turns[index], height = item.view.fit(width)
      item.view.setFrameSize(NSSize(width: width, height: height))
      heights[item.turn.id] = (width, height)
      return height
    }
    // What the user reads begins at the anchor, or ends at the last turn. The rest can wait for the end of a resize.
    var room = anchor == nil ? height + 300 : 300
    for index in stride(from: center, through: 0, by: -1) where room > 0 { room -= measure(index) }
    room = height + 300
    for index in stride(from: center + 1, to: turns.count, by: 1) where room > 0 { room -= measure(index) }
    var y: CGFloat = 28
    tops = []
    var late = false
    for item in turns {
      let known = heights[item.turn.id]
      if known?.width != width { late = true }
      tops.append(y)
      item.view.setFrameOrigin(NSPoint(x: x, y: y))
      y += (known?.height ?? 200) + 40
    }
    list.setFrameSize(NSSize(width: bounds.width, height: max(scroll.contentView.bounds.height, turns.isEmpty ? 0 : y - 8 + under)))
    if late { refine() }
  }

  /// The width of the last arrangement, and since when.
  private var arranged: CGFloat = 0, turned = 0.0
  /// Something on screen still has the shape of another width.
  private var isStale: Bool {
    let clip = scroll.contentView.bounds, width = column.width
    return turns.contains { $0.view.frame.intersects(clip) && heights[$0.turn.id]?.width != width }
  }

  /// Measures the other turns a few milliseconds at a time, but not between the frames of a resize.
  private func refine() {
    guard !refining else { return }
    refining = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
      guard let self else { return }
      refining = false
      if CACurrentMediaTime() - turned < 0.12, !isStale { return refine() }
      #if BENCH
      refined += 1
      #endif
      let width = column.width, end = CACurrentMediaTime() + 0.006
      keepingPlace {
        for item in turns.reversed() where heights[item.turn.id]?.width != width {
          heights[item.turn.id] = (width, item.view.fit(width))
          item.view.setFrameSize(NSSize(width: width, height: heights[item.turn.id]!.height))
          if CACurrentMediaTime() > end { break }
        }
      }
    }
  }

  /// Only turns near the screen are in the window.
  private func reveal() {
    let clip = scroll.contentView.bounds.insetBy(dx: 0, dy: -800)
    var current = 0
    for (index, item) in turns.enumerated() {
      let near = item.view.frame.intersects(clip)
      if near, heights[item.turn.id]?.width != column.width { refine() }
      if near { if item.view.superview == nil { list.addSubview(item.view) } }
      else if item.view.superview != nil, (window?.firstResponder as? NSView)?.isDescendant(of: item.view) != true { item.view.removeFromSuperview() }
      if tops[index] <= clip.minY + 900 { current = index }
    }
    let away = bottom - scroll.contentView.bounds.minY > 48
    if latest.isHidden == away { latest.isHidden = !away }
    if nav.count != turns.count || nav.current != current { nav.count = turns.count; nav.current = current; nav.needsDisplay = true }
  }

  @objc private func scrolled() {
    guard !arranging else { return }
    follows = bottom - scroll.contentView.bounds.minY <= 48
    reveal()
    if scroll.contentView.bounds.minY < 600, store.hasOlder { store.loadOlder() }
  }

  func page(_ pages: CGFloat) {
    let clip = scroll.contentView.bounds, y = pages == -.infinity ? 0 : clip.minY + pages * (clip.height - under - 60)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: min(bottom, max(0, y))))
    scroll.reflectScrolledClipView(scroll.contentView)
  }
  /// To the question before or after the one on screen.
  func step(_ step: Int) {
    let y = scroll.contentView.bounds.minY + 16
    // Halfway down an answer, the question before is its own.
    guard let index = step < 0 ? tops.lastIndex(where: { $0 < y - 2 }) : tops.firstIndex(where: { $0 > y + 2 }) else { if step > 0 { jump() }; return }
    show(turn: index)
  }
  func jump() { follows = true; keepingPlace {} }
  private func show(turn index: Int) {
    guard tops.indices.contains(index) else { return }
    follows = false
    arranging = true
    scroll.contentView.scroll(to: NSPoint(x: 0, y: min(bottom, tops[index] - 16)))
    scroll.reflectScrolledClipView(scroll.contentView)
    arranging = false
    keepingPlace {}
  }

  #if BENCH
  private lazy var bench = ChatBench(self, scroll)
  /// How often turns were measured apart from a frame.
  var refined = 0
  func startBench() { bench.start() }
  #endif

  // MARK: Layout

  func composerResized() { needsLayout = true }
  private var laidOut = NSSize.zero, under: CGFloat = 0
  /// Text stops short of the rounded corners.
  private static let inset: CGFloat = 16

  override func layout() {
    super.layout()
    let (x, width) = column
    if composer.frame.width != width { composer.setFrameSize(NSSize(width: width, height: composer.frame.height)); composer.layoutSubtreeIfNeeded() }
    let height = composer.isHidden ? 0 : min(composer.wantedHeight, max(115, bounds.height - 60)), top = bounds.height - 16 - height
    composer.frame = NSRect(x: x, y: top, width: width, height: height)
    composer.needsLayout = true
    let list = min(composer.skills.wantedHeight, top - 8)
    composer.skills.frame = NSRect(x: x, y: top - 8 - list, width: width, height: list)
    let size = NSSize(width: bounds.width, height: max(0, top - 8 - Self.inset))
    if size != laidOut {
      laidOut = size
      // The conversation goes on beneath the field.
      under = height > 0 ? bounds.height - top + 8 : 0
      keepingPlace { scroll.frame = NSRect(x: 0, y: Self.inset, width: size.width, height: size.height + under) }
    }
    soften()
    nav.frame = NSRect(x: 4, y: 40, width: 24, height: max(0, size.height - 80))
    let wide = latest.wantedWidth
    latest.frame = NSRect(x: ((bounds.width - wide) / 2).rounded(), y: size.height - 40, width: wide, height: 28)
    notice.frame = turns.isEmpty ? NSRect(x: 20, y: size.height / 2 - 10, width: bounds.width - 40, height: 20) : NSRect(x: 20, y: 6, width: bounds.width - 40, height: 20)
  }

  /// A key pressed while text of the conversation has the focus.
  var canPaste: Bool { !composer.isHidden && composer.field.isEditable }
  func paste() { window?.makeFirstResponder(composer.field); composer.field.paste(nil) }
  func type(_ event: NSEvent) { if composer.isHidden { return }; window?.makeFirstResponder(composer.field); composer.field.keyDown(with: event) }

  // MARK: Find

  private var matches: [(view: ChatTextView, range: NSRange)] = [], match = 0
  private var marked: [ChatTextView] = []

  private var sought = "", seeking: Task<Void, Never>?
  func find(_ text: String) {
    seeking?.cancel()
    sought = text
    guard !text.isEmpty else { clearFind(); return report() }
    collect(text)
    match = max(0, matches.count - 1)
    if matches.isEmpty { seek() } else { showMatch() }
  }
  private func report() { onFind?(matches.count, matches.isEmpty ? nil : matches.count - 1 - match, store.hasOlder, seeking != nil) }
  /// Goes through the messages that are not loaded, until one has the words.
  private func seek() {
    guard store.hasOlder, !sought.isEmpty else { return report() }
    let known = matches.count, text = sought
    seeking = Task { [weak self] in
      var tries = 0
      while let self, !Task.isCancelled, store.hasOlder, tries < 5 {
        if await store.older() { tries = 0 } else { tries += 1; try? await Task.sleep(for: .milliseconds(100)) }
        if Task.isCancelled { return }
        collect(text)
        if matches.count > known { break }
      }
      guard let self, !Task.isCancelled else { return }
      seeking = nil
      match = max(0, matches.count - 1 - known)
      if matches.count > known { showMatch() } else { match = 0; report() }
    }
    report()
  }
  private func collect(_ text: String) {
    clearFind()
    for item in turns {
      for view in item.view.texts {
        let string = view.string as NSString
        var from = 0
        while from < string.length, matches.count < 5000 {
          let range = string.range(of: text, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: from, length: string.length - from))
          guard range.length > 0 else { break }
          matches.append((view, range))
          view.layoutManager?.addTemporaryAttribute(.backgroundColor, value: Theme.yellow.withAlphaComponent(0.35), forCharacterRange: range)
          if marked.last !== view { marked.append(view) }
          from = NSMaxRange(range)
        }
      }
    }
  }
  func findNext(_ step: Int) {
    guard seeking == nil else { return }
    if matches.isEmpty || match == 0 && step > 0 && store.hasOlder { return seek() }
    match = (match - step + matches.count) % matches.count
    showMatch()
  }
  func endFind() { seeking?.cancel(); seeking = nil; sought = ""; clearFind() }
  func clearFind() {
    for view in marked { view.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: (view.string as NSString).length)) }
    marked = []
    matches = []
  }
  private func showMatch() {
    guard matches.indices.contains(match) else { return report() }
    let (view, range) = matches[match]
    guard let turn = turns.first(where: { view.isDescendant(of: $0.view) }), let layout = view.layoutManager, let container = view.textContainer, NSMaxRange(range) <= (view.string as NSString).length else { return find("") }
    if turn.view.superview == nil { list.addSubview(turn.view) }
    let rect = view.convert(layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container), to: list)
    follows = false
    scroll.contentView.scroll(to: NSPoint(x: 0, y: min(bottom, max(0, rect.midY - scroll.contentView.bounds.height / 2))))
    scroll.reflectScrolledClipView(scroll.contentView)
    view.showFindIndicator(for: range)
    report()
  }
}
