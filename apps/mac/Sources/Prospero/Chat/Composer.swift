import AppKit
import ProsperoKit
import UniformTypeIdentifiers

/// Whose message field it is: a conversation, or the page where one begins.
@MainActor protocol ComposerOwner: AnyObject {
  var workspace: String { get }
  func say(_ draft: Composer.Draft, steer: Bool) async throws
  func chooseModel(from view: PillButton)
  func chooseOptions(from view: IconButton)
  func files(_ query: String) async -> [SkillSuggestion]
  func skills(_ query: String) async -> [SkillSuggestion]
  func composerResized()
  // What only one of them has.
  func chooseAgent(from view: IconButton)
  func commands(_ query: String) -> [SkillSuggestion]
  func run(command: String)
  func lastPrompt() -> String?
  func stop()
  func resume() async throws
  func keepDraft()
  func changeQueue(_ item: String, guide: Bool)
  func editQueued(_ item: QueuedMessage)
  func page(_ pages: CGFloat)
  func jump()
  func focused()
  /// Escape in the field. False when it means nothing here.
  func cancel() -> Bool
  /// Return in the empty field. False when it means nothing here.
  func confirm() -> Bool
}
extension ComposerOwner {
  func chooseAgent(from view: IconButton) {}
  func commands(_ query: String) -> [SkillSuggestion] { [] }
  func run(command: String) {}
  func lastPrompt() -> String? { nil }
  func stop() {}
  func resume() async throws {}
  func keepDraft() {}
  func changeQueue(_ item: String, guide: Bool) {}
  func editQueued(_ item: QueuedMessage) {}
  func page(_ pages: CGFloat) {}
  func jump() {}
  func focused() {}
  func cancel() -> Bool { false }
  func confirm() -> Bool { false }
}

/// The files of a workspace are read once for a while; every letter typed looks among them.
@MainActor final class FileLookup {
  private var known: (place: String, paths: [String], at: Date)?, reading: (place: String, task: Task<[String], Never>)?
  /// `place` names the workspace: another one is read anew.
  func find(_ query: String, in place: String, _ access: @escaping @MainActor () -> ProjectAccess?) async -> [SkillSuggestion] {
    if known?.place != place || Date().timeIntervalSince(known!.at) > 20 {
      let task = reading?.place == place ? reading!.task : Task { (try? await access()?.files().paths) ?? [] }
      reading = (place, task)
      let paths = await task.value
      if reading?.place == place { reading = nil }
      if !paths.isEmpty || known?.place != place { known = (place, paths, Date()) }
    }
    return FileTree.find(query, in: known?.place == place ? known!.paths : [], limit: 30).map { SkillSuggestion(value: $0, label: ProjectPath.name($0), detail: ProjectPath.parent($0)) }
  }
}

/// The message field with its pictures and choices.
final class Composer: NSView {
  /// What was written and not sent.
  struct Draft: Equatable { var text = ""; var pictures: [ChatAttachment] = [] }
  static let longest = 20_000, mostPictures = 6, pictureBytes = 5 << 20, allPictureBytes = 10 << 20

