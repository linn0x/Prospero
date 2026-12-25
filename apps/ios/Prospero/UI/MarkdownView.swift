import ProsperoKit
import SwiftMath
import SwiftUI

/// Markdown as an agent writes it: blocks from ProsperoKit, drawn with SwiftUI.
struct MarkdownView: View {
  var text: String
  var size = 15.0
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
    let blocks = parsed.blocks(text)
    VStack(alignment: .leading, spacing: size * 0.6) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in BlockView(block: block, size: size) }
    }
    .environment(\.openURL, OpenURLAction { url in
      if let safe = ChatLink.url(url.absoluteString) { return .systemAction(safe) }
      if url.scheme == nil || url.scheme == "file", let file { file(url.absoluteString.removingPercentEncoding ?? url.absoluteString) }
      return .handled
    })
  }
}

private struct BlockView: View {
  var block: MarkdownBlock
  var size: Double

  var body: some View {
    switch block {
    case .heading(let level, let text):
      Inline.text(text, size: [size * 1.5, size * 1.3, size * 1.15, size * 1.05][min(level, 4) - 1], bold: true).padding(.top, level <= 2 ? size * 0.3 : 0)
    case .paragraph(let text):
      let pictures = Inline.pictures(text)
      VStack(alignment: .leading, spacing: 8) {
        let rest = Inline.withoutPictures(text)
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Inline.text(rest, size: size) }
        ForEach(pictures, id: \.self) { Picture(source: $0) }
      }
    case .code(let language, let text, _): CodeBlock(language: language, code: text, size: size)
    case .table(let header, let align, let rows):
      ScrollView(.horizontal, showsIndicators: false) {
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
          GridRow { ForEach(Array(header.enumerated()), id: \.offset) { index, cell in Inline.text(cell, size: size * 0.93, bold: true).modifier(Cell(align: align[safe: index])) } }.background(.quaternary.opacity(0.5))
          ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            Divider()
            GridRow { ForEach(Array(row.enumerated()), id: \.offset) { index, cell in Inline.text(cell, size: size * 0.93).modifier(Cell(align: align[safe: index])) } }
          }
        }
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator) }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      }
    case .list(let items):
      VStack(alignment: .leading, spacing: size * 0.3) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let checked = item.checked { Image(systemName: checked ? "checkmark.square.fill" : "square").foregroundStyle(checked ? Color.accent : .secondary).font(.system(size: size * 0.9)) }
            else { Text(item.marker).font(.system(size: size)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: size * 0.9, alignment: .trailing) }
            Inline.text(item.text, size: size)
          }.padding(.leading, Double(item.depth) * size * 1.2)
        }
      }
    case .quote(let blocks):
      HStack(alignment: .top, spacing: 10) {
        RoundedRectangle(cornerRadius: 1.5).fill(.tertiary).frame(width: 3)
        VStack(alignment: .leading, spacing: size * 0.5) { ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in BlockView(block: block, size: size) } }.foregroundStyle(.secondary)
      }.fixedSize(horizontal: false, vertical: true)
    case .rule: Divider().padding(.vertical, 2)
    case .math(let latex):
      ScrollView(.horizontal, showsIndicators: false) {
        if let formula = MathFormula.render(latex, size: size * 1.15, display: true) { Image(uiImage: formula.image).foregroundStyle(.primary).accessibilityLabel(latex) }
        else { Text(latex).font(.system(size: size * 0.9, design: .monospaced)) }
      }.frame(maxWidth: .infinity)
    case .footnote(let mark, let text):
      Inline.text("[\(mark)] \(text)", size: size * 0.87).foregroundStyle(.secondary)
    }
  }

  private struct Cell: ViewModifier {
    var align: MarkdownBlock.Align?
    func body(content: Content) -> some View {
      content.padding(.horizontal, 10).padding(.vertical, 7).frame(minWidth: 44, maxWidth: 260, alignment: align == .right ? .trailing : align == .center ? .center : .leading)
        .gridColumnAlignment(align == .right ? .trailing : align == .center ? .center : .leading)
    }
  }
}

private extension Array { subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil } }

/// The text inside a block: bold, italic, code, links and formulas.
enum Inline {
  @MainActor static func text(_ source: String, size: Double, bold: Bool = false) -> Text {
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
    let base = Font.system(size: size, weight: bold ? .semibold : .regular)
    guard let parsed = try? AttributedString(markdown: plain, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)) else {
      add(plain) { $0.font(base) }
      return out
    }
    for run in parsed.runs {
      let intent = run.inlinePresentationIntent ?? [], part = String(parsed.characters[run.range])
      if intent.contains(.inlineHTML) {
        switch MarkdownText.tag(part) { case .dropped: continue; case .lineBreak: out = out + Text("\n"); continue; case .text: break }
      }
      if let link = run.link {
        var piece = AttributedString(part)
        piece.link = link
        piece.font = base
        piece.foregroundColor = Color.accent
        out = out + Text(piece)
        continue
      }
      add(part) { text in
        var text = text.font(intent.contains(.code) ? .system(size: size * 0.9, design: .monospaced) : base)
        if intent.contains(.stronglyEmphasized) { text = text.bold() }
        if intent.contains(.emphasized) { text = text.italic() }
        if intent.contains(.strikethrough) { text = text.strikethrough() }
        if intent.contains(.code) { text = text.foregroundStyle(Color.code) }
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
  static let code = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.62, blue: 0.55, alpha: 1) : UIColor(red: 0.72, green: 0.18, blue: 0.28, alpha: 1) })
}

