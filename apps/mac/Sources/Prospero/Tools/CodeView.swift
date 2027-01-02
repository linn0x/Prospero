import AppKit
import ProsperoKit

/// How a whole line is shown.
enum LineLook { case plain, added, removed, hunk, filler
  @MainActor var fill: NSColor? { switch self { case .plain: nil; case .added: Theme.addedFill; case .removed: Theme.removedFill; case .hunk: Theme.accentSoft; case .filler: Theme.field } }
}

/// Lines of one height, whatever fonts their characters need, with a colour behind some of them.
private final class CodeLayout: NSLayoutManager, NSLayoutManagerDelegate {
  static let line: CGFloat = 20
  weak var code: CodeView?
  private static let baseline: CGFloat = { let font = CodeView.font
    return ((line - (font.ascender - font.descender)) / 2 + font.ascender).rounded() }()

  func layoutManager(_ manager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>, lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>,
    baselineOffset: UnsafeMutablePointer<CGFloat>, in container: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
    // A few lines, such as the name of a file over its changes, are higher than the rest.
    var height = Self.line
    let at = manager.characterIndexForGlyph(at: glyphs.location)
    if let code { MainActor.assumeIsolated { if !code.heights.isEmpty { height = code.heights[code.line(at: at)] ?? Self.line } } }
    rect.pointee.size.height = height
    used.pointee.size.height = height
    baselineOffset.pointee = Self.baseline + ((height - Self.line) / 2).rounded()
    return true
  }
  override func setExtraLineFragmentRect(_ rect: NSRect, usedRect: NSRect, textContainer: NSTextContainer) {
    var rect = rect, used = usedRect
    rect.size.height = Self.line
    used.size.height = Self.line
    super.setExtraLineFragmentRect(rect, usedRect: used, textContainer: textContainer)
  }
  override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
    let range = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    let code = code
    MainActor.assumeIsolated { code?.drawLines(range, origin) }
    super.drawBackground(forGlyphRange: glyphs, at: origin)
  }
}

final class CodeText: NSTextView {
  fileprivate weak var code: CodeView?
  var indent = "  ", lineEnd = "\n"
  /// Adds to the menu of a secondary click.
  var extras: ((NSMenu) -> Void)?
  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = super.menu(for: event)
    if let menu { extras?(menu) }
    return menu
  }

  override func insertNewline(_ sender: Any?) {
    let text = string as NSString, at = selectedRange().location, start = text.lineRange(for: NSRange(location: at, length: 0)).location
    let before = text.substring(with: NSRange(location: start, length: at - start))
    insertText(lineEnd + before.prefix { $0 == " " || $0 == "\t" }, replacementRange: selectedRange())
  }
  override func insertTab(_ sender: Any?) {
    if selectedRange().length > 0 { shift(false) } else { insertText(indent, replacementRange: selectedRange()) }
  }
  override func insertBacktab(_ sender: Any?) { shift(true) }
  /// Moves the selected lines in or out.
  private func shift(_ out: Bool) {
    let text = string as NSString, chosen = selectedRange()
    var lines = text.lineRange(for: chosen)
    if chosen.length > 0, chosen.location + chosen.length == lines.location { lines.length = 0 }
    let old = text.substring(with: lines), parts = old.components(separatedBy: "\n")
    let new = parts.enumerated().map { index, line in
      if index == parts.count - 1, line.isEmpty, parts.count > 1 { return line }
      if !out { return line.isEmpty || line == "\r" ? line : indent + line }
      if line.hasPrefix("\t") { return String(line.dropFirst()) }
      return String(line.dropFirst(min(indent == "\t" ? 2 : indent.count, line.prefix { $0 == " " }.count)))
    }.joined(separator: "\n")
    guard new != old, shouldChangeText(in: lines, replacementString: new) else { return }
    textStorage?.replaceCharacters(in: lines, with: new)
    didChangeText()
    setSelectedRange(chosen.length == 0 ? NSRange(location: max(lines.location, chosen.location + (new as NSString).length - lines.length), length: 0) : NSRange(location: lines.location, length: (new as NSString).length))
  }
  override func copy(_ sender: Any?) { if selectedRange().length > 0 { Clipboard.set((string as NSString).substring(with: selectedRange())) } }
  override func cut(_ sender: Any?) { if isEditable, selectedRange().length > 0 { copy(sender); insertText("", replacementRange: selectedRange()) } }
  override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
    item.action == #selector(paste(_:)) ? isEditable && NSPasteboard.shared.string(forType: .string) != nil : super.validateUserInterfaceItem(item)
  }
  override func paste(_ sender: Any?) {
    guard isEditable, let text = NSPasteboard.shared.string(forType: .string) else { return }
    // The ends of lines follow the file.
    insertText(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: lineEnd), replacementRange: selectedRange())
  }
}