  private let glass = Theme.glass ? Glass(radius: 22) : nil
  private let box = Raised(Theme.composer, line: Theme.glass ? nil : Theme.edge, radius: 22)
  private let scroll = NSScrollView(), hint = NSTextField(labelWithString: ""), note = NSTextField(labelWithString: "")
  let field = Field()
  private var pictures: [ChatAttachment] = [], chips: [IconButton] = [], rows: [(item: QueuedMessage, view: QueueRow)] = []
  private lazy var agent: IconButton = IconButton(nil, "Agent", size: 15, font: .ui(ofSize: 13)) { [weak self] in self?.owner?.chooseAgent(from: self!.agent) }
  private lazy var model: PillButton = PillButton(L("Model", "模型"), .quiet, radius: 7) { [weak self] in self?.owner?.chooseModel(from: self!.model) }
  private lazy var options: IconButton = IconButton("shield-check", L("Options", "选项"), size: 14, font: .ui(ofSize: 13)) { [weak self] in self?.owner?.chooseOptions(from: self!.options) }
  private lazy var queue = PillButton(L("Queue", "排队"), .quiet, radius: 7) { [weak self] in self?.steers = false }
  private lazy var steer = PillButton(L("Steer", "引导"), .quiet, radius: 7) { [weak self] in self?.steers = true }
  private lazy var attach = IconButton("plus", L("Add pictures or files", "添加图片或文件"), size: 17, radius: 8) { [weak self] in self?.chooseFiles() }
  private lazy var send: SendButton = SendButton { [weak self] in if let self { if send.stops { owner?.stop() } else { submit() } } }
  private lazy var resume = PillButton(L("Resume", "恢复"), .primary) { [weak self] in self?.submit() }
  weak var owner: (any ComposerOwner)?
  /// What the empty field says.
  var prompt = L("Message — @ a file, $ a skill, / a command", "发送消息；@ 引用文件，$ 加载 Skill，/ 执行命令") { didSet { name() } }
  /// Nothing is written: the button starts what is named here.
  var opens: String? { didSet { if opens != oldValue {
    let held = window?.firstResponder === field || window?.firstResponder === self
    name(); refresh()
    if held { focus() }
  } } }
  /// Something else than the message is missing.
  var ready = true { didSet { if ready != oldValue { refresh() } } }
  /// What is written stays in sight until it is sent: the page is left only then.
  var keeps = false
  /// Files, skills and commands to choose from; shown by the owner above this view.
  private(set) lazy var skills = SkillList { [weak self] in self?.insert($0) }
  private var steers = false { didSet { queue.chosen = !steers; steer.chosen = steers } }
  var busy = false { didSet { if busy != oldValue { steers = false; refresh() } } }
  /// An archived conversation can be read; to go on, it is resumed first.
  var archived = false { didSet { if archived != oldValue {
    name()
    refresh()
  } } }
  private func name() {
    field.isEditable = !archived && opens == nil && !(keeps && sending)
    hint.stringValue = archived ? L("This conversation is archived.", "这个会话已归档。") : opens ?? prompt
  }
  /// The agent cannot be told anything yet.
  var starting = false { didSet { if starting != oldValue { refresh() } } }
  private var sending = false { didSet { if keeps { name() }; refresh() } }

