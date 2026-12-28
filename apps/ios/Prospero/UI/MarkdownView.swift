import ProsperoKit
import SwiftMath
import SwiftUI

/// Markdown as an agent writes it: blocks from ProsperoKit, drawn the way the app before this one drew them
/// (`apps/mobile/src/components/Markdown.tsx`). `size` is the reading size the user chose; 15 is the design size.
struct MarkdownView: View {
  var text: String
  var size = 15.0
  /// The project's folder: code and links that name a file in it open that file.
  var root: String?
  /// A link that is not a web address: a file of the project.
  var file: ((String) -> Void)?
  @State private var parsed = Parsed()

  /// Keeps what was parsed, so that text arriving at the end parses only its last block again.
  private final class Parsed {
    var markdown = Markdown()
    var text: String?
    func blocks(_ next: String) -> [MarkdownBlock] {
      if next != text { markdown.update(next); text = next }
      return markdown.blocks
    }
  }

  var body: some View {
    let blocks = parsed.blocks(text), scale = size / 15
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in BlockView(block: block, scale: scale, root: file == nil ? nil : root).equatable() }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .environment(\.openURL, OpenURLAction { url in
      if let safe = ChatLink.url(url.absoluteString) { return .systemAction(safe) }
      if url.scheme == nil || url.scheme == "file", let file { file(url.absoluteString.removingPercentEncoding ?? url.absoluteString) }
      return .handled
    })
  }
}

/// A block is drawn again only when its own text changes: while an answer arrives, that is the last one.
private struct BlockView: View, Equatable {
  var block: MarkdownBlock
  var scale: Double
  var root: String?
  nonisolated static func == (a: BlockView, b: BlockView) -> Bool { a.block == b.block && a.scale == b.scale && a.root == b.root }

  var body: some View {
    switch block {
    case .heading(let level, let text):
      let size = (level >= 3 ? 15.5 : 17.5) * scale
      Inline.text(text, size: size, bold: true, root: root).tracking(-0.3).lineHeight(.exact(points: 25 * scale)).foregroundStyle(Theme.text).offset(y: 1.7 * scale).padding(.top, 4)
    case .paragraph(let text):
      let pictures = Inline.pictures(text)
      if pictures.isEmpty { para(text) } else {
        VStack(alignment: .leading, spacing: 8) {
          let rest = Inline.withoutPictures(text)
          if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { para(rest) }
          ForEach(pictures, id: \.self) { Picture(source: $0) }
        }
      }
    case .code(let language, let text, _): CodeBlock(language: language, code: text, size: 15 * scale)
    case .table(let header, let align, let rows): table(header, align, rows)
    case .list(let items):
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          HStack(alignment: .top, spacing: 8) {
            if let checked = item.checked { Image(systemName: checked ? "checkmark.square.fill" : "square").foregroundStyle(checked ? Theme.accent : Theme.textFaint).font(.system(size: 14 * scale)).frame(minWidth: 14, minHeight: 24 * scale) }
            else { Text(item.marker).font(.system(size: 15.5 * scale)).monospacedDigit().lineHeight(.exact(points: 24 * scale)).foregroundStyle(Theme.textFaint).offset(y: 2.3 * scale).frame(minWidth: 14, alignment: .leading) }
            para(item.text)
          }.padding(.leading, 2 + Double(item.depth) * 18 * scale)
        }
      }
    case .quote(let blocks):
      VStack(alignment: .leading, spacing: 6) {
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
          if case .paragraph(let text) = block { Inline.text(text, size: 14 * scale, root: root).lineHeight(.exact(points: 21 * scale)).foregroundStyle(Theme.textDim) }
          else { BlockView(block: block, scale: scale * 14 / 15.5, root: root) }
        }
      }
      .padding(.leading, 13).frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .leading) { Rectangle().fill(Theme.border).frame(width: 3) }
    case .rule: Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 4)
    case .math(let latex):
      ScrollView(.horizontal, showsIndicators: false) {
        if let formula = MathFormula.render(latex, size: 15.5 * scale * 1.15, display: true) { Image(uiImage: formula.image).foregroundStyle(Theme.text).accessibilityLabel(latex).containerRelativeFrame(.horizontal) { width, _ in max(width, formula.image.size.width) } }
        else { Text(latex).font(.custom("Menlo", size: 13 * scale)) }
      }.defaultScrollAnchor(.center).scrollBounceBehavior(.basedOnSize, axes: .horizontal).frame(maxWidth: .infinity).padding(.vertical, 8)
    case .footnote(let mark, let text):
      Inline.text("[\(mark)] \(text)", size: 13 * scale, root: root).foregroundStyle(Theme.textDim)
    }
  }

  private func para(_ text: String) -> some View {
    Inline.text(text, size: 15.5 * scale, root: root).lineHeight(.exact(points: 24 * scale)).foregroundStyle(Theme.text).offset(y: 2.3 * scale).frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Cells of one width with hairlines between them; it scrolls sideways when it is wider than the page.
  private func table(_ header: [String], _ align: [MarkdownBlock.Align], _ rows: [[String]]) -> some View {
    let size = 12.5 * scale
    func cell(_ text: String, _ column: Int, head: Bool) -> some View {
      let side: Alignment = align[safe: column] == .right ? .trailing : align[safe: column] == .center ? .center : .leading
      return Inline.text(text, size: size, bold: head, root: root).lineHeight(.exact(points: 18 * scale)).foregroundStyle(head ? Theme.text : Theme.textDim)
        .multilineTextAlignment(side == .trailing ? .trailing : side == .center ? .center : .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(width: 148, alignment: side).frame(minHeight: head ? 40 : 38)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: Theme.hairline) }
    }
    return ScrollView(.horizontal, showsIndicators: false) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 0) { ForEach(Array(header.enumerated()), id: \.offset) { column, text in cell(text, column, head: true) } }
          .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).background(Theme.surfaceRaised)
        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
          Rectangle().fill(Theme.border).frame(height: Theme.hairline)
          HStack(spacing: 0) { ForEach(header.indices, id: \.self) { column in cell(row[safe: column] ?? "", column, head: false) } }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).background(index % 2 == 1 ? Theme.bg : Theme.surface)
        }
      }
      // As wide as the page at least, as it was: the rows' stripes run on past the last column.
      .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in max(width, Double(header.count) * 148) }
    }
    .background(Theme.surface)
    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
    .accessibilityLabel("\(header.count) 列、\(rows.count) 行的表格")
  }
}