/// Program text with line numbers: an editor, or one side of a diff. Several
/// views may show the same storage.
final class CodeView: NSView, NSTextViewDelegate, NSTextStorageDelegate {
  nonisolated(unsafe) static let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
  static var attributes: [NSAttributedString.Key: Any] {
    let style = NSMutableParagraphStyle()
    style.tabStops = []
    style.defaultTabInterval = 2 * font.maximumAdvancement.width
    return [.font: font, .foregroundColor: Theme.text, .paragraphStyle: style]
  }
  let text: CodeText
  let scroll = NSScrollView()
  private let layoutManager = CodeLayout(), gutter: Gutter
  private weak var undo: UndoManager?
  private var observers: [NSObjectProtocol] = []
  /// One entry for each line, or empty.
  var looks: [LineLook] = []
  /// The numbers to show; nil counts the lines.
  var numbers: [[Int?]]?
  /// Lines that are higher than the others, by their index.
  var heights: [Int: CGFloat] = [:]
  /// Parts in languages of their own, as in the changes of many files.
  var segments: [(range: NSRange, language: String)] = [] { didSet { scan(after: .zero) } }
  fileprivate(set) var target: Int?
  var onCursor: ((Int, Int) -> Void)?, onScroll: (() -> Void)?, onEdit: (() -> Void)?