/// A picture from the web or written into the text itself. Those of the project are shown by the conversation.
private struct Picture: View {
  var source: String
  @Environment(\.loadPicture) private var load
  @State private var image: UIImage?
  @State private var failed = false

  var body: some View {
    Group {
      if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: min(image.size.width, 520), maxHeight: 420).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)) }
      else if failed { Label("图片无法显示", systemImage: "photo").font(.footnote).foregroundStyle(.secondary) }
      else { ProgressView().frame(width: 120, height: 80) }
    }
    .task(id: source) {
      if source.hasPrefix("data:"), let comma = source.firstIndex(of: ","), source.utf8.count <= (8 << 20) * 4 / 3 + 100, let data = Data(base64Encoded: String(source[source.index(after: comma)...])) { image = UIImage(data: data) }
      else if let url = ChatLink.url(source), url.scheme != "mailto" { image = (try? await URLSession.shared.data(from: url)).flatMap { UIImage(data: $0.0) } }
      else if let load { image = await load(source) }
      failed = image == nil
    }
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

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(language.isEmpty ? "代码" : language).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        Spacer()
        Button { UIPasteboard.general.string = code; Haptics.success(); copied = true; Task { try? await Task.sleep(for: .seconds(1.4)); copied = false } } label: {
          Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption)
        }.buttonStyle(.plain).foregroundStyle(.secondary)
      }.padding(.horizontal, 12).padding(.vertical, 7)
      Divider()
      ScrollView(.horizontal, showsIndicators: false) {
        Text(Self.colored(code, language: language, size: size * 0.87)).textSelection(.enabled).padding(12)
      }
    }
    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  /// Colors by simple rules; above 80 000 characters it stays plain.
  static func colored(_ code: String, language: String, size: Double) -> AttributedString {
    let text = code.hasSuffix("\n") ? String(code.dropLast()) : code
    let out = NSMutableAttributedString(string: text, attributes: [.font: UIFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: UIColor.label])
    if text.utf16.count <= 80_000 {
      for (range, kind) in CodeColor.scan(text, language: language) where NSMaxRange(range) <= out.length {
        let color: UIColor = switch kind { case .keyword: .systemPink; case .string: .systemRed; case .comment: .secondaryLabel; case .number: .systemPurple; case .name: .systemBlue }
        out.addAttribute(.foregroundColor, value: color, range: range)
      }
    }
    return (try? AttributedString(out, including: \.uiKit)) ?? AttributedString(text)
  }
}

/// A patch, one column, with the line numbers of both sides.
struct DiffView: View {
  var patch: String
  var size = 12.5
  /// Only this many lines until asked for the rest.
  var limit = 14
  @State private var whole = false

  private struct Line: Identifiable { var id: Int; var old, new: Int?; var text: Substring; var kind: Character }
  private var lines: [Line] {
    var out: [Line] = [], old = 0, new = 0
    for (index, line) in patch.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
      if line.hasPrefix("@@") {
        if let found = line.firstMatch(of: /-(\d+)(?:,\d+)? \+(\d+)/) { old = Int(found.1) ?? 0; new = Int(found.2) ?? 0 }
        out.append(Line(id: index, old: nil, new: nil, text: line, kind: "@"))
      } else if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("\\") { continue }
      else if line.hasPrefix("+") { out.append(Line(id: index, old: nil, new: new, text: line.dropFirst(), kind: "+")); new += 1 }
      else if line.hasPrefix("-") { out.append(Line(id: index, old: old, new: nil, text: line.dropFirst(), kind: "-")); old += 1 }
      else if old > 0 || new > 0 { out.append(Line(id: index, old: old, new: new, text: line.dropFirst(min(1, line.count)), kind: " ")); old += 1; new += 1 }
    }
    return out
  }

  var body: some View {
    let all = lines, shown = whole ? all : Array(all.prefix(limit))
    VStack(alignment: .leading, spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(shown) { line in
            HStack(spacing: 0) {
              Text(line.old.map(String.init) ?? "").frame(width: 34, alignment: .trailing).foregroundStyle(.tertiary)
              Text(line.new.map(String.init) ?? "").frame(width: 34, alignment: .trailing).foregroundStyle(.tertiary)
              Text(line.kind == "@" ? "" : String(line.kind)).frame(width: 16).foregroundStyle(line.kind == "+" ? .green : .red)
              Text(line.text.isEmpty ? " " : String(line.text)).foregroundStyle(line.kind == "@" ? .secondary : .primary)
              Spacer(minLength: 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(line.kind == "+" ? Color.green.opacity(0.14) : line.kind == "-" ? Color.red.opacity(0.14) : Color.clear)
          }
        }.font(.system(size: size, design: .monospaced)).padding(.vertical, 6)
      }
      if all.count > limit, !whole { Divider(); Button("展开其余 \(all.count - limit) 行") { whole = true }.font(.footnote).padding(.horizontal, 12).padding(.vertical, 8) }
      if all.isEmpty { Text("没有可显示的改动").font(.footnote).foregroundStyle(.secondary).padding(12) }
    }
    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }
}
