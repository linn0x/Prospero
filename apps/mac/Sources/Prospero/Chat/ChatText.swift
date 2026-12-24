import AppKit
import ProsperoKit
import SwiftMath

/// A view that knows its height for a width, and arranges itself for that width.
class Block: NSView {
  private var measured: (width: CGFloat, height: CGFloat)?
  override var isFlipped: Bool { true }

  /// Cached until `changed()`.
  final func fit(_ width: CGFloat) -> CGFloat {
    if let measured, measured.width == width { return measured.height }
    let height = ceil(arrange(width))
    measured = (width, height)
    return height
  }
  func arrange(_ width: CGFloat) -> CGFloat { 0 }
  final func changed() {
    var view: NSView? = self
    while let block = view as? Block { block.measured = nil; view = block.superview }
  }
  /// Every text inside, in reading order.
  var texts: [ChatTextView] { subviews.sorted { $0.frame.minY < $1.frame.minY }.flatMap { ($0 as? Block)?.texts ?? [] } }
}

/// How the text of a message looks.
struct ChatStyle: Equatable {
  /// The size chosen in the settings.
  nonisolated(unsafe) static var base: CGFloat = 16
  var size = ChatStyle.base
  var line = ChatStyle.base * 1.6
  var color = Theme.text
  static var answer: ChatStyle { ChatStyle() }
  static var trace: ChatStyle { ChatStyle(size: max(14, base - 2), line: max(14, base - 2) * 1.625) }
}

@MainActor
private enum Fonts {
  static var made: [String: NSFont] = [:]
  static func get(_ size: CGFloat, bold: Bool = false, italic: Bool = false, mono: Bool = false) -> NSFont {
    let key = "\(size)\(bold)\(italic)\(mono)\(Theme.family ?? "")"
    if let font = made[key] { return font }
    var font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular) : NSFont.ui(ofSize: size, weight: bold ? .semibold : .regular)
    if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
    made[key] = font
    return font
  }
}

private let inlineCode = NSAttributedString.Key("prospero.code"), codeRoom = NSAttributedString.Key("prospero.code.room"), written = NSAttributedString.Key("prospero.written")

/// Puts text in the middle of its line and draws a box behind inline code.
private final class ChatLayout: NSLayoutManager, NSLayoutManagerDelegate {
  override init() { super.init(); delegate = self }
  required init?(coder: NSCoder) { fatalError("not used") }

  func layoutManager(_ manager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>, lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>,
    baselineOffset: UnsafeMutablePointer<CGFloat>, in container: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
    let at = manager.characterIndexForGlyph(at: glyphs.location)
    guard let storage = manager.textStorage, let style = storage.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle, style.minimumLineHeight > 0,
      let font = storage.attribute(.font, at: at, effectiveRange: nil) as? NSFont else { return false }
    baselineOffset.pointee -= ((style.minimumLineHeight - (font.ascender - font.descender)) / 2).rounded()
    return true
  }

  override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
    super.drawBackground(forGlyphRange: glyphs, at: origin)
    guard let storage = textStorage else { return }
    storage.enumerateAttribute(inlineCode, in: characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)) { value, range, _ in
      guard value != nil, let font = storage.attribute(.font, at: min(range.location + 1, NSMaxRange(range) - 1), effectiveRange: nil) as? NSFont, let container = textContainers.first else { return }
      let part = glyphRange(forCharacterRange: range, actualCharacterRange: nil), tall = ceil(font.ascender - font.descender) + 4
      enumerateEnclosingRects(forGlyphRange: part, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
        let box = NSRect(x: rect.minX + origin.x, y: rect.midY + origin.y - tall / 2, width: rect.width, height: tall)
        Theme.sunken.setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
      }
    }
  }
}

/// Where the links of a text lead.
@MainActor protocol LinkOpener: NSView { func openLink(_ link: String) }