  init(_ storage: NSTextStorage, undo: UndoManager?) {
    self.undo = undo
    let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
    storage.addLayoutManager(layoutManager)
    layoutManager.addTextContainer(container)
    layoutManager.delegate = layoutManager
    layoutManager.allowsNonContiguousLayout = storage.length > 200_000
    text = CodeText(frame: NSRect(x: 0, y: 0, width: 100, height: 100), textContainer: container)
    gutter = Gutter()
    super.init(frame: .zero)
    clipsToBounds = true
    layoutManager.code = self
    text.code = self
    gutter.code = self
    container.lineFragmentPadding = 8
    text.delegate = self
    text.isEditable = undo != nil
    text.isRichText = false
    text.importsGraphics = false
    text.allowsUndo = undo != nil
    text.isAutomaticQuoteSubstitutionEnabled = false
    text.isAutomaticDashSubstitutionEnabled = false
    text.isAutomaticTextReplacementEnabled = false
    text.isAutomaticSpellingCorrectionEnabled = false
    text.isAutomaticLinkDetectionEnabled = false
    text.isAutomaticDataDetectionEnabled = false
    text.isAutomaticTextCompletionEnabled = false
    text.isContinuousSpellCheckingEnabled = false
    text.isGrammarCheckingEnabled = false
    text.smartInsertDeleteEnabled = false
    text.usesFontPanel = false
    text.usesFindBar = true
    text.isIncrementalSearchingEnabled = true
    text.drawsBackground = false
    text.insertionPointColor = Theme.accent
    text.typingAttributes = Self.attributes
    text.selectedTextAttributes = [.backgroundColor: Theme.accent.withAlphaComponent(0.25)]
    text.textContainerInset = NSSize(width: 0, height: 10)
    text.minSize = .zero
    text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    text.isVerticallyResizable = true
    scroll.documentView = text
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentView.postsBoundsChangedNotifications = true
    addSubview(scroll)
    addSubview(gutter)
    wraps = false
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.moved() } },
      center.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { [weak self] note in
        let edited = (note.object as? NSTextStorage)?.editedMask.contains(.editedCharacters) == true
        MainActor.assumeIsolated { if edited { self?.edited() } }
      },
    ]
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }

  /// The storage outlives this view and must let go of it.
  func close() {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    scanning?.cancel()
    text.textStorage?.removeLayoutManager(layoutManager)
  }

  func undoManager(for view: NSTextView) -> UndoManager? { undo }

  var wraps = false {
    didSet {
      guard let container = text.textContainer else { return }
      container.widthTracksTextView = wraps
      text.isHorizontallyResizable = !wraps
      text.autoresizingMask = wraps ? [.width] : []
      container.size = NSSize(width: wraps ? scroll.contentSize.width : .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
      if wraps { text.setFrameSize(NSSize(width: scroll.contentSize.width, height: text.frame.height)) }
      needsLayout = true
    }
  }

  override func layout() {
    super.layout()
    let side = gutter.wantedWidth
    gutter.frame = NSRect(x: 0, y: 0, width: side, height: bounds.height)
    scroll.frame = NSRect(x: side, y: 0, width: max(0, bounds.width - side), height: bounds.height)
    // Clicks below the last line belong to the text too.
    text.minSize = NSSize(width: scroll.contentSize.width, height: scroll.contentSize.height)
    if wraps { text.setFrameSize(NSSize(width: scroll.contentSize.width, height: text.frame.height)) } else { text.sizeToFit() }
    moved()
  }

  private func moved() { gutter.needsDisplay = true; paint(); onScroll?() }
  private func edited() {
    starts = nil
    target = nil
    // Layout must not be asked for while the storage is still changing.
    DispatchQueue.main.async { [weak self] in
      guard let self, !observers.isEmpty else { return }
      if gutter.wantedWidth != gutter.frame.width { needsLayout = true }
      gutter.needsDisplay = true
      onEdit?()
      scan(after: .milliseconds(150))
    }
  }

  // MARK: Lines

  private var starts: [Int]?
  /// Where each line starts, in UTF-16.
  private var lines: [Int] {
    if let starts { return starts }
    let text = text.string as NSString, length = text.length
    var out = [0], buffer = [unichar](repeating: 0, count: 16_384), at = 0
    while at < length {
      let part = min(buffer.count, length - at)
      text.getCharacters(&buffer, range: NSRange(location: at, length: part))
      for i in 0..<part where buffer[i] == 10 { out.append(at + i + 1) }
      at += part
    }
    starts = out
    return out
  }
  var lineCount: Int { lines.count }
  func line(at index: Int) -> Int {
    let lines = lines
    var low = 0, high = lines.count
    while high - low > 1 { let middle = (low + high) / 2; if lines[middle] <= index { low = middle } else { high = middle } }
    return low
  }
  /// The first row of each line in a range, in the text container.
  func eachLine(in range: NSRange, _ body: (Int, NSRect) -> Void) {
    let lines = lines, length = (text.string as NSString).length
    var index = line(at: range.location)
    while index < lines.count, lines[index] <= NSMaxRange(range) {
      if lines[index] < length {
        let end = index + 1 < lines.count ? lines[index + 1] : length
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: lines[index], length: end - lines[index]), actualCharacterRange: nil)
        var rect = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        if wraps { rect = rect.union(layoutManager.lineFragmentRect(forGlyphAt: max(glyphs.location, NSMaxRange(glyphs) - 1), effectiveRange: nil)) }
        body(index, rect)
      } else if layoutManager.extraLineFragmentTextContainer != nil { body(index, layoutManager.extraLineFragmentRect) }
      index += 1
    }
  }
  fileprivate func drawLines(_ range: NSRange, _ origin: NSPoint) {
    eachLine(in: range) { index, rect in
      let row = NSRect(x: text.visibleRect.minX, y: rect.minY + origin.y, width: text.visibleRect.width, height: rect.height)
      if looks.indices.contains(index), let fill = looks[index].fill { fill.setFill(); row.fill(using: .sourceOver) }
      if index == target {
        Theme.accentSoft.setFill(); row.fill(using: .sourceOver)
        Theme.accent.setFill(); NSRect(x: row.minX, y: row.minY, width: 3, height: row.height).fill()
      }
    }
  }
  var visibleRange: NSRange {
    guard let container = text.textContainer else { return NSRange() }
    var area = text.visibleRect
    area.origin.y -= text.textContainerOrigin.y
    return layoutManager.characterRange(forGlyphRange: layoutManager.glyphRange(forBoundingRect: area, in: container), actualGlyphRange: nil)
  }

  /// Puts a line, counted from 1, in the middle and marks it.
  func reveal(line number: Int, select: Bool = true) {
    let lines = lines, index = min(max(1, number), lines.count) - 1, at = lines[index]
    target = index
    layoutSubtreeIfNeeded()
    if select { text.setSelectedRange(NSRange(location: at, length: 0)) }
    layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(at + 1, (text.string as NSString).length)))
    var y = CGFloat(index) * CodeLayout.line
    eachLine(in: NSRange(location: at, length: 0)) { line, rect in if line == index { y = rect.minY } }
    if !wraps { text.sizeToFit() }
    let most = max(0, text.frame.height - scroll.contentSize.height)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: min(most, max(0, y + 10 - scroll.contentSize.height / 2))))
    scroll.reflectScrolledClipView(scroll.contentView)
    text.needsDisplay = true
  }

  func textViewDidChangeSelection(_ notification: Notification) {
    let at = text.selectedRange().location, line = line(at: at)
    onCursor?(line + 1, at - lines[line] + 1)
    gutter.needsDisplay = true
  }

  // MARK: Colours

  var language = "" { didSet { scan(after: .zero) } }
  private var tokens: [(NSRange, CodeColor)] = [], painted = NSRange(), scanning: Task<Void, Never>?

  private func scan(after delay: Duration) {
    scanning?.cancel()
    guard (text.string as NSString).length < 1_500_000 else { return }
    let language = language, segments = segments
    scanning = Task { [weak self] in
      if delay > .zero { try? await Task.sleep(for: delay) }
      guard !Task.isCancelled, let code = self?.text.string else { return }
      // A copy: the text goes on changing while it is read.
      let copy = String(decoding: Array(code.utf16), as: UTF16.self)
      let found = await Task.detached(priority: .userInitiated) {
        if segments.isEmpty { return CodeColor.scan(copy, language: language) }
        let whole = copy as NSString
        return segments.flatMap { part in
          NSMaxRange(part.range) <= whole.length && !part.language.isEmpty ? CodeColor.scan(whole.substring(with: part.range), language: part.language).map { (NSRange(location: $0.0.location + part.range.location, length: $0.0.length), $0.1) } : []
        }
      }.value
      guard !Task.isCancelled, let self else { return }
      tokens = found
      let all = NSRange(location: 0, length: (text.string as NSString).length)
      layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
      painted = NSRange()
      paint()
    }
  }

  /// Colours what can be seen and a little around it, without laying out anything again.
  private func paint() {
    guard !tokens.isEmpty else { return }
    let seen = visibleRange, length = (text.string as NSString).length
    if painted.length > 0, NSLocationInRange(seen.location, painted), NSMaxRange(seen) <= NSMaxRange(painted) { return }
    let from = max(0, seen.location - 6000), range = NSRange(location: from, length: min(length, NSMaxRange(seen) + 6000) - from)
    var low = 0, high = tokens.count
    while low < high { let middle = (low + high) / 2; if NSMaxRange(tokens[middle].0) <= from { low = middle + 1 } else { high = middle } }
    while low < tokens.count, tokens[low].0.location < NSMaxRange(range) {
      let (part, kind) = tokens[low]
      if NSMaxRange(part) <= length { layoutManager.addTemporaryAttribute(.foregroundColor, value: kind.color, forCharacterRange: part) }
      low += 1
    }
    painted = range
  }

  // MARK: Gutter

  private final class Gutter: NSView {
    weak var code: CodeView?
    override var isFlipped: Bool { true }
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    private static let digit: CGFloat = ceil(("0" as NSString).size(withAttributes: [.font: font]).width)
    private var widths: [CGFloat] {
      guard let code else { return [] }
      let columns = code.numbers ?? []
      func width(_ most: Int) -> CGFloat { CGFloat(max(3, String(most).count)) * Self.digit + 10 }
      if code.numbers == nil { return [width(code.lineCount)] }
      let count = columns.first?.count ?? 1
      return (0..<count).map { column in width(columns.reversed().lazy.compactMap { $0[column] }.first ?? 0) }
    }
    var wantedWidth: CGFloat { widths.reduce(10, +) }
    override func draw(_ rect: NSRect) {
      guard let code else { return }
      let widths = widths, cursor = code.text.window?.firstResponder === code.text ? code.line(at: code.text.selectedRange().location) : -1
      let shift = convert(NSPoint(x: 0, y: code.text.textContainerOrigin.y), from: code.text).y
      code.eachLine(in: code.visibleRange) { index, box in
        var x: CGFloat = 0
        for (column, width) in widths.enumerated() {
          let number = if let numbers = code.numbers { index < numbers.count ? numbers[index][column] : nil } else { Optional(index + 1) }
          if let number {
            let text = NSAttributedString(string: String(number), attributes: [.font: Self.font, .foregroundColor: index == cursor || index == code.target ? Theme.text : Theme.muted.withAlphaComponent(0.75)])
            text.draw(at: NSPoint(x: x + width - text.size().width, y: box.minY + shift + 3))
          }
          x += width
        }
      }
    }
    override func scrollWheel(with event: NSEvent) { code?.scroll.scrollWheel(with: event) }
  }
}