private extension Array { subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil } }

/// The text inside a block: bold, italic, code, links and formulas.
enum Inline {
  @MainActor static func text(_ source: String, size: Double, bold: Bool = false, root: String? = nil) -> Text {
    let (plain, formulas) = MarkdownText.formulas(MarkdownText.emoji(source))
    var left = formulas[...], out = Text("")
    func add(_ part: String, _ style: (Text) -> Text) {
      // A formula stands in the text as one sign that belongs to no alphabet.
      let pieces = part.split(separator: MarkdownText.mark, omittingEmptySubsequences: false)
      for (index, piece) in pieces.enumerated() {
        if index > 0, let formula = left.popFirst() {
          if let drawn = MathFormula.render(formula.latex, size: size, display: false) { out = out + Text(Image(uiImage: drawn.image)).baselineOffset(-drawn.descent) }
          else { out = out + style(Text(formula.source)) }
        }
        if !piece.isEmpty { out = out + style(Text(String(piece))) }
      }
    }
    let base = Font.system(size: size, weight: bold ? .bold : .regular)
    guard let parsed = try? AttributedString(markdown: plain, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)) else {
      add(plain) { $0.font(base) }
      return out
    }
    /// A file of the project: blue on a pale ground, underlined, with an arrow.
    func reference(_ shown: String, _ target: String, mono: Bool) {
      var piece = AttributedString(shown + " ↗")
      piece.link = URL(string: target.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")
      piece.font = mono ? .custom("Menlo", size: size * 13 / 15.5) : base
      piece.foregroundColor = Theme.accent
      piece.backgroundColor = Theme.accentBg
      piece.underlineStyle = .single
      out = out + Text(piece)
    }
    for run in parsed.runs {
      let intent = run.inlinePresentationIntent ?? [], part = String(parsed.characters[run.range])
      if intent.contains(.inlineHTML) {
        switch MarkdownText.tag(part) { case .dropped: continue; case .lineBreak: out = out + Text("\n"); continue; case .text: break }
      }
      if let link = run.link {
        if let root, ChatLink.url(link.absoluteString) == nil, let path = ResultFiles.path(link.absoluteString.removingPercentEncoding ?? link.absoluteString, root: root, explicit: true) {
          reference(part, path, mono: intent.contains(.code)); continue
        }
        var piece = AttributedString(part)
        piece.link = link
        piece.font = base
        piece.foregroundColor = Theme.accent
        out = out + Text(piece)
        continue
      }
      if intent.contains(.code) {
        if let root, ResultFiles.path(part, root: root) != nil { reference(part, part, mono: true); continue }
        var piece = AttributedString(part)
        piece.font = .custom("Menlo", size: size * 13 / 15.5)
        piece.backgroundColor = Theme.surfaceRaised
        out = out + Text(piece)
        continue
      }
      add(part) { text in
        var text = text.font(base)
        if intent.contains(.stronglyEmphasized) { text = text.bold() }
        if intent.contains(.emphasized) { text = text.italic() }
        if intent.contains(.strikethrough) { text = text.strikethrough() }
        return text
      }
    }
    return out
  }