  /// Floats a little above the conversation.
  private final class Raised: Surface {
    private var dark: Bool?
    override func updateLayer() {
      super.updateLayer()
      // Glass casts its own; one of ours would be seen through it.
      if Theme.glass { return }
      layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
      let dark = effectiveAppearance.isDark
      guard dark != self.dark else { return }
      self.dark = dark
      // AppKit owns the layer's shadow and resets it from this property.
      let cast = NSShadow()
      cast.shadowColor = dark ? NSColor.black.withAlphaComponent(0.36) : NSColor(srgbRed: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: 0.09)
      cast.shadowBlurRadius = dark ? 18 : 14
      cast.shadowOffset = NSSize(width: 0, height: dark ? 14 : 10)
      shadow = cast
    }
    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); needsDisplay = true }
  }

  /// Sends what is written. While the agent works and nothing is written, it stops the agent.
  private final class SendButton: NSButton {
    private let run: () -> Void
    var stops = false { didSet { if stops != oldValue { name() } } }
    init(_ run: @escaping () -> Void) {
      self.run = run
      super.init(frame: .zero)
      title = ""
      isBordered = false
      refusesFirstResponder = true
      target = self
      action = #selector(fire)
      name()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    private func name() {
      let words = stops ? L("Stop this turn", "停止本轮") : L("Send", "发送")
      toolTip = words
      setAccessibilityLabel(words)
      needsDisplay = true
    }
    override func accessibilityPerformPress() -> Bool { guard isEnabled else { return false }; DispatchQueue.main.async { self.performClick(nil) }; return true }
    @objc private func fire() { run() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func draw(_ rect: NSRect) {
      NSGraphicsContext.current?.cgContext.setAlpha(isEnabled ? isHighlighted ? 0.8 : 1 : 0.35)
      (stops ? Theme.text : Theme.accent).setFill()
      NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)).fill()
      let size: CGFloat = stops ? 12 : 17
      Icon.image(stops ? "square" : "arrow-up", size).drawTemplate(in: NSRect(x: ((bounds.width - size) / 2).rounded(), y: ((bounds.height - size) / 2).rounded(), width: size, height: size), stops ? Theme.canvas : Theme.onAccent, 1)
    }
  }

  final class Field: NSTextView {
    weak var composer: Composer?
    override func keyDown(with event: NSEvent) {
      if !hasMarkedText(), composer?.skills.take(event) == true { return }
      // In an empty field the arrow brings back what was last asked.
      let plain = !hasMarkedText() && event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty
      if event.keyCode == 126, string.isEmpty, plain, composer?.recall() == true { return }
      // With nothing written, Return and Escape answer what waits for an answer.
      if event.keyCode == 53, plain, composer?.owner?.cancel() == true { return }
      if [36, 76].contains(event.keyCode), plain, composer?.empty == true, composer?.owner?.confirm() == true { return }
      // While an input method is composing, Return belongs to it.
      if [36, 76].contains(event.keyCode), !hasMarkedText(), event.modifierFlags.intersection([.shift, .option]).isEmpty { composer?.submit(); return }
      super.keyDown(with: event)
    }
    // The page keys move the conversation; the field is rarely longer than a page.
    override func scrollPageUp(_ sender: Any?) { composer?.owner?.page(-1) }
    override func scrollPageDown(_ sender: Any?) { composer?.owner?.page(1) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { composer?.owner?.page(-.infinity) }
    override func scrollToEndOfDocument(_ sender: Any?) { composer?.owner?.jump() }
    /// A text view would refuse a picture: it takes only what it can show itself.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
      item.action == #selector(paste(_:)) ? isEditable && NSPasteboard.shared.types?.isEmpty == false : super.validateUserInterfaceItem(item)
    }
    override func paste(_ sender: Any?) {
      let board = NSPasteboard.shared
      if composer?.take(from: board) == true { return }
      if let text = board.string(forType: .string) { insertText(text, replacementRange: selectedRange()) }
    }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool { composer?.take(from: info.draggingPasteboard) == true || super.performDragOperation(info) }
    override func becomeFirstResponder() -> Bool { composer?.owner?.focused(); return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { composer?.skills.show([]); return super.resignFirstResponder() }
    override func didChangeText() { super.didChangeText(); composer?.edited() }
  }

  private final class QueueRow: NSView {
    private let text: NSTextField, guide: IconButton, remove: IconButton, edit: IconButton
    /// `nil` takes the message back into the field to be changed.
    init(_ item: QueuedMessage, _ act: @escaping (Bool?) -> Void) {
      text = NSTextField(labelWithString: item.text.isEmpty ? L("Picture", "图片") : item.text.replacingOccurrences(of: "\n", with: " "))
      guide = IconButton(nil, L("Send now to steer the agent", "现在引导"), title: L("Steer Now", "现在引导")) { act(true) }
      remove = IconButton("x", L("Remove from the queue", "移出排队"), size: 13) { act(false) }
      edit = IconButton("pencil", L("Take back to edit", "取回修改"), size: 13) { act(nil) }
      // Its pictures cannot come back with it, and a report of the daemon is not the user's to change.
      edit.isHidden = item.internal == true || (item.attachmentCount ?? 0) > 0 || item.text.isEmpty
      super.init(frame: .zero)
      text.font = .ui(ofSize: 13)
      text.textColor = Theme.muted
      text.lineBreakMode = .byTruncatingTail
      guide.isHidden = item.internal == true
      [text, guide, edit, remove].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      remove.frame = NSRect(x: bounds.width - 32, y: 2, width: 26, height: 24)
      edit.frame = NSRect(x: remove.frame.minX - 28, y: 2, width: 26, height: 24)
      let right = edit.isHidden ? remove.frame.minX : edit.frame.minX
      guide.frame = NSRect(x: right - 4 - guide.wantedWidth, y: 2, width: guide.wantedWidth, height: 24)
      text.frame = NSRect(x: 14, y: 6, width: max(0, (guide.isHidden ? right : guide.frame.minX) - 20), height: 17)
    }
  }

  init(_ draft: Draft) {
    super.init(frame: .zero)
    if let glass { addSubview(glass) }
    addSubview(box)
    field.composer = self
    field.font = .ui(ofSize: 16)
    field.textColor = Theme.text
    field.insertionPointColor = Theme.text
    field.drawsBackground = false
    field.isRichText = false
    field.importsGraphics = false
    field.allowsUndo = true
    field.isAutomaticQuoteSubstitutionEnabled = false
    field.isAutomaticDashSubstitutionEnabled = false
    field.isAutomaticTextReplacementEnabled = false
    field.isVerticallyResizable = true
    field.autoresizingMask = .width
    field.textContainerInset = NSSize(width: 12, height: 11)
    field.setAccessibilityLabel(L("Message", "消息"))
    field.registerForDraggedTypes([.fileURL, .png, .tiff])
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.automaticallyAdjustsContentInsets = false
    scroll.documentView = field
    hint.stringValue = prompt
    hint.font = .ui(ofSize: 16)
    hint.textColor = Theme.muted
    note.font = .ui(ofSize: 13)
    note.textColor = Theme.red
    note.lineBreakMode = .byTruncatingTail
    note.isHidden = true
    model.font = .ui(ofSize: 13)
    queue.font = .ui(ofSize: 13)
    steer.font = .ui(ofSize: 13)
    queue.chosen = true
    model.opens = true
    options.opens = true
    agent.opens = true
    agent.isHidden = true
    addSubview(note)
    resume.isHidden = true
    for view in [scroll, hint, agent, model, options, queue, steer, attach, send, resume] as [NSView] { box.addSubview(view) }
    field.string = draft.text
    pictures = draft.pictures
    refresh()
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }

  var draft: Draft { Draft(text: field.string, pictures: pictures) }
  func setModel(_ name: String?) { model.title = name ?? L("Model", "模型"); needsLayout = true }
  func setOptions(_ name: String) { options.label = name; needsLayout = true }
  /// The page where a session begins chooses who works; `nil` for each of them leaves it out.
  func setChoices(agent name: String?, icon: NSImage?, model title: String?, options policy: String?) {
    agent.label = name ?? ""; agent.icon = icon; agent.isHidden = name == nil
    model.title = title ?? ""; shows.model = title != nil
    options.label = policy ?? ""; shows.options = policy != nil
    needsLayout = true
  }
  private var shows = (model: true, options: true)
  func report(_ problem: String?, mild: Bool = false) {
    note.stringValue = problem ?? ""; note.textColor = mild ? Theme.yellow : Theme.red; note.toolTip = problem; note.isHidden = problem == nil; owner?.composerResized()
  }

  /// Lines from somewhere else, after what is already typed; what is said about them comes next.
  func quote(_ text: String) {
    let typed = field.string
    field.string = typed.isEmpty || typed.hasSuffix("\n") ? typed + text : typed + "\n" + text
    field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
    window?.makeFirstResponder(field)
    edited()
  }

  /// A message taken back from the queue, before what is already typed.
  func takeBack(_ text: String) {
    let typed = field.string.trimmingCharacters(in: .whitespacesAndNewlines)
    field.string = typed.isEmpty ? text : text + "\n\n" + typed
    field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
    window?.makeFirstResponder(field)
    edited()
  }

  func setQueue(_ items: [QueuedMessage]) {
    guard items != rows.map(\.item) else { return }
    rows.forEach { $0.view.removeFromSuperview() }
    rows = items.map { item in
      let view = QueueRow(item) { [weak self] guide in
        if let guide { self?.owner?.changeQueue(item.id, guide: guide) } else { self?.owner?.editQueued(item) }
      }
      box.addSubview(view)
      return (item, view)
    }
    owner?.composerResized()
  }

  private func edited() { suggest(); refresh(); owner?.composerResized(); owner?.keepDraft() }

  /// The last thing that was asked, to be asked again or changed. False when there is none.
  func recall() -> Bool {
    guard !archived, let text = owner?.lastPrompt(), !text.isEmpty else { return false }
    field.string = String(text.prefix(Self.longest))
    field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
    edited()
    return true
  }

  // MARK: Files, skills and commands

  private var lookup: Task<Void, Never>?
  /// `@` or `$` with what follows it up to the insertion point, or a `/` that begins the message.
  private var mention: (range: NSRange, mark: String)? {
    let caret = field.selectedRange(), text = field.string as NSString
    guard caret.length == 0, !field.hasMarkedText(), caret.location <= text.length else { return nil }
    let before = NSRange(location: 0, length: caret.location)
    var found = text.range(of: #"(?<!\S)[$@]\S*$"#, options: .regularExpression, range: before)
    if found.location == NSNotFound { found = text.range(of: #"^/[A-Za-z-]*$"#, options: .regularExpression, range: before) }
    return found.location == NSNotFound || found.length > 200 ? nil : (found, text.substring(with: NSRange(location: found.location, length: 1)))
  }
  private func suggest() {
    lookup?.cancel()
    guard let mention, !archived else { return skills.show([]) }
    let query = String((field.string as NSString).substring(with: mention.range).dropFirst()), mark = mention.mark
    lookup = Task { [weak self] in
      // The commands are here already; files and skills are asked for.
      if mark != "/" { try? await Task.sleep(for: .milliseconds(120)) }
      guard !Task.isCancelled, let owner = self?.owner else { return }
      let found = mark == "/" ? owner.commands(query) : mark == "@" ? await owner.files(query) : await owner.skills(query)
      guard !Task.isCancelled, let self, self.window?.firstResponder === self.field else { return }
      self.skills.show(found, mark: mark)
    }
  }
  private func insert(_ item: SkillSuggestion) {
    guard let mention else { return skills.show([]) }
    lookup?.cancel()
    skills.show([])
    window?.makeFirstResponder(field)
    if mention.mark == "/" {
      field.insertText("", replacementRange: mention.range)
      owner?.run(command: item.value)
    } else { field.insertText(mention.mark == "@" ? Self.word(for: item.value) + " " : "$\(item.value) ", replacementRange: mention.range) }
  }
  /// How a file is named in a message.
  private static func word(for path: String) -> String { path.contains { $0.isWhitespace } ? "`\(path)`" : "@" + path }

  /// Opens the choice of models, as the command does.
  func showModels() { if model.isEnabled { owner?.chooseModel(from: model) } }

  var empty: Bool { pictures.isEmpty && !field.string.contains { !$0.isWhitespace } }
  private func refresh() {
    hint.isHidden = !field.string.isEmpty && opens == nil
    scroll.isHidden = opens != nil
    [options, attach].forEach { $0.isEnabled = !archived }
    attach.isHidden = opens != nil
    model.isEnabled = !archived && !starting
    send.stops = busy && empty && !archived
    send.isEnabled = !sending && (send.stops || ready && (!empty || opens != nil))
    send.isHidden = archived
    resume.isHidden = !archived
    resume.isEnabled = !sending
    if chips.map(\.label) != pictures.map({ $0.name ?? "" }) {
      chips.forEach { $0.removeFromSuperview() }
      chips = pictures.enumerated().map { index, picture in
        let chip = IconButton("image", L("Remove \(picture.name ?? "")", "移除 \(picture.name ?? "")"), title: picture.name ?? "", font: .ui(ofSize: 13), tint: Theme.text) { [weak self] in
          self?.pictures.remove(at: index); self?.edited()
        }
        box.addSubview(chip)
        return chip
      }
    }
    needsLayout = true
  }

  // MARK: Pictures and files

  private func chooseFiles() {
    guard let window else { return }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = true
    if let folder = owner?.workspace, !folder.isEmpty { panel.directoryURL = URL(fileURLWithPath: folder) }
    panel.beginSheetModal(for: window) { [weak self] answer in if answer == .OK { panel.urls.forEach { self?.add(file: $0) } } }
  }
  /// True when the pasteboard had pictures or files.
  func take(from board: NSPasteboard) -> Bool {
    let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    if !files.isEmpty { files.forEach(add(file:)); return true }
    guard board.string(forType: .string) == nil else { return false }
    if let png = board.data(forType: .png) { add(png, "image/png", L("Pasted picture.png", "粘贴的图片.png")); return true }
    if let tiff = board.data(forType: .tiff), let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) { add(png, "image/png", L("Pasted picture.png", "粘贴的图片.png")); return true }
    return false
  }
  /// A picture goes along with the message. Any other file is named in it: the agent reads it where it is.
  private func add(file: URL) {
    let types: [(UTType, String)] = [(.png, "image/png"), (.jpeg, "image/jpeg"), (.gif, "image/gif"), (.webP, "image/webp")]
    guard let type = UTType(filenameExtension: file.pathExtension), let mime = types.first(where: { type.conforms(to: $0.0) })?.1 else { return name(file) }
    guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.pictureBytes, let data = try? Data(contentsOf: file) else {
      return report(L("A picture can have 5 MB at most.", "每张图片最大 5 MB。"))
    }
    add(data, mime, String(file.lastPathComponent.prefix(200)))
  }
  private func name(_ file: URL) {
    var path = file.resolvingSymlinksInPath().path
    if let folder = owner?.workspace, !folder.isEmpty {
      let root = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
      if path.hasPrefix(root + "/") { path = String(path.dropFirst(root.count + 1)) }
    }
    let caret = field.selectedRange(), text = field.string as NSString
    let joined = caret.location > 0 && caret.location <= text.length && !text.substring(with: NSRange(location: caret.location - 1, length: 1)).contains { $0.isWhitespace }
    field.insertText((joined ? " " : "") + Self.word(for: path) + " ", replacementRange: caret)
    report(nil)
    window?.makeFirstResponder(field)
  }
  private func add(_ data: Data, _ mime: String, _ name: String) {
    guard pictures.count < Self.mostPictures else { return report(L("At most 6 pictures at a time.", "一次最多 6 张图片。")) }
    let total = pictures.reduce(0) { $0 + $1.dataB64.utf8.count * 3 / 4 } + data.count
    guard data.count <= Self.pictureBytes, total <= Self.allPictureBytes else { return report(L("5 MB per picture and 10 MB together at most.", "每张图片最大 5 MB，合计最大 10 MB。")) }
    pictures.append(ChatAttachment(mimeType: mime, data: data, name: name))
    report(nil)
    edited()
  }

  // MARK: Sending

  func submit() {
    if archived {
      guard !sending, let owner else { return }
      sending = true
      report(nil)
      Task {
        do { try await owner.resume() } catch { report(error.localizedDescription) }
        sending = false
      }
      return
    }
    // What is written stays for when there is a field again.
    let sent = opens == nil ? draft : Draft()
    guard !sending, ready, !empty || opens != nil, let owner else { return }
    guard sent.text.count <= Self.longest else { return report(L("A message can have 20,000 characters at most.", "一条消息最多 20,000 个字符。")) }
    sending = true
    report(nil)
    let written = opens == nil
    if written, !keeps { field.string = ""; pictures = []; edited() }
    let steer = busy && steers
    if !sent.pictures.isEmpty { note.stringValue = L("Sending \(sent.pictures.count) pictures…", "正在发送 \(sent.pictures.count) 张图片…"); note.textColor = Theme.muted; note.isHidden = false; owner.composerResized() }
    Task {
      do {
        try await owner.say(sent, steer: steer)
        if !sent.pictures.isEmpty { report(nil) }
        if written, keeps { field.string = ""; pictures = []; edited() }
      } catch {
        // What was typed meanwhile stays, after the message that failed.
        if written, !keeps {
          let typed = field.string
          field.string = typed.isEmpty ? sent.text : sent.text + "\n\n" + typed
          pictures = Array((sent.pictures + pictures).prefix(Self.mostPictures))
          edited()
        }
        report(error.localizedDescription)
      }
      sending = false
    }
  }

  // MARK: Layout

  private var textHeight: CGFloat {
    guard let layout = field.layoutManager, let container = field.textContainer else { return 64 }
    layout.ensureLayout(for: container)
    return min(220, max(64, ceil(layout.usedRect(for: container).height) + 22))
  }
  private var extra: CGFloat { CGFloat(rows.count) * 28 + (rows.isEmpty ? 0 : 6) + (chips.isEmpty ? 0 : 32) }
  /// At the current width.
  var wantedHeight: CGFloat { (note.isHidden ? 0 : 24) + extra + textHeight + 46 }

  override func layout() {
    super.layout()
    let width = bounds.width, text = textHeight
    var y: CGFloat = 0
    if !note.isHidden { note.frame = NSRect(x: 8, y: 0, width: width - 16, height: 18); y = 24 }
    box.frame = NSRect(x: 0, y: y, width: width, height: bounds.height - y)
    glass?.frame = box.frame
    y = 0
    if !rows.isEmpty { y = 6; for row in rows { row.view.frame = NSRect(x: 0, y: y, width: width, height: 28); y += 28 } }
    if !chips.isEmpty {
      var x: CGFloat = 10
      for chip in chips { let wide = min(180, chip.wantedWidth); chip.frame = NSRect(x: x, y: y + 6, width: wide, height: 26); x += wide + 4 }
      y += 32
    }
    scroll.frame = NSRect(x: 1, y: y, width: width - 2, height: text)
    hint.frame = NSRect(x: 16, y: y + 10, width: width - 34, height: 22)
    y += text
    attach.frame = NSRect(x: 9, y: y + 5, width: 30, height: 30)
    var x: CGFloat = attach.isHidden ? 10 : 43
    for (view, wide, shown) in [(agent as NSView, agent.wantedWidth, !agent.isHidden), (model, model.wantedWidth, shows.model), (options, options.wantedWidth, shows.options), (queue, queue.wantedWidth, busy), (steer, steer.wantedWidth, busy)] {
      view.isHidden = !shown
      if shown { view.frame = NSRect(x: x, y: y + 6, width: wide, height: 28); x += wide + 6 }
    }
    send.frame = NSRect(x: width - 42, y: y + 4, width: 32, height: 32)
    let wide = resume.wantedWidth
    resume.frame = NSRect(x: width - wide - 12, y: y + 5, width: wide, height: 30)
  }
  override func mouseDown(with event: NSEvent) { focus() }

  /// Takes the keyboard: the field, or the whole of it when there is nothing to write.
  func focus() { window?.makeFirstResponder(opens == nil ? field : self) }
  override var acceptsFirstResponder: Bool { opens != nil }
  override func keyDown(with event: NSEvent) {
    let plain = event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty
    if [36, 76].contains(event.keyCode), plain { return submit() }
    if event.keyCode == 53, plain, owner?.cancel() == true { return }
    super.keyDown(with: event)
  }
}