/// Selectable text that never edits. Typing in it goes to the message field.
final class ChatTextView: NSTextView, NSTextViewDelegate {
  static func make() -> ChatTextView {
    let storage = NSTextStorage(), layout = ChatLayout(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    container.lineFragmentPadding = 0
    let view = ChatTextView(frame: .zero, textContainer: container)
    view.isEditable = false
    view.isSelectable = true
    view.drawsBackground = false
    view.textContainerInset = .zero
    view.isVerticallyResizable = false
    view.isHorizontallyResizable = false
    view.usesFontPanel = false
    view.linkTextAttributes = [.foregroundColor: Theme.accent, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
    view.selectedTextAttributes = [.backgroundColor: Theme.accent.withAlphaComponent(0.3)]
    view.delegate = view
    return view
  }

  private func above<T>(_ kind: T.Type) -> T? {
    var view = superview
    while let next = view { if let found = next as? T { return found }; view = next.superview }
    return nil
  }
  private var chat: ChatView? { above(ChatView.self) }
  func textView(_ view: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool { above(LinkOpener.self)?.openLink(link as? String ?? ""); return true }
  func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at index: Int) -> NSMenu? {
    let menu = NSMenu()
    if selectedRange().length > 0 { menu.addItem(ActionItem(L("Copy", "复制"), icon: "copy") { [weak self] in self?.copy(nil) }) }
    menu.addItem(ActionItem(L("Copy Text Block", "复制这一段"), icon: "copy") { [weak self] in if let self { Clipboard.set(plain(NSRange(location: 0, length: (string as NSString).length))) } })
    return menu
  }
  override func copy(_ sender: Any?) {
    let range = selectedRange()
    if range.length > 0 { Clipboard.set(plain(range)) }
  }
  /// Without what is there only for the looks.
  private func plain(_ range: NSRange) -> String {
    guard let storage = textStorage else { return "" }
    var out = ""
    storage.enumerateAttributes(in: range) { attributes, part, _ in
      if let source = attributes[written] as? String { out += source } else if attributes[codeRoom] == nil { out += (storage.string as NSString).substring(with: part) }
    }
    return out.replacingOccurrences(of: "\u{2028}", with: "\n")
  }
  override func keyDown(with event: NSEvent) {
    let plain = event.modifierFlags.intersection([.command, .control]).isEmpty
    if plain, let first = event.characters?.unicodeScalars.first, first.value >= 32, !(0xF700...0xF8FF).contains(first.value), first.value != 127, let chat { chat.type(event) }
    else { super.keyDown(with: event) }
  }
  override func paste(_ sender: Any?) { chat?.paste() }
  override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool { item.action == #selector(paste(_:)) ? chat?.canPaste == true : super.validateUserInterfaceItem(item) }
  override func becomeFirstResponder() -> Bool { chat?.onFocus?(); return super.becomeFirstResponder() }
  // The conversation scrolls, not the text.
  override func scrollRangeToVisible(_ range: NSRange) {}

  func height(for width: CGFloat) -> CGFloat {
    guard let container = textContainer, let layout = layoutManager else { return 0 }
    if container.size.width != width { container.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
    layout.ensureLayout(for: container)
    return ceil(layout.usedRect(for: container).maxY - layout.extraLineFragmentRect.height)
  }
  var naturalWidth: CGFloat {
    guard let layout = layoutManager else { return 0 }
    var width: CGFloat = 0
    layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, used, _, _, _ in width = max(width, used.maxX) }
    return ceil(width)
  }
}

@MainActor enum Clipboard {
  static func set(_ text: String) { NSPasteboard.shared.clearContents(); NSPasteboard.shared.setString(text, forType: .string) }
}

/// Turns Markdown blocks into text.
@MainActor
enum ChatRender {
  private static let codes = try! NSRegularExpression(pattern: #"\x{1b}(?:\[[0-?]*[ -/]*[@-~]|\][^\x{07}\x{1b}]*(?:\x{07}|\x{1b}\\)|[@-Z\\^_c])"#)
  /// Without the codes that color text in a terminal.
  static func uncolored(_ text: String) -> String {
    guard text.utf8.contains(0x1b) else { return text }
    return codes.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
  }
  private static let special = CharacterSet(charactersIn: "*_`[<!~\\&\(MarkdownText.mark)")
  private static let address = try! NSRegularExpression(pattern: #"https?://[^\s<>()\[\]{}"'`，。；：！？、）】》]+"#)

  private struct Drawn: Hashable { var formula: MarkdownText.Formula; var size: CGFloat; var color: NSColor }
  private static var drawn: [Drawn: (image: NSImage, descent: CGFloat)] = [:]
  static func draw(_ formula: MarkdownText.Formula, _ size: CGFloat, _ color: NSColor) -> (image: NSImage, descent: CGFloat)? {
    let key = Drawn(formula: formula, size: size, color: color)
    if let known = drawn[key] { return known }
    guard let new = MathFormula.render(formula.latex, size: size, color: color, display: formula.display) else { return nil }
    // The color follows the appearance, which a kept bitmap would not.
    new.image.cacheMode = .never
    if drawn.count > 400 { drawn = [:] }
    drawn[key] = new
    return new
  }
  private static let footnote = try! NSRegularExpression(pattern: #"\[\^([^\]\s]{1,40})\]"#)
  /// Formulas, footnote marks and `:names:` of pictures, in text that is no code.
  private static func finish(_ part: String, _ attributes: [NSAttributedString.Key: Any], _ formulas: inout ArraySlice<MarkdownText.Formula>, _ style: ChatStyle) -> NSAttributedString {
    let out = NSMutableAttributedString(string: MarkdownText.emoji(part), attributes: attributes)
    for match in footnote.matches(in: out.string, range: NSRange(location: 0, length: out.length)).reversed() {
      var small = attributes
      small[.font] = Fonts.get((style.size * 0.72).rounded())
      small[.baselineOffset] = (style.size * 0.35).rounded()
      small[.foregroundColor] = Theme.accent
      small[written] = (out.string as NSString).substring(with: match.range)
      out.replaceCharacters(in: match.range, with: NSAttributedString(string: (out.string as NSString).substring(with: match.range(at: 1)), attributes: small))
    }
    while let formula = formulas.first {
      let place = (out.string as NSString).range(of: String(MarkdownText.mark))
      guard place.location != NSNotFound else { break }
      formulas = formulas.dropFirst()
      var plain = attributes
      if let (image, descent) = draw(formula, style.size * 1.08, style.color) {
        let picture = NSTextAttachment()
        picture.image = image
        picture.bounds = NSRect(x: 0, y: -descent, width: image.size.width, height: image.size.height)
        image.accessibilityDescription = formula.latex
        plain[written] = formula.source
        let one = NSMutableAttributedString(attachment: picture)
        one.addAttributes(plain, range: NSRange(location: 0, length: 1))
        out.replaceCharacters(in: place, with: one)
      } else { out.replaceCharacters(in: place, with: NSAttributedString(string: formula.source, attributes: plain)) }
    }
    return out
  }

  static func inline(_ source: String, _ style: ChatStyle, bold: Bool = false) -> NSMutableAttributedString {
    let (text, formulas) = MarkdownText.formulas(source)
    var left = formulas[...]
    let base: [NSAttributedString.Key: Any] = [.font: Fonts.get(style.size, bold: bold), .foregroundColor: style.color], out: NSMutableAttributedString
    if text.rangeOfCharacter(from: special) != nil,
      let parsed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)) {
      out = NSMutableAttributedString()
      for run in parsed.runs {
        let intent = run.inlinePresentationIntent ?? [], strong = bold || intent.contains(.stronglyEmphasized), code = intent.contains(.code)
        var attributes = base
        attributes[.font] = Fonts.get(code ? (style.size * 0.9).rounded(.down) : style.size, bold: strong, italic: intent.contains(.emphasized), mono: code)
        if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link = run.link ?? run.imageURL { attributes[.link] = link.absoluteString }
        let part = String(parsed.characters[run.range])
        if intent.contains(.inlineHTML) {
          switch MarkdownText.tag(part) { case .dropped: continue; case .lineBreak: out.append(NSAttributedString(string: "\n", attributes: attributes)); continue; case .text: break }
        }
        guard code else { out.append(finish(part, attributes, &left, style)); continue }
        attributes[inlineCode] = true
        // Room for the box around it. In the fixed-width font a thin space is as wide as a letter.
        var room = attributes
        room[.font] = Fonts.get(1, bold: false)
        room[.kern] = 4.5
        room[codeRoom] = true
        let space = NSAttributedString(string: "\u{200A}", attributes: room)
        out.append(space)
        out.append(NSAttributedString(string: part, attributes: attributes))
        out.append(space)
      }
    } else { out = NSMutableAttributedString(attributedString: finish(text, base, &left, style)) }
    if text.contains("://") {
      for match in address.matches(in: out.string, range: NSRange(location: 0, length: out.length)) where out.attribute(.link, at: match.range.location, effectiveRange: nil) == nil && out.attribute(inlineCode, at: match.range.location, effectiveRange: nil) == nil {
        let url = (out.string as NSString).substring(with: match.range), kept = url.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?*"))
        out.addAttribute(.link, value: kept, range: NSRange(location: match.range.location, length: (kept as NSString).length))
      }
    }
    out.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", range: NSRange(location: 0, length: out.length))
    return out
  }

  /// A formula may be taller than a line of text.
  private static func makeRoom(_ text: NSMutableAttributedString, _ shape: NSMutableParagraphStyle) {
    text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
      if let picture = value as? NSTextAttachment { shape.maximumLineHeight = max(shape.maximumLineHeight, picture.bounds.height + 8) }
    }
  }
  private static func paragraph(_ line: CGFloat, before: CGFloat = 0) -> NSMutableParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = line
    style.maximumLineHeight = line
    style.paragraphSpacingBefore = before
    return style
  }

  /// One paragraph, heading or list, with a line end.
  static func prose(_ block: MarkdownBlock, _ style: ChatStyle, first: Bool) -> NSAttributedString {
    switch block {
    case .heading(let level, let text):
      let size = (style.size * [1.55, 1.3, 1.15, 1, 1, 1][level - 1] * 10).rounded() / 10
      var larger = style
      larger.size = size
      let out = inline(text, larger, bold: true)
      out.append(NSAttributedString(string: "\n", attributes: [.font: Fonts.get(size)]))
      out.addAttribute(.paragraphStyle, value: paragraph((size * 1.4).rounded(), before: first ? 0 : style.size * 0.9), range: NSRange(location: 0, length: out.length))
      return out
    case .list(let items):
      let out = NSMutableAttributedString()
      for (index, item) in items.enumerated() {
        let indent = style.size * 1.65 * CGFloat(item.depth + 1), start = out.length
        let shape = paragraph(style.line, before: first && index == 0 ? 0 : index == 0 ? style.size * 0.65 : style.size * 0.38)
        shape.tabStops = [NSTextTab(textAlignment: .right, location: indent - style.size * 0.45), NSTextTab(textAlignment: .left, location: indent)]
        shape.headIndent = indent
        let mark = item.checked.map { $0 ? "☑" : "☐" } ?? item.marker
        let body = inline(item.text.trimmingCharacters(in: .newlines), style)
        makeRoom(body, shape)
        out.append(NSAttributedString(string: "\t\(mark)\t", attributes: [.font: Fonts.get(style.size), .foregroundColor: item.marker == "•" && item.checked == nil ? Theme.muted : style.color]))
        out.append(body)
        out.append(NSAttributedString(string: "\n", attributes: [.font: Fonts.get(style.size)]))
        out.addAttribute(.paragraphStyle, value: shape, range: NSRange(location: start, length: out.length - start))
      }
      return out
    case .paragraph(let text): return plain(inline(text, style), style, first: first)
    case .footnote(let label, let text):
      var small = style
      (small.size, small.line, small.color) = ((style.size * 0.86).rounded(), (style.size * 1.4).rounded(), Theme.muted)
      let out = NSMutableAttributedString(string: label + "  ", attributes: [.font: Fonts.get(small.size), .foregroundColor: Theme.accent])
      out.append(inline(text, small))
      return plain(out, small, first: first)
    default: return NSAttributedString()
    }
  }
  static func plain(_ text: NSMutableAttributedString, _ style: ChatStyle, first: Bool = true) -> NSAttributedString {
    text.append(NSAttributedString(string: "\n", attributes: [.font: Fonts.get(style.size)]))
    let shape = paragraph(style.line, before: first ? 0 : style.size * 0.65)
    makeRoom(text, shape)
    text.addAttribute(.paragraphStyle, value: shape, range: NSRange(location: 0, length: text.length))
    return text
  }

  static func code(_ text: String, size: CGFloat, line: CGFloat, color: NSColor = Theme.text) -> NSMutableAttributedString {
    NSMutableAttributedString(string: text, attributes: [.font: Fonts.get(size, mono: true), .foregroundColor: color, .paragraphStyle: paragraph(line)])
  }
  static func paint(_ storage: NSMutableAttributedString, _ language: String) {
    if ["diff", "patch"].contains(language.lowercased()) {
      let text = storage.string as NSString
      text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byLines, .substringNotRequired]) { _, range, whole, _ in
        guard range.length > 0 else { return }
        let start = text.substring(with: NSRange(location: range.location, length: min(3, range.length)))
        let kind: (NSColor, NSColor?)? = start.hasPrefix("@@") ? (Theme.codeName, nil) : start == "+++" || start == "---" ? (Theme.muted, nil)
          : start.hasPrefix("+") ? (Theme.added, Theme.addedFill) : start.hasPrefix("-") ? (Theme.removed, Theme.removedFill) : nil
        if let kind {
          storage.addAttribute(.foregroundColor, value: kind.0, range: range)
          if let fill = kind.1 { storage.addAttribute(.backgroundColor, value: fill, range: whole) }
        }
      }
      return
    }
    guard storage.length < 200_000 else { return }
    for (range, kind) in CodeColor.scan(storage.string, language: language) {
      let color = switch kind { case .keyword: Theme.codeKeyword; case .string: Theme.codeString; case .comment: Theme.muted; case .number: Theme.codeNumber; case .name: Theme.codeName }
      storage.addAttribute(.foregroundColor, value: color, range: range)
    }
  }
}