  nonisolated(unsafe) private static let picture = /!\[([^\]]*)\]\(\s*<?([^\s)>]+)>?[^)]*\)/
  static func pictures(_ text: String) -> [String] { text.contains("![") ? text.matches(of: picture).map { String($0.output.2) } : [] }
  static func withoutPictures(_ text: String) -> String { text.contains("![") ? text.replacing(picture, with: "") : text }
}

extension Color {
  static let code = Theme.text
}

/// A picture from the web or written into the text itself. Those of the project are shown by the conversation.
private struct Picture: View {
  var source: String
  @Environment(\.loadPicture) private var load
  @State private var image: UIImage?
  @State private var failed = false

  var body: some View {
    Group {
      if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 420).background(Theme.surfaceRaised) }
      else if failed { VStack(spacing: 8) { Image(systemName: "photo").font(.system(size: 18)).foregroundStyle(Theme.textFaint); Text("图片无法显示").font(.system(size: 13.5)).foregroundStyle(Theme.warn) }.frame(maxWidth: .infinity, minHeight: 150) }
      else { VStack(spacing: 8) { ProgressView(); Text("正在加载图片…").font(.system(size: 13.5)).foregroundStyle(Theme.textDim) }.frame(maxWidth: .infinity, minHeight: 150) }
    }
    .card(10)
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .task(id: source) {
      if source.hasPrefix("data:"), let comma = source.firstIndex(of: ","), source.utf8.count <= (8 << 20) * 4 / 3 + 100, let data = Data(base64Encoded: String(source[source.index(after: comma)...])) { image = await Self.decode(data) }
      else if let url = ChatLink.url(source), url.scheme != "mailto" { if let data = try? await URLSession.shared.data(from: url).0 { image = await Self.decode(data) } }
      else if let load { image = await load(source) }
      failed = image == nil
    }
  }

  /// Decoded away from the main thread, so that a large picture does not stop the scrolling.
  private static func decode(_ data: Data) async -> UIImage? {
    await Task.detached(priority: .userInitiated) { UIImage(data: data)?.preparingForDisplay() }.value
  }
}

extension EnvironmentValues {
  /// Reads a picture of the project the conversation is about.
  @Entry var loadPicture: (@MainActor (String) async -> UIImage?)?
}

