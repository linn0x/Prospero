import AppKit
import ProsperoKit
import SwiftUI

/// A page of SwiftUI among the tabs, that may show a conversation.
class PagePane: Pane {
  private let host = NSHostingView(rootView: AnyView(EmptyView()))
  private var reader: Task<Void, Never>?
  private weak var talk: SessionPane?
  private let onFocus: () -> Void

  /// `read` runs every two seconds while the pane can be seen, and until it
  /// first says that it has something.
  init(_ id: String, onFocus: @escaping () -> Void, read: @escaping @MainActor () async -> Bool, _ page: (@escaping (SessionPane) -> Void) -> some View) {
    self.onFocus = onFocus
    super.init(id)
    ready = true
    layer?.backgroundColor = nil
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.rootView = AnyView(page { [weak self] in self?.talk = $0 })
    addSubview(host, positioned: .below, relativeTo: subviews.first)
    reader = Task { [weak self] in
      var has = false
      while !Task.isCancelled {
        guard let self else { return }
        if !isHidden, window?.occlusionState.contains(.visible) == true || !has { has = await read() || has }
        try? await Task.sleep(for: .seconds(2))
      }
    }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override func layout() { super.layout(); host.frame = bounds }
  /// Below the head, whose right end the window's buttons may cover.
  override var findTop: CGFloat { 48 }
  override func close() { reader?.cancel(); super.close() }

  /// Not the terminal of the tab before, which would go on taking what is typed.
  override var focusTarget: NSView? { talk?.window == nil ? self : talk?.focusTarget ?? self }
  override var acceptsFirstResponder: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    if hit != nil, NSApp.currentEvent?.type == .leftMouseDown { onFocus() }
    return hit
  }
  override func find(_ text: String) { talk?.find(text) }
  override func findNext(_ step: Int) { talk?.findNext(step) }
  override func findEnded() { talk?.findEnded() }
}

final class SwarmPane: PagePane {
  private let room: SwarmRoom
  init(_ room: SwarmRoom, model: WindowModel, onFocus: @escaping () -> Void) {
    self.room = room
    super.init(SwarmSummary.pane(room.id), onFocus: onFocus, read: { await room.read(); return room.detail != nil }) { SwarmView(room: room, model: model, talk: $0) }
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override func keyDown(with event: NSEvent) {
    if room.picture != nil, event.keyCode == 53 { room.picture = nil } else { super.keyDown(with: event) }
  }
}

/// The conversation of a member, as it looks in a tab of its own.
struct MemberTalk: NSViewRepresentable {
  let session: Session
  let model: WindowModel
  let shown: (SessionPane) -> Void
  func makeNSView(context: Context) -> SessionPane {
    let pane = SessionPane(session, app: model.app) {}
    shown(pane)
    DispatchQueue.main.async { [weak pane] in pane?.terminal?.open(); if let pane, let target = pane.focusTarget, pane.window?.firstResponder is PagePane { pane.window?.makeFirstResponder(target) } }
    return pane
  }
  func updateNSView(_ pane: SessionPane, context: Context) {}
  static func dismantleNSView(_ pane: SessionPane, coordinator: ()) { pane.close() }
}

/// Markdown in the middle of SwiftUI, with the looks of a conversation.
struct PostText: NSViewRepresentable {
  let text: String
  let folder: String
  /// For links that lead somewhere in the page.
  var follow: (String) -> Bool = { _ in false }
  final class Frame: NSView, LinkOpener {
    let list = BlockList(.trace)
    var folder = "", text = "", follow: (String) -> Bool = { _ in false }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) { super.init(frame: frame); addSubview(list) }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func layout() { super.layout(); list.frame = NSRect(x: 0, y: 0, width: bounds.width, height: list.fit(bounds.width)) }
    func openLink(_ link: String) {
      if follow(link) { return }
      if let url = ChatLink.url(link) { NSWorkspace.shared.open(url) }
      else if let file = ChatLink.file(link, in: folder) {
        (window?.windowController as? WindowController)?.openFile(String(file.path.dropFirst(URL(fileURLWithPath: folder).resolvingSymlinksInPath().path.count + 1)), line: ChatLink.line(link))
      }
    }
  }
  func makeNSView(context: Context) -> Frame { Frame(frame: .zero) }
  func updateNSView(_ view: Frame, context: Context) {
    view.folder = folder
    view.follow = follow
    guard view.text != text else { return }
    view.text = text
    view.list.show(Markdown(text).blocks)
    view.list.changed()
    view.needsLayout = true
  }
  func sizeThatFits(_ size: ProposedViewSize, nsView: Frame, context: Context) -> CGSize? {
    guard let width = size.width, width.isFinite, width > 0 else { return nil }
    return CGSize(width: width, height: nsView.list.fit(width))
  }
}