/// Paragraphs, headings and lists that follow each other, as one text.
final class Prose: Block {
  let text = ChatTextView.make()
  private let style: ChatStyle
  private var blocks: [MarkdownBlock] = []
  private var lengths: [Int] = []

  init(_ style: ChatStyle) { self.style = style; super.init(frame: .zero); addSubview(text) }
  required init?(coder: NSCoder) { fatalError("not used") }

  /// Only the blocks from the first difference on are made again.
  func show(_ next: [MarkdownBlock]) {
    guard next != blocks, let storage = text.textStorage else { return }
    var same = 0
    while same < min(blocks.count, next.count), blocks[same] == next[same] { same += 1 }
    let start = lengths.prefix(same).reduce(0, +), tail = NSMutableAttributedString()
    lengths.removeSubrange(same...)
    for index in same..<next.count {
      let piece = ChatRender.prose(next[index], style, first: index == 0)
      tail.append(piece)
      lengths.append(piece.length)
    }
    blocks = next
    // Growing text keeps what is already laid out.
    let old = storage.attributedSubstring(from: NSRange(location: start, length: storage.length - start))
    var shared = (old.string as NSString).commonPrefix(with: tail.string, options: .literal).utf16.count
    if shared > 0, !old.attributedSubstring(from: NSRange(location: 0, length: shared)).isEqual(to: tail.attributedSubstring(from: NSRange(location: 0, length: shared))) { shared = 0 }
    storage.replaceCharacters(in: NSRange(location: start + shared, length: old.length - shared), with: tail.attributedSubstring(from: NSRange(location: shared, length: tail.length - shared)))
    changed()
  }
  func show(_ plain: NSAttributedString) {
    guard text.textStorage?.isEqual(to: plain) != true else { return }
    text.textStorage?.setAttributedString(plain)
    changed()
  }