/// Code with its language, a way to copy it, and colors.
struct CodeBlock: View {
  var language: String
  var code: String
  var size = 15.0
  @State private var copied = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let scale = size / 15
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(language.isEmpty ? "code" : language).font(.system(size: 11.5 * scale, weight: .semibold)).foregroundStyle(Theme.textDim)
        Spacer()
        Button { UIPasteboard.general.string = code; Haptics.success(); copied = true; Task { try? await Task.sleep(for: .seconds(1.6)); copied = false } } label: {
          Text(copied ? "已复制" : "复制").font(.system(size: 11 * scale, weight: .semibold)).foregroundStyle(copied ? Theme.success : Theme.textDim)
            .padding(.horizontal, 9).padding(.vertical, 3).background(Theme.surfaceRaised, in: Capsule()).contentShape(Rectangle().inset(by: -8))
        }.buttonStyle(PressFade())
      }
      .padding(.horizontal, 12).padding(.vertical, 7).background(Theme.surface)
      Rectangle().fill(Theme.border).frame(height: Theme.hairline)
      ScrollView(.horizontal, showsIndicators: false) {
        Text(Self.colored(code, language: language, size: 12.5 * scale, dark: scheme == .dark)).lineHeight(.exact(points: 19 * scale)).offset(y: 2.5 * scale).padding(12)
      }
    }
    .background(Theme.surfaceRaised)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
  }

  /// The old app's colors for the parts of a program, light and dark.
  private struct Palette {
    var plain, keyword, string, comment, number, function, property, `operator`: UIColor
    var rainbow: [UIColor]
    private static func hex(_ value: UInt32) -> UIColor { UIColor(red: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: 1) }
    static let dark = Palette(plain: hex(0xF5F7FA), keyword: hex(0xCF9FFF), string: hex(0x8DDDAD), comment: hex(0x929BA8), number: hex(0xF0BE78), function: hex(0x80BFFF), property: hex(0xEFA0BC), operator: hex(0x79D8DD),
      rainbow: [0xFFD580, 0xCF9FFF, 0x79D8DD, 0xEFA0BC, 0x8DDDAD, 0x80BFFF].map(hex))
    static let light = Palette(plain: hex(0x11151B), keyword: hex(0x7B32A8), string: hex(0x227042), comment: hex(0x667180), number: hex(0x925B09), function: hex(0x205EAD), property: hex(0xA23067), operator: hex(0x096A72),
      rainbow: [0x795610, 0x7B32A8, 0x096A72, 0xA23067, 0x227042, 0x205EAD].map(hex))
  }

  /// Colors by simple rules; above 80 000 characters it stays plain.
  static func colored(_ code: String, language: String, size: Double, dark: Bool = false) -> AttributedString {
    let text = code.hasSuffix("\n") ? String(code.dropLast()) : code, colors = dark ? Palette.dark : Palette.light
    let out = NSMutableAttributedString(string: text, attributes: [.font: UIFont(name: "Menlo", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: colors.plain])
    let found = text.utf16.count <= 80_000 ? CodeColor.scan(text, language: language) : []
    if !found.isEmpty {
      // Brackets take a color by how deep they are, and a name after a dot is a property; text and comments keep their own.
      var quiet = IndexSet()
      for (range, kind) in found where NSMaxRange(range) <= out.length {
        let color: UIColor = switch kind { case .keyword: colors.keyword; case .string: colors.string; case .comment: colors.comment; case .number: colors.number; case .name: colors.function }
        out.addAttribute(.foregroundColor, value: color, range: range)
        quiet.insert(integersIn: range.location..<NSMaxRange(range))
      }
      let units = Array(text.utf16)
      var depth = 0, index = 0
      func letter(_ unit: UInt16) -> Bool { (97...122).contains(unit) || (65...90).contains(unit) || (48...57).contains(unit) || unit == 95 || unit == 36 }
      while index < units.count {
        let unit = units[index]
        if quiet.contains(index) { index += 1; continue }
        switch unit {
        case 40, 91, 123:
          out.addAttribute(.foregroundColor, value: colors.rainbow[depth % 6], range: NSRange(location: index, length: 1)); depth += 1
        case 41, 93, 125:
          depth = max(0, depth - 1)
          out.addAttribute(.foregroundColor, value: colors.rainbow[depth % 6], range: NSRange(location: index, length: 1))
        case 46 where index + 1 < units.count && letter(units[index + 1]) && !(48...57).contains(units[index + 1]) && !quiet.contains(index + 1):
          var end = index + 1
          while end < units.count, letter(units[end]) { end += 1 }
          if end >= units.count || units[end] != 40 { out.addAttribute(.foregroundColor, value: colors.property, range: NSRange(location: index + 1, length: end - index - 1)) }
          index = end; continue
        default: break
        }
        index += 1
      }
    }
    return (try? AttributedString(out, including: \.uiKit)) ?? AttributedString(text)
  }
}

/// A patch, one column, with the line numbers of both sides. With a name it has the old app's header: the file and what it gained and lost.
struct DiffView: View {
  var patch: String
  var size = 11.0
  /// Only this many lines until asked for the rest.
  var limit = 14
  var name: String?
  var additions = 0, deletions = 0
  var truncated = false
  @State private var whole = false
  @State private var width = 0.0

  init(patch: String, size: Double = 11, limit: Int = 14) { self.patch = patch; self.size = size; self.limit = limit }
  init(_ diff: FileDiff, limit: Int = 14) {
    patch = diff.patch; self.limit = limit
    name = Words.name(diff.path); additions = diff.additions; deletions = diff.deletions; truncated = diff.truncated == true
  }