extension CodeColor {
  @MainActor var color: NSColor { switch self { case .keyword: Theme.codeKeyword; case .string: Theme.codeString; case .comment: Theme.muted; case .number: Theme.codeNumber; case .name: Theme.codeName } }
}

/// The changes of one file, one side above the other or next to it.
final class DiffView: NSView {
  private var sides: [CodeView] = []
  private let line = Surface(Theme.border)
  private var shown: (patch: Patch, beside: Bool)?
  private var following = false
  var wraps = false { didSet { sides.forEach { $0.wraps = wraps && sides.count == 1 } } }
  override var isFlipped: Bool { true }

  func close() { sides.forEach { $0.close(); $0.removeFromSuperview() }; sides = [] }
  var focusTarget: NSView? { sides.last?.text }
  var texts: [CodeText] { sides.map(\.text) }

  func show(_ patch: Patch, language: String, beside: Bool) {
    if let shown, shown.patch == patch, shown.beside == beside { return }
    let top = sides.first?.scroll.contentView.bounds.origin, same = shown?.beside == beside
    shown = (patch, beside)
    close()
    struct Side { var text = "", looks: [LineLook] = [], numbers: [[Int?]] = [], marks: [NSRange] = [], notes: [NSRange] = [], length = 0
      mutating func add(_ line: String, _ look: LineLook, _ number: [Int?], mark: NSRange? = nil, unended: Bool = false) {
        if !looks.isEmpty { text += "\n"; length += 1 }
        if let mark, mark.length > 0 { marks.append(NSRange(location: length + mark.location, length: mark.length)) }
        text += line; length += line.utf16.count
        if unended { let note = L("  (no newline at end)", "  （文件末尾无换行）"); notes.append(NSRange(location: length, length: note.utf16.count)); text += note; length += note.utf16.count }
        looks.append(look); numbers.append(number)
      }
    }
    var parts: [Side]
    if beside {
      parts = [Side(), Side()]
      for hunk in patch.hunks {
        parts[0].add(hunk.title, .hunk, [nil]); parts[1].add("", .hunk, [nil])
        for pair in Patch.pairs(hunk) {
          let apart = pair.old?.kind == .removed && pair.new?.kind == .added ? Patch.difference(pair.old!.text, pair.new!.text) : nil
          if let old = pair.old { parts[0].add(old.text, old.kind == .same ? .plain : .removed, [old.old], mark: apart?.old, unended: old.unended) } else { parts[0].add("", .filler, [nil]) }
          if let new = pair.new { parts[1].add(new.text, new.kind == .same ? .plain : .added, [new.new], mark: apart?.new, unended: new.unended) } else { parts[1].add("", .filler, [nil]) }
        }
      }
    } else {
      parts = [Side()]
      for hunk in patch.hunks {
        parts[0].add(hunk.title, .hunk, [nil, nil])
        for line in hunk.lines { parts[0].add(line.text, line.kind == .same ? .plain : line.kind == .added ? .added : .removed, [line.old, line.new], unended: line.unended) }
      }
    }
    for (index, part) in parts.enumerated() {
      let storage = NSTextStorage(string: part.text, attributes: CodeView.attributes)
      for mark in part.marks { storage.addAttribute(.backgroundColor, value: (beside && index == 0 ? Theme.removed : Theme.added).withAlphaComponent(0.22), range: mark) }
      for note in part.notes { storage.addAttribute(.foregroundColor, value: Theme.muted, range: note) }
      let view = CodeView(storage, undo: nil)
      view.looks = part.looks
      view.numbers = part.numbers
      view.language = language
      view.wraps = wraps && !beside
      view.text.setAccessibilityLabel(beside ? index == 0 ? L("Before", "修改前") : L("After", "修改后") : L("Changes", "改动"))
      view.onScroll = { [weak self, weak view] in if let view { self?.follow(view) } }
      sides.append(view)
      addSubview(view)
    }
    line.isHidden = !beside
    addSubview(line)
    needsLayout = true
    if same, let top { layoutSubtreeIfNeeded(); sides.forEach { $0.scroll.contentView.scroll(to: top); $0.scroll.reflectScrolledClipView($0.scroll.contentView) } }
  }

  /// Both sides have the same lines, so they scroll as one.
  private func follow(_ view: CodeView) {
    guard sides.count == 2, !following, let other = sides.first(where: { $0 !== view }) else { return }
    following = true
    defer { following = false }
    let y = view.scroll.contentView.bounds.minY
    if other.scroll.contentView.bounds.minY != y {
      other.scroll.contentView.scroll(to: NSPoint(x: other.scroll.contentView.bounds.minX, y: y))
      other.scroll.reflectScrolledClipView(other.scroll.contentView)
    }
  }

  override func layout() {
    super.layout()
    if sides.count == 1 { sides[0].frame = bounds; return }
    guard sides.count == 2 else { return }
    let half = (bounds.width / 2).rounded(.down)
    sides[0].frame = NSRect(x: 0, y: 0, width: half, height: bounds.height)
    line.frame = NSRect(x: half, y: 0, width: 1, height: bounds.height)
    sides[1].frame = NSRect(x: half + 1, y: 0, width: max(0, bounds.width - half - 1), height: bounds.height)
  }
}