  override func arrange(_ width: CGFloat) -> CGFloat {
    let height = text.height(for: width)
    text.frame = NSRect(x: 0, y: 0, width: width, height: height)
    return height
  }
  override var texts: [ChatTextView] { [text] }
}

/// A table is a text too, so that several cells can be selected at once.
final class TableText: Block {
  private let text = ChatTextView.make(), scroll = SideScroll()
  private let style: ChatStyle
  private var rows: [[String]] = [], align: [MarkdownBlock.Align] = []

  init(_ style: ChatStyle) {
    self.style = style
    super.init(frame: .zero)
    scroll.sideways()
    scroll.documentView = text
    addSubview(scroll)
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  func show(_ header: [String], _ align: [MarkdownBlock.Align], _ body: [[String]]) {
    let next = [header] + body
    guard next != rows || align != self.align else { return }
    rows = next
    self.align = align
    changed()
  }

  override func arrange(_ shown: CGFloat) -> CGFloat {
    let width = shown
    let size = (style.size * 0.9 * 10).rounded() / 10, padX = size * 0.8, padY = size * 0.55
    let cells = rows.enumerated().map { row, texts in
      texts.map { ChatRender.inline($0, ChatStyle(size: size, line: size * 1.8, color: row == 0 ? Theme.muted : style.color), bold: false) }
    }
    let count = align.count
    var wanted = (0..<count).map { column in cells.map { ceil($0[column].size().width) }.max()! + 2 * padX + 2 }
    var total = wanted.reduce(0, +), room = width
    // A long text wraps at a width that reads well; what is still too wide scrolls.
    let least = wanted.map { min($0, size * 14) }.reduce(0, +)
    if least > width { wanted = wanted.map { min($0, size * 22) }; total = wanted.reduce(0, +); room = max(width, total) }
    let seen = scroll
    return lay(cells, count, wanted, total, room, size, padX, padY, seen, shown)
  }
  private func lay(_ cells: [[NSMutableAttributedString]], _ count: Int, _ widths: [CGFloat], _ total: CGFloat, _ width: CGFloat, _ size: CGFloat, _ padX: CGFloat, _ padY: CGFloat, _ seen: NSScrollView, _ shown: CGFloat) -> CGFloat {
    var wanted = widths
    if total <= width { wanted = wanted.map { ($0 * width / total).rounded(.down) } } else {
      // Narrow columns keep their width; the others share the rest.
      var left = width, open = Set(0..<count)
      while let small = open.first(where: { wanted[$0] <= left / CGFloat(open.count) }) { left -= wanted[small]; open.remove(small) }
      for column in open { wanted[column] = (left / CGFloat(open.count)).rounded(.down) }
    }
    let table = NSTextTable(), out = NSMutableAttributedString()
    table.numberOfColumns = count
    table.layoutAlgorithm = .fixedLayoutAlgorithm
    table.collapsesBorders = true
    for (row, texts) in cells.enumerated() {
      for (column, cell) in texts.enumerated() {
        let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        block.setContentWidth(max(10, wanted[column] - 2 * padX), type: .absoluteValueType)
        block.setWidth(padX, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(padX, type: .absoluteValueType, for: .padding, edge: .maxX)
        block.setWidth(padY, type: .absoluteValueType, for: .padding, edge: .minY)
        block.setWidth(padY, type: .absoluteValueType, for: .padding, edge: .maxY)
        block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
        block.setBorderColor(Theme.border)
        let shape = NSMutableParagraphStyle()
        shape.textBlocks = [block]
        shape.minimumLineHeight = (size * 1.8).rounded()
        shape.maximumLineHeight = shape.minimumLineHeight
        shape.alignment = align[column] == .center ? .center : align[column] == .right ? .right : .left
        cell.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.ui(ofSize: size)]))
        cell.addAttribute(.paragraphStyle, value: shape, range: NSRange(location: 0, length: cell.length))
        out.append(cell)
      }
    }
    text.textStorage?.setAttributedString(out)
    let height = text.height(for: width)
    text.frame = NSRect(x: 0, y: 0, width: width, height: height)
    seen.frame = NSRect(x: 0, y: 0, width: shown, height: height)
    return height
  }
  override var texts: [ChatTextView] { [text] }
}