  private struct Line: Identifiable { var id: Int; var old, new: Int?; var text: Substring; var kind: Character }
  private var lines: [Line] {
    var out: [Line] = [], old: Int?, new: Int?
    // A patch without hunks is shown as it is, with no line numbers made up for it.
    let hunks = patch.contains("@@ -")
    for (index, line) in (patch.hasSuffix("\n") ? patch.dropLast() : patch[...]).split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
      if line.hasPrefix("@@") {
        if let found = line.firstMatch(of: /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/) { old = Int(found.1); new = Int(found.2) }
        out.append(Line(id: index, old: nil, new: nil, text: line, kind: line == "@@" ? "~" : "@"))
      } else if line.hasPrefix("\\") || hunks && (line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ")) { continue }
      else if line.hasPrefix("+") { out.append(Line(id: index, old: nil, new: new, text: line.dropFirst(), kind: "+")); if new != nil { new! += 1 } }
      else if line.hasPrefix("-") { out.append(Line(id: index, old: old, new: nil, text: line.dropFirst(), kind: "-")); if old != nil { old! += 1 } }
      else if !hunks || old != nil || new != nil {
        out.append(Line(id: index, old: old, new: new, text: line.dropFirst(min(1, line.count)), kind: " "))
        if old != nil { old! += 1 }
        if new != nil { new! += 1 }
      }
    }
    return out
  }

  var body: some View {
    let all = lines, shown = whole ? all : Array(all.prefix(limit))
    VStack(alignment: .leading, spacing: 0) {
      if let name {
        HStack(spacing: 8) {
          Text(name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          Text("+\(additions)").foregroundStyle(Theme.success)
          Text("−\(deletions)").foregroundStyle(Theme.danger)
        }
        .font(.system(size: 12.5)).monospacedDigit().padding(.horizontal, 10).padding(.vertical, 7).background(Theme.surfaceRaised)
      }
      if !all.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { line in
              if line.kind == "~" {
                Text("⋯").foregroundStyle(Theme.textFaint).padding(.horizontal, 8).padding(.vertical, 2)
                  .frame(maxWidth: .infinity, alignment: .leading).background(Theme.surfaceRaised)
              } else if line.kind == "@" {
                Text(String(line.text)).font(.custom("Menlo", size: size - 0.5)).foregroundStyle(Theme.accent).padding(.horizontal, 8).padding(.vertical, 3)
                  .frame(maxWidth: .infinity, alignment: .leading).background(Theme.accentBg)
              } else {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                  Text(line.old.map(String.init) ?? "").font(.custom("Menlo", size: size - 1)).frame(width: 27, alignment: .trailing).padding(.trailing, 5).foregroundStyle(Theme.textFaint)
                  Text(line.new.map(String.init) ?? "").font(.custom("Menlo", size: size - 1)).frame(width: 27, alignment: .trailing).padding(.trailing, 5).foregroundStyle(Theme.textFaint)
                  Text(line.kind == "+" ? "+" : line.kind == "-" ? "−" : " ").frame(width: 12, alignment: .leading).foregroundStyle(line.kind == "+" ? Theme.success : line.kind == "-" ? Theme.danger : Theme.textFaint)
                  Text(line.text.isEmpty ? " " : String(line.text)).foregroundStyle(line.kind == "+" ? Theme.success : line.kind == "-" ? Theme.danger : Theme.textDim)
                  Spacer(minLength: 12)
                }
                .frame(minHeight: 17).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(line.kind == "+" ? Theme.successBg : line.kind == "-" ? Theme.dangerBg : Color.clear)
              }
            }
          }.font(.custom("Menlo", size: size)).lineLimit(1).frame(minWidth: width, alignment: .leading).fixedSize(horizontal: true, vertical: false)
        }.onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
      }
      if all.count > limit { Button(whole ? "收起" : "展开其余 \(all.count - limit) 行") { whole.toggle() }.buttonStyle(PressFade()).font(.system(size: 13.5)).foregroundStyle(Theme.accent).padding(.horizontal, 10).padding(.vertical, 7) }
      if truncated { Text("改动过大,已截断").font(.system(size: 12.5)).foregroundStyle(Theme.warn).padding(.horizontal, 10).padding(.bottom, 7) }
      if all.isEmpty, name == nil { Text("没有可显示的改动").font(.system(size: 13.5)).foregroundStyle(Theme.textDim).padding(12) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.surface)
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border, lineWidth: 1) }
  }
}