/// Text for the board. Return sends it, "@" offers names.
struct PostField: NSViewRepresentable {
  @Binding var text: String
  let name, prompt: String
  /// The name being typed after "@", or nil.
  let mention: (String?) -> Void
  /// Whether a key was for the names: 1 and -1 move, 0 takes one, nil closes.
  let move: (Int?) -> Bool
  let send: () -> Void
  /// Set by the list of names; put in place of what was typed.
  @Binding var insert: String?

  final class Input: NSTextView {
    var owner: PostField?
    override func keyDown(with event: NSEvent) {
      if !hasMarkedText(), let owner, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
        let step: Int?? = switch event.keyCode { case 125: 1; case 126: -1; case 36, 76, 48: 0; case 53: .some(nil); default: .none }
        if let step, owner.move(step) { return }
        if [36, 76].contains(event.keyCode) { owner.send(); return }
      }
      super.keyDown(with: event)
    }
    override func didChangeText() { super.didChangeText(); owner?.text = string; look() }
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) { super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting); if !stillSelecting { look() } }
    private var before: String { let caret = selectedRange(); return caret.length > 0 || hasMarkedText() ? "" : (string as NSString).substring(to: min(caret.location, (string as NSString).length)) }
    private var said: String?
    private func look() {
      let now = SwarmText.mention(in: before)
      guard now != said else { return }
      said = now
      DispatchQueue.main.async { [weak self] in self?.owner?.mention(now) }
    }
    func complete(with name: String) {
      if name == "@" { let text = before; return insertText((text.isEmpty || text.last?.isWhitespace == true ? "" : " ") + "@", replacementRange: selectedRange()) }
      guard let typed = SwarmText.mention(in: before) else { return }
      let caret = selectedRange().location, count = (typed as NSString).length
      insertText(name + " ", replacementRange: NSRange(location: caret - count, length: count))
    }
    override func draw(_ rect: NSRect) {
      super.draw(rect)
      if string.isEmpty, let owner { (owner.prompt as NSString).draw(at: NSPoint(x: textContainerInset.width + 5, y: textContainerInset.height), withAttributes: [.font: font as Any, .foregroundColor: Theme.muted]) }
    }
    var wanted: CGFloat {
      guard let layoutManager, let textContainer else { return 40 }
      layoutManager.ensureLayout(for: textContainer)
      return min(160, max(40, ceil(layoutManager.usedRect(for: textContainer).height) + 20))
    }
  }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView(), input = Input()
    input.font = .ui(ofSize: 14)
    input.textColor = Theme.text
    input.insertionPointColor = Theme.text
    input.drawsBackground = false
    input.isRichText = false
    input.allowsUndo = true
    input.isAutomaticQuoteSubstitutionEnabled = false
    input.isAutomaticDashSubstitutionEnabled = false
    input.isVerticallyResizable = true
    input.autoresizingMask = .width
    input.textContainerInset = NSSize(width: 6, height: 10)
    input.setAccessibilityLabel(name)
    input.string = text
    scroll.documentView = input
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let input = scroll.documentView as? Input else { return }
    input.owner = self
    if input.string != text, !input.hasMarkedText() { input.string = text; input.needsDisplay = true }
    if let insert { DispatchQueue.main.async { self.insert = nil; input.complete(with: insert); input.window?.makeFirstResponder(input) } }
  }
  func sizeThatFits(_ size: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    guard let width = size.width, width.isFinite, let input = nsView.documentView as? Input else { return nil }
    return CGSize(width: width, height: input.wanted)
  }
}