/// A formula in the middle of its own line. One that is too wide scrolls.
private final class FormulaView: Block {
  private let scroll = SideScroll(), picture = NSImageView()
  private let style: ChatStyle, words: Prose
  private var latex = ""
  init(_ style: ChatStyle) {
    self.style = style
    words = Prose(style)
    super.init(frame: .zero)
    scroll.sideways()
    scroll.documentView = picture
    picture.imageScaling = .scaleNone
    [scroll, words].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  func show(_ text: String) {
    latex = text
    let drawn = ChatRender.draw(.init(latex: text, display: true, source: text), style.size * 1.15, style.color)
    picture.image = drawn?.image
    picture.setAccessibilityLabel(text)
    // While it is still being written, or if it cannot be drawn.
    if drawn == nil { words.show(ChatRender.plain(ChatRender.code(text, size: 14, line: 22, color: Theme.muted), .trace)) }
    changed()
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    menu.addItem(ActionItem(L("Copy Formula", "复制公式"), icon: "copy") { [weak self] in if let self { Clipboard.set(latex) } })
    return menu
  }
  override func arrange(_ width: CGFloat) -> CGFloat {
    guard let size = picture.image?.size else {
      let height = words.fit(width)
      (scroll.isHidden, words.isHidden) = (true, false)
      words.frame = NSRect(x: 0, y: 0, width: width, height: height)
      return height
    }
    (scroll.isHidden, words.isHidden) = (false, true)
    picture.frame = NSRect(x: 0, y: 0, width: max(width, size.width), height: size.height + 8)
    scroll.frame = NSRect(x: 0, y: 0, width: width, height: size.height + 8)
    return size.height + 8
  }
  override var texts: [ChatTextView] { picture.image == nil ? words.texts : [] }
}

/// Scrolls sideways and lets the conversation have the rest.
final class SideScroll: NSScrollView {
  func sideways() {
    drawsBackground = false
    hasHorizontalScroller = true
    autohidesScrollers = true
    scrollerStyle = .overlay
    automaticallyAdjustsContentInsets = false
    verticalScrollElasticity = .none
    horizontalScrollElasticity = .none
  }
  override func scrollWheel(with event: NSEvent) {
    let sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), clip = contentView.bounds, all = documentView?.frame.height ?? 0
    let inside = event.scrollingDeltaY > 0 ? clip.minY > 0.5 : clip.maxY < all - 0.5
    if sideways || inside && event.momentumPhase == [] || inside && event.scrollingDeltaY != 0 { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
  }
}

/// Program text or output, with its language and a copy button.
final class CodeBox: Block {
  private let box = Surface(Theme.block, line: Theme.border, radius: 12), line = Surface(Theme.border)
  private let title = NSTextField(labelWithString: "")
  private let text = ChatTextView.make(), scroll = SideScroll()
  private var shown = "", language = ""
  private let limit: CGFloat
  private lazy var button = IconButton(nil, L("Copy code", "复制代码"), title: L("Copy", "复制"), font: .ui(ofSize: 13), radius: 6) { [weak self] in self?.copyAll() }

  init(limit: CGFloat = 576) {
    self.limit = limit
    super.init(frame: .zero)
    title.font = .ui(ofSize: 13)
    title.textColor = Theme.muted
    scroll.drawsBackground = false
    scroll.hasHorizontalScroller = true
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.automaticallyAdjustsContentInsets = false
    scroll.documentView = text
    text.textContainerInset = NSSize(width: 14, height: 14)
    addSubview(box)
    for view in [title, button, line, scroll] as [NSView] { box.addSubview(view) }
  }
  required init?(coder: NSCoder) { fatalError("not used") }

  private func copyAll() {
    Clipboard.set(shown)
    button.label = L("Copied", "已复制")
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.button.label = L("Copy", "复制") }
  }

  func show(_ raw: String, language: String, title name: String? = nil) {
    let code = ChatRender.uncolored(raw)
    guard code != shown || language != self.language, let storage = text.textStorage else { return }
    title.stringValue = name ?? (language.isEmpty ? L("Code", "代码") : language)
    let more = language == self.language && !shown.isEmpty && code.utf8.starts(with: shown.utf8)
    if more { storage.append(ChatRender.code(String(decoding: code.utf8.dropFirst(shown.utf8.count), as: UTF8.self), size: 14, line: 23)) }
    else { storage.setAttributedString(ChatRender.code(code, size: 14, line: 23)) }
    storage.beginEditing()
    ChatRender.paint(storage, language)
    storage.endEditing()
    shown = code
    self.language = language
    changed()
  }

  override func arrange(_ width: CGFloat) -> CGFloat {
    let height = text.height(for: 100_000), wide = max(width - 2, text.naturalWidth + 28), seen = min(limit, height + 28)
    text.frame = NSRect(x: 0, y: 0, width: wide, height: height + 28)
    box.frame = NSRect(x: 0, y: 0, width: width, height: seen + 38)
    title.frame = NSRect(x: 14, y: 9, width: max(0, width - 100), height: 18)
    let copy = button.wantedWidth
    button.frame = NSRect(x: width - copy - 7, y: 6, width: copy, height: 24)
    line.frame = NSRect(x: 1, y: 36, width: width - 2, height: 1)
    scroll.frame = NSRect(x: 1, y: 37, width: width - 2, height: seen)
    return seen + 38
  }
  override var texts: [ChatTextView] { [text] }
}

/// Markdown blocks below each other.
class BlockList: Block {
  private enum Part: Equatable { case prose([MarkdownBlock]), table([String], [MarkdownBlock.Align], [[String]]), code(String, String), quote([MarkdownBlock]), rule, math(String) }
  private var parts: [Part] = [], views: [NSView] = []
  let style: ChatStyle

  init(_ style: ChatStyle) { self.style = style; super.init(frame: .zero) }
  required init?(coder: NSCoder) { fatalError("not used") }

  func show(_ blocks: [MarkdownBlock]) {
    var next: [Part] = [], run: [MarkdownBlock] = []
    func flush() { if !run.isEmpty { next.append(.prose(run)); run = [] } }
    for block in blocks {
      switch block {
      case .code(let language, let text, _): flush(); next.append(.code(language, text))
      case .table(let header, let align, let rows): flush(); next.append(.table(header, align, rows))
      case .quote(let inner): flush(); next.append(.quote(inner))
      case .rule: flush(); next.append(.rule)
      case .math(let text): flush(); next.append(.math(text))
      default: run.append(block)
      }
    }
    flush()
    guard next != parts else { return }
    for (index, part) in next.enumerated() {
      if index < parts.count, parts[index] == part { continue }
      let old = index < views.count ? views[index] : nil, view: NSView
      switch part {
      case .prose(let blocks): let prose = old as? Prose ?? Prose(style); prose.show(blocks); view = prose
      case .table(let header, let align, let rows): let table = old as? TableText ?? TableText(style); table.show(header, align, rows); view = table
      case .code(let language, let text): let box = old as? CodeBox ?? CodeBox(); box.show(text, language: language); view = box
      case .quote(let blocks): let quote = old as? Quote ?? Quote(style); quote.inner.show(blocks); view = quote
      case .math(let text): let formula = old as? FormulaView ?? FormulaView(style); formula.show(text); view = formula
      case .rule: view = old.flatMap { $0 is Surface ? $0 : nil } ?? Surface(Theme.border)
      }
      if view === old { continue }
      old?.removeFromSuperview()
      if index < views.count { views[index] = view } else { views.append(view) }
      addSubview(view)
    }
    while views.count > next.count { views.removeLast().removeFromSuperview() }
    parts = next
    changed()
  }

  override func arrange(_ width: CGFloat) -> CGFloat {
    var y: CGFloat = 0
    for view in views {
      if y > 0 { y += (style.size * 0.8).rounded() }
      let height = (view as? Block)?.fit(width) ?? 1
      view.frame = NSRect(x: 0, y: y, width: width, height: height)
      y += height
    }
    return y
  }
  /// The width of the text when it is less than a line.
  var naturalWidth: CGFloat? { views.count == 1 ? (views[0] as? Prose)?.text.naturalWidth : nil }
}

private final class Quote: Block {
  let inner: BlockList
  private let bar = Surface(Theme.borderStrong)
  init(_ style: ChatStyle) {
    var muted = style
    muted.color = Theme.muted
    inner = BlockList(muted)
    super.init(frame: .zero)
    addSubview(bar)
    addSubview(inner)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override func arrange(_ width: CGFloat) -> CGFloat {
    let height = inner.fit(width - 19)
    inner.frame = NSRect(x: 19, y: 12, width: width - 19, height: height)
    bar.frame = NSRect(x: 0, y: 0, width: 3, height: height + 24)
    return height + 24
  }
}

/// A message. Text added at its end changes only the last blocks.
final class RichText: BlockList {
  private var markdown = Markdown(), shown: String?
  func show(_ raw: String) {
    let text = ChatRender.uncolored(raw)
    guard text != shown else { return }
    shown = text
    markdown.update(text)
    show(markdown.blocks)
  }
}
