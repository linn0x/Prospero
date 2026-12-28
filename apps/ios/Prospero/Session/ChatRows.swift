import ProsperoKit
import SwiftUI

/// What a row of a conversation may ask the page to do.
struct ChatActions {
  var permission: (String, String) -> Void = { _, _ in }
  var question: (String, [QuestionAnswer], Bool) -> Void = { _, _, _ in }
  var output: (String) -> Void = { _ in }
  var file: (String) -> Void = { _ in }
  var subagent: (String) -> Void = { _ in }
  var resend: () -> Void = {}
  var picture: (String, String) async -> UIImage? = { _, _ in nil }
  /// Puts text on the clipboard and says what it was.
  var copy: (String, String) -> Void = { _, _ in }
  /// Opens the sheet in which a part of an answer is chosen.
  var select: (String) -> Void = { _ in }
}

extension EnvironmentValues {
  /// The reading size the user chose over the size the old app was drawn for: every text of a conversation grows by it.
  @Entry var chatScale = 1.0
}

/// One row of a conversation. It is drawn again only when what it shows changes, not each time more text arrives elsewhere.
struct ChatRowView: View, Equatable {
  var row: ChatLog.Row
  var actions: ChatActions
  var live: Bool
  /// The project's folder: the files an answer names open from it.
  var root: String?
  /// Codex: the thinking is shown open and the files an answer made are listed.
  var codex = false
  /// Set when the row is one part of a long answer.
  var piece: ReplyPiece?

  nonisolated static func == (a: ChatRowView, b: ChatRowView) -> Bool { a.row == b.row && a.live == b.live && a.root == b.root && a.codex == b.codex && a.piece == b.piece }

  var body: some View {
    switch row {
    case .item(let item): ChatItemView(item: item, actions: actions, live: live, root: root, codex: codex, piece: piece)
    case .group(_, let items, let done, _):
      if row.isTurn { TurnView(items: items, done: done, actions: actions, root: root) } else { ActivityGroup(items: items, actions: actions) }
    }
  }
}

/// A long answer is drawn as several rows, so that the list keeps only those on the screen and an answer
/// that is still arriving changes only its last one.
struct ReplyPiece: Equatable {
  var first, last: Bool
  /// The whole answer, in its last part: what is copied and what its files are read from.
  var whole = ""

  /// The answer cut at empty lines, outside code and formulas and before a line that starts at the margin,
  /// into parts of at least `least` bytes. The same text gives the same first parts however much follows.
  static func cut(_ text: String, least: Int = 1500) -> [Substring] {
    let bytes = text.utf8
    guard bytes.count >= least * 2 else { return [Substring(text)] }
    var parts: [Substring] = [], start = bytes.startIndex, line = bytes.startIndex, size = 0
    var fenced = false, formula = false, afterBlank = false
    while line < bytes.endIndex {
      var end = line, blank = true, indented = false, head: [UInt8] = []
      while end < bytes.endIndex, bytes[end] != 10 {
        let byte = bytes[end]
        if byte != 32, byte != 9, byte != 13 { blank = false; if head.count < 3 { head.append(byte) } } else if head.isEmpty, end == line { indented = true }
        end = bytes.index(after: end)
      }
      let next = end < bytes.endIndex ? bytes.index(after: end) : end
      if afterBlank, !blank, !indented, !fenced, !formula, size >= least {
        parts.append(text[start..<line]); start = line; size = 0
      }
      if head == [96, 96, 96] || head == [126, 126, 126] { fenced.toggle() } else if !fenced, head.count == 2, head == [36, 36] { formula.toggle() }
      afterBlank = blank
      size += bytes.distance(from: line, to: next)
      line = next
    }
    parts.append(text[start...])
    return parts
  }
}

/// A message that was sent and has not come back from the computer yet.
struct SendingBubble: View {
  var message: ChatFeed.Sending
  var online: Bool
  @Environment(\.chatScale) private var scale
  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(message.text.isEmpty ? "\(message.pictures) 张图片" : message.text).font(.system(size: 15 * scale)).lineHeight(.exact(points: 22 * scale)).foregroundStyle(Theme.text)
      Text(online ? "发送中…" : "等待连接…").font(.system(size: 10.5 * scale)).foregroundStyle(Theme.textDim)
    }
    .padding(.horizontal, 16).padding(.vertical, 11)
    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 20, style: .continuous)).opacity(0.78)
    .modifier(Mine())
  }
}

/// What the user said sits on the right and takes at most 85% of the width.
private struct Mine: ViewModifier {
  func body(content: Content) -> some View {
    HStack(spacing: 0) { Spacer(minLength: 0); content }
      .containerRelativeFrame(.horizontal, alignment: .trailing) { width, _ in max(120, (min(width, 880) - 32) * 0.85) }
      .frame(maxWidth: .infinity, alignment: .trailing)
  }
}

/// One turn of Codex: all that led to the answer behind one capsule.
private struct TurnView: View {
  var items: [ChatLog.Item]
  var done: Bool
  var actions: ChatActions
  var root: String?
  @State private var open = false
  @Environment(\.chatScale) private var scale
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Button { open.toggle() } label: {
        HStack(spacing: 7) {
          if !done { ProgressView().controlSize(.small).tint(Theme.accent) }
          Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 13.5)).foregroundStyle(Theme.textDim)
          Text("\(done ? "执行过程" : "正在执行") · \(items.count) 项").font(.system(size: 12 * scale, weight: .semibold)).foregroundStyle(Theme.textDim)
          Text(open ? "收起" : "展开").font(.system(size: 11 * scale)).foregroundStyle(Theme.textFaint)
        }
        .padding(.horizontal, 12).padding(.vertical, 6).frame(minHeight: 34).background(Theme.surfaceRaised, in: Capsule())
      }.buttonStyle(PressFade(to: 0.72))
      if open { ForEach(items) { ChatItemView(item: $0, actions: actions, live: false, root: root, codex: true) } }
    }
  }
}

/// Finished steps, folded into one card.
private struct ActivityGroup: View {
  var items: [ChatLog.Item]
  var actions: ChatActions
  @State private var open = false
  @Environment(\.chatScale) private var scale

  var body: some View {
    let tools = items.compactMap { if case .tool(let tool) = $0.body { tool } else { nil } }
    let names = tools.reduce(into: [String]()) { if !$0.contains($1.tool) { $0.append($1.tool) } }.prefix(3).joined(separator: " · ")
    let approvals = items.count - tools.count
    let detail = [names, approvals > 0 ? "\(approvals) 次自动/已审批" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    let added = items.reduce(0) { $0 + (Self.diff($1)?.additions ?? 0) }, removed = items.reduce(0) { $0 + (Self.diff($1)?.deletions ?? 0) }
    VStack(alignment: .leading, spacing: 0) {
      Button { open.toggle() } label: {
        HStack(spacing: 9) {
          Image(systemName: "terminal").font(.system(size: 14.5)).foregroundStyle(Theme.textDim)
            .frame(width: 28, height: 28).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          VStack(alignment: .leading, spacing: 2) {
            Text("已完成 \(items.count) 项操作").font(.system(size: 13 * scale, weight: .semibold)).foregroundStyle(Theme.text)
            if !detail.isEmpty { Text(detail).font(.system(size: 11 * scale)).foregroundStyle(Theme.textFaint).lineLimit(1) }
          }.frame(maxWidth: .infinity, alignment: .leading)
          if added > 0 || removed > 0 { Text("+\(added) −\(removed)").font(.system(size: 11 * scale)).monospacedDigit().foregroundStyle(Theme.success) }
          Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 13.5)).foregroundStyle(Theme.textFaint)
        }
        .padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 46)
      }
      .buttonStyle(PressFade(to: 0.72))
      .accessibilityLabel("\(open ? "收起" : "展开")\(items.count) 项操作")
      if open {
        Rectangle().fill(Theme.border).frame(height: Theme.hairline)
        VStack(alignment: .leading, spacing: 10) { ForEach(items) { ChatItemView(item: $0, actions: actions, live: false) } }.padding(10)
      }
    }
    .card(15)
  }

  private static func diff(_ item: ChatLog.Item) -> FileDiff? {
    switch item.body { case .tool(let tool): tool.diff; case .permission(let it): it.diff; default: nil }
  }
}

private struct ChatItemView: View {
  var item: ChatLog.Item
  var actions: ChatActions
  var live: Bool
  var root: String?
  var codex = false
  var piece: ReplyPiece?

  var body: some View {
    switch item.body {
    case .user(let text, let attachments): UserBubble(text: text, attachments: attachments, msgId: item.msgId ?? "", actions: actions)
    case .assistant(let reply): ReplyView(reply: reply, actions: actions, live: live, root: root, codex: codex, piece: piece)
    case .tool(let tool): ToolCard(tool: tool, actions: actions)
    case .permission(let permission): PermissionCard(permission: permission, actions: actions)
    case .question(let question): QuestionCard(question: question, actions: actions)
    case .subagent(let subagent): SubagentCard(subagent: subagent, actions: actions)
    case .trajectory(let record): TrajectoryCard(record: record)
    case .changes(_, let files): ChangesCard(files: files, actions: actions, root: root)
    case .turnEnd: EmptyView()
    case .error(let message): ErrorCard(message: message, actions: actions)
    }
  }
}

private struct UserBubble: View {
  var text: String
  var attachments: [UserAttachment]
  var msgId: String
  var actions: ChatActions
  @Environment(\.chatScale) private var scale
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if !text.isEmpty { Text(text).font(.system(size: 15.5 * scale)).lineHeight(.exact(points: 23 * scale)).foregroundStyle(Theme.text).textSelection(.enabled).offset(y: 1.7) }
      if !attachments.isEmpty {
        Flow(spacing: 7) { ForEach(attachments) { Thumb(msgId: msgId, attachment: $0, actions: actions) } }
      }
    }
    .padding(.horizontal, 16).padding(.vertical, 11)
    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    .modifier(Mine())
  }

  private struct Thumb: View {
    var msgId: String
    var attachment: UserAttachment
    var actions: ChatActions
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0
    var body: some View {
      Group {
        if let image { Image(uiImage: image).resizable().scaledToFill().frame(width: 168, height: 126).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)) }
        else {
          Button { failed = false; attempt += 1 } label: {
            VStack(spacing: 6) {
              if failed { Image(systemName: "photo").font(.system(size: 17.5)).foregroundStyle(Theme.text) } else { ProgressView().controlSize(.small).tint(Theme.text) }
              Text(failed ? "图片加载失败\n点按重试" : attachment.name ?? "正在加载图片…").font(.system(size: 12)).lineSpacing(2).foregroundStyle(Theme.text).multilineTextAlignment(.center).lineLimit(2)
            }
            .padding(.horizontal, 10).frame(width: 168, height: 92)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { if failed { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.text, lineWidth: 1) } }
          }
          .buttonStyle(PressFade(to: 0.72)).disabled(!failed)
          .accessibilityLabel(failed ? "\(attachment.name ?? "图片附件")，图片加载失败。点按重试" : "\(attachment.name ?? "图片附件")，正在加载图片")
        }
      }
      .task(id: attempt) { image = await actions.picture(msgId, attachment.id); failed = image == nil }
    }
  }
}

private struct ReplyView: View {
  var reply: ChatLog.Reply
  var actions: ChatActions
  var live: Bool
  var root: String?
  var codex: Bool
  var piece: ReplyPiece?
  @State private var thinking = false
  @Environment(\.chatScale) private var scale

  var body: some View {
    // Of a long answer the thinking stands over its first part, and what closes an answer under its last.
    let head = piece?.first != false, tail = piece?.last != false, whole = piece?.last == true ? piece?.whole ?? reply.text : reply.text
    let files = tail && codex && reply.done && !whole.isEmpty ? root.map { ResultFiles.named(in: whole, root: $0) } ?? [] : []
    VStack(alignment: .leading, spacing: 7) {
      if head, !reply.reasoning.isEmpty, !codex {
        Button { thinking.toggle() } label: {
          Text(thinking ? "▾ 收起思考" : "▸ 思考过程").font(.system(size: 12 * scale, weight: .medium)).foregroundStyle(Theme.accent)
            .padding(.horizontal, 9).padding(.vertical, 5).background(Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }.buttonStyle(PressFade(to: 0.72))
      }
      if head, !reply.reasoning.isEmpty, thinking || codex {
        Text(reply.reasoning).font(.system(size: 13 * scale)).lineHeight(.exact(points: 20 * scale)).foregroundStyle(Theme.textDim).textSelection(.enabled)
          .padding(.leading, 12).frame(maxWidth: .infinity, alignment: .leading)
          .overlay(alignment: .leading) { Rectangle().fill(Theme.border).frame(width: 2) }
      }
      if !reply.text.isEmpty { MarkdownView(text: reply.text, size: 15 * scale, root: root, file: actions.file) }
      if !files.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("文件产出 · \(files.count)").font(.system(size: 12 * scale, weight: .semibold)).foregroundStyle(Theme.textDim)
          ForEach(files, id: \.self) { path in
            Button { actions.file(path) } label: {
              HStack(spacing: 8) {
                Image(systemName: "doc.fill").font(.system(size: 16.5)).foregroundStyle(Theme.accent)
                Text(path).font(.system(size: 12 * scale)).foregroundStyle(Theme.accent).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 12.5)).foregroundStyle(Theme.textFaint)
              }
              .padding(.horizontal, 12).frame(minHeight: 40).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            }.buttonStyle(PressFade(to: 0.72)).accessibilityLabel("打开文件产出 \(path)")
          }
        }.padding(.top, 3)
      }
      if tail, !reply.done, reply.text.isEmpty, reply.reasoning.isEmpty {
        HStack(spacing: 8) { Circle().fill(Theme.accent).frame(width: 7, height: 7); Text("正在思考").font(.system(size: 13 * scale)).foregroundStyle(Theme.textDim) }.padding(.vertical, 4)
      }
      if tail, reply.done, let note = footer { Text(note).font(.system(size: 11 * scale)).monospacedDigit().foregroundStyle(Theme.textFaint) }
      if tail, !reply.text.isEmpty {
        HStack(spacing: 12) {
          Button { actions.select(whole) } label: {
            HStack(spacing: 4) {
              Image(systemName: "doc.on.doc").font(.system(size: 10)).foregroundStyle(Theme.accent)
              Text("选择复制").font(.system(size: 10.5 * scale, weight: .semibold)).foregroundStyle(Theme.accent)
            }.padding(.vertical, 3).padding(.trailing, 6)
          }.accessibilityLabel("选择回复中的一部分复制")
          Button { actions.copy(whole, "完整回复") } label: {
            Text("复制全文").font(.system(size: 10.5 * scale)).foregroundStyle(Theme.textFaint).padding(.vertical, 3).padding(.trailing, 6)
          }.accessibilityLabel("复制完整回复")
        }.buttonStyle(PressFade(to: 0.72))
      }
    }
    .padding(.horizontal, 2)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// How the turn ended when that is worth saying, and what it used.
  private var footer: String? {
    var parts: [String] = []
    if let finish = reply.finish?.lowercased(), !finish.isEmpty, !["stop", "completed", "end_turn", "success"].contains(finish) {
      parts.append(finish.contains("interrupt") || finish.contains("cancel") ? "已中断" : finish.contains("length") || finish.contains("token") ? "达到输出上限" : finish.contains("error") || finish.contains("fail") ? "未完成" : "结束：\(reply.finish ?? "")")
    }
    func tokens(_ value: Int64) -> String { value < 1000 ? "\(value) tokens" : value < 10_000 ? String(format: "%.1fk tokens", Double(value) / 1000) : "\(Int((Double(value) / 1000).rounded()))k tokens" }
    if let input = reply.inputTokens { parts.append("输入 " + tokens(input)) }
    if let output = reply.outputTokens { parts.append("输出 " + tokens(output)) }
    if let cost = reply.costUsd, cost > 0 { parts.append(String(format: "$%.4f", cost)) }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}

/// An assistant's answer: the text, and one small button that copies it. Held, it lets a part be chosen.
struct BotReplyView: View, Equatable {
  var text: String
  var actions: ChatActions
  @Environment(\.chatScale) private var scale

  nonisolated static func == (a: BotReplyView, b: BotReplyView) -> Bool { a.text == b.text }

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      MarkdownView(text: text, size: 15 * scale)
      Image(systemName: "doc.on.doc").font(.system(size: 14.5)).foregroundStyle(Theme.textDim).frame(width: 44, height: 44).contentShape(Rectangle())
        .onTapGesture { actions.copy(text, "完整回复") }
        .onLongPressGesture(minimumDuration: 0.4) { Haptics.select(); actions.select(text) }
        .accessibilityElement().accessibilityAddTraits(.isButton).accessibilityLabel("复制回复").accessibilityHint("长按选择部分内容")
        .accessibilityAction(named: "选择复制") { actions.select(text) }
    }
    .padding(.horizontal, 2)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Under an assistant's conversation while it answers: no agent's name, only that an answer is coming and the way to stop it.
struct BotWorkingLine: View {
  var stop: () -> Void
  var body: some View {
    HStack(spacing: 10) {
      ProgressView().controlSize(.small).tint(Theme.textDim)
      Text("正在回复…").font(.system(size: 15.5)).foregroundStyle(Theme.textDim)
      Button(action: stop) {
        Image(systemName: "stop.circle").font(.system(size: 19)).foregroundStyle(Theme.textDim).frame(width: 44, height: 44).contentShape(Rectangle())
      }.buttonStyle(PressFade(to: 0.72)).accessibilityLabel("停止回复")
    }.frame(minHeight: 44)
  }
}

private struct ToolCard: View {
  var tool: ChatLog.Tool
  var actions: ChatActions
  @State private var open = false
  @Environment(\.chatScale) private var scale

  var body: some View {
    let output = tool.fullOutput ?? tool.result ?? ""
    VStack(alignment: .leading, spacing: 6) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 8) {
          Circle().fill(tool.state == "running" ? Theme.warn : tool.state == "failed" ? Theme.danger : Theme.success).frame(width: 7, height: 7)
          Text(tool.tool).font(.system(size: 13 * scale, weight: .semibold)).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
          if let diff = tool.diff { Text("+\(diff.additions) −\(diff.deletions)").font(.system(size: 11 * scale)).monospacedDigit().foregroundStyle(Theme.success) }
          Text((tool.state == "running" ? "运行中" : tool.state == "failed" ? "失败" : "完成") + (output.isEmpty ? "" : open ? " ▾" : " ▸")).font(.system(size: 11 * scale)).foregroundStyle(Theme.textFaint)
        }
        if !tool.input.isEmpty {
          Text(tool.input).font(.custom("Menlo", size: 12 * scale)).lineHeight(.exact(points: 18 * scale)).foregroundStyle(Theme.textDim).lineLimit(open ? nil : 2)
            .frame(maxWidth: .infinity, alignment: .leading).offset(y: 1.5)
        }
      }
      .contentShape(Rectangle())
      .onTapGesture {
        open.toggle()
        // The whole output is fetched only when it is looked at.
        if open, tool.hasMore, tool.fullOutput == nil { actions.output(tool.callId) }
      }
      .onLongPressGesture(minimumDuration: 0.35) { actions.copy([tool.tool, tool.input, output].joined(separator: "\n"), "工具卡片") }
      .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityHint("点按展开，长按复制")
      if let diff = tool.diff { DiffView(diff) }
      if open, !output.isEmpty {
        Rectangle().fill(Theme.border).frame(height: Theme.hairline)
        ScrollView(.horizontal, showsIndicators: false) {
          Text(output).font(.custom("Menlo", size: 12 * scale)).lineHeight(.exact(points: 18 * scale)).foregroundStyle(Theme.textDim).textSelection(.enabled).padding(.top, 2)
        }
      }
      if open, tool.hasMore, tool.fullOutput == nil {
        HStack(spacing: 7) { ProgressView().controlSize(.small); Text("正在拉取完整输出…").font(.system(size: 11 * scale)).foregroundStyle(Theme.textFaint) }.padding(.top, 2)
      }
      if open, tool.outputTruncated { Text("完整输出因大小限制已截断").font(.system(size: 10.5 * scale)).foregroundStyle(Theme.warn).padding(.top, 1) }
    }
    .padding(.horizontal, 13).padding(.vertical, 11 + Theme.hairline)
    .frame(maxWidth: .infinity, alignment: .leading)
    .card(15)
  }
}

private struct PermissionCard: View {
  var permission: ChatLog.Permission
  var actions: ChatActions
  @Environment(\.chatScale) private var scale

  var body: some View {
    if let auto = permission.auto {
      // Low-key but visible: it did not wait for the user, and must still be found when looking back.
      Text("自动放行 · \(permission.summary.isEmpty ? permission.action : permission.summary)\(auto == "yolo" ? "(YOLO)" : "")")
        .font(.system(size: 11 * scale)).lineSpacing(2).foregroundStyle(Theme.textDim).lineLimit(2)
        .padding(.horizontal, 10).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.textFaint).frame(width: 2) }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 8).padding(.vertical, 2)
    } else {
      let resolved = permission.resolved
      VStack(alignment: .leading, spacing: 10) {
        HStack(alignment: .top, spacing: 10) {
          Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 16)).foregroundStyle(Theme.warn)
          VStack(alignment: .leading, spacing: 2) {
            Text("需要你的批准").font(.system(size: 11 * scale, weight: .bold)).foregroundStyle(Theme.warn)
            Text(permission.summary.isEmpty ? permission.action : permission.summary).font(.system(size: 14 * scale, weight: .semibold)).lineHeight(.exact(points: 20 * scale)).foregroundStyle(Theme.text)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        if !permission.summary.isEmpty, permission.summary != permission.action { Text(permission.action).font(.custom("Menlo", size: 12 * scale)).foregroundStyle(Theme.warn) }
        if let diff = permission.diff { DiffView(diff) } else {
          ForEach(Array(permission.resources.enumerated()), id: \.offset) { _, resource in
            Text(resource).font(.custom("Menlo", size: 12 * scale)).lineSpacing(3).foregroundStyle(Theme.text).lineLimit(4)
              .padding(9).frame(maxWidth: .infinity, alignment: .leading).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          }
        }
        if let resolved {
          Text(resolved == "always" ? "已始终允许" : resolved == "reject" ? "已拒绝" : "已允许一次").font(.system(size: 12 * scale, weight: .medium)).foregroundStyle(Theme.textDim)
        } else {
          VStack(spacing: 8) {
            HStack(spacing: 8) {
              Button { Haptics.warning(); actions.permission(permission.reqId, "reject") } label: {
                Text("拒绝").font(.system(size: 13 * scale, weight: .semibold)).foregroundStyle(Theme.danger).frame(maxWidth: .infinity).padding(.vertical, 11)
                  .background(Theme.dangerBg, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
              }
              Button { Haptics.medium(); actions.permission(permission.reqId, "once") } label: {
                Text("允许一次").font(.system(size: 13 * scale, weight: .semibold)).foregroundStyle(Theme.onAccent).frame(maxWidth: .infinity).padding(.vertical, 11)
                  .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
              }
            }
            Button { Haptics.medium(); actions.permission(permission.reqId, "always") } label: {
              Text("始终允许此类操作").font(.system(size: 12 * scale, weight: .medium)).foregroundStyle(Theme.warn).frame(maxWidth: .infinity).padding(.vertical, 10)
                .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.warn, lineWidth: Theme.hairline) }
            }
          }.buttonStyle(PressFade(to: 0.72)).padding(.top, 2)
        }
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Theme.warnBg, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
      .overlay { RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(resolved == nil ? Theme.warn : Theme.border, lineWidth: 1) }
      .opacity(resolved == nil ? 1 : 0.58)
    }
  }
}

private struct QuestionCard: View {
  var question: ChatLog.Question
  var actions: ChatActions
  @State private var chosen: [String: [String]] = [:]
  @State private var other: [String: String] = [:]
  @State private var previews: Set<String> = []
  @Environment(\.chatScale) private var scale

  var body: some View {
    let resolved = !question.isOpen
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 9) {
        Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 14.5)).foregroundStyle(Theme.accent)
        VStack(alignment: .leading, spacing: 1) {
          Text("Agent 需要你的回答").font(.system(size: 11 * scale, weight: .bold)).foregroundStyle(Theme.accent)
          Text("回答后会自动继续当前任务").font(.system(size: 10 * scale)).foregroundStyle(Theme.textFaint)
        }
      }
      ForEach(question.questions) { item in
        VStack(alignment: .leading, spacing: 8) {
          if !item.header.isEmpty { Text(item.header).font(.system(size: 10 * scale, weight: .semibold)).foregroundStyle(Theme.textDim) }
          Text(item.question).font(.system(size: 14 * scale, weight: .semibold)).lineHeight(.exact(points: 20 * scale)).foregroundStyle(Theme.text).offset(y: 1)
          if resolved {
            let answer = question.answers?.first { $0.questionId == item.id }?.values.joined(separator: "、") ?? ""
            Text(question.cancelled ? "已取消" : answer.isEmpty ? "已回答" : answer).font(.system(size: 12 * scale)).foregroundStyle(Theme.success).textSelection(.enabled)
              .padding(.horizontal, 9).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
              .background(Theme.successBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          } else {
            VStack(spacing: 7) { ForEach(item.options, id: \.label) { option(item, $0) } }
            if item.allowOther {
              let text = Binding(get: { other[item.id] ?? "" }, set: { other[item.id] = $0 })
              Group {
                if item.secret == true { SecureField("", text: text, prompt: Text("其他答案…").foregroundStyle(Theme.textFaint)) }
                else { TextField("", text: text, prompt: Text("其他答案…").foregroundStyle(Theme.textFaint), axis: .vertical).lineLimit(1...4) }
              }
              .font(.system(size: 12.5 * scale)).foregroundStyle(Theme.text).autocorrectionDisabled().textInputAutocapitalization(.never).offset(y: -2)
              .padding(.horizontal, 10).padding(.vertical, 9).frame(minHeight: 38)
              .background(Theme.bg, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
              .accessibilityLabel("其他答案")
            }
          }
        }
      }
      if !resolved {
        HStack(spacing: 8) {
          Spacer(minLength: 0)
          Button { actions.question(question.reqId, [], true) } label: {
            Text("取消").font(.system(size: 12 * scale, weight: .semibold)).foregroundStyle(Theme.textDim).padding(.horizontal, 13).padding(.vertical, 9)
          }
          Button { Haptics.medium(); actions.question(question.reqId, answers, false) } label: {
            Text("提交回答").font(.system(size: 12 * scale, weight: .bold)).foregroundStyle(Theme.onAccent).padding(.horizontal, 15).padding(.vertical, 9)
              .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
          }.disabled(!complete).opacity(complete ? 1 : 0.38)
        }.buttonStyle(PressFade(to: 0.72))
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(resolved ? Theme.border : Theme.accentDim, lineWidth: 1) }
    .opacity(resolved ? 0.68 : 1)
  }

  private func option(_ item: AgentQuestion, _ option: AgentQuestion.Option) -> some View {
    let on = chosen[item.id]?.contains(option.label) == true, key = item.id + "\u{0}" + option.label, shown = previews.contains(key)
    return VStack(alignment: .leading, spacing: 0) {
      Button {
        Haptics.select()
        if item.multiSelect { if on { chosen[item.id]?.removeAll { $0 == option.label } } else { chosen[item.id, default: []].append(option.label) } } else { chosen[item.id] = [option.label] }
      } label: {
        HStack(alignment: .top, spacing: 9) {
          Circle().strokeBorder(on ? Theme.accent : Theme.textFaint, lineWidth: on ? 4 : 1).frame(width: 14, height: 14).padding(.top, 2)
          VStack(alignment: .leading, spacing: 2) {
            Text(option.label).font(.system(size: 12.5 * scale, weight: .medium)).foregroundStyle(Theme.text)
            if let more = option.description, !more.isEmpty { Text(more).font(.system(size: 11 * scale)).lineHeight(.exact(points: 16 * scale)).foregroundStyle(Theme.textDim).multilineTextAlignment(.leading) }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(9).contentShape(Rectangle())
      }
      .buttonStyle(PressFade(to: 0.72))
      .accessibilityAddTraits(on ? [.isSelected] : [])
      if let preview = option.preview, !preview.isEmpty {
        Button { if shown { previews.remove(key) } else { previews.insert(key) } } label: {
          HStack(spacing: 4) {
            Image(systemName: shown ? "chevron.down" : "chevron.right").font(.system(size: 11)).foregroundStyle(Theme.accent)
            Text(shown ? "收起预览" : "查看预览").font(.system(size: 10.5 * scale, weight: .semibold)).foregroundStyle(Theme.accent)
          }.padding(.vertical, 3).padding(.trailing, 5)
        }
        .buttonStyle(PressFade(to: 0.72)).padding(.leading, 32).padding(.top, -3).padding(.bottom, 8)
        .accessibilityLabel("\(shown ? "收起" : "查看")\(option.label) 的预览")
        if shown {
          MarkdownView(text: Self.readable(preview), size: 15 * scale).padding(9).padding(.leading, 2)
            .background(Theme.bg)
            .overlay(alignment: .leading) { Rectangle().fill(Theme.accentDim).frame(width: 2) }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .padding(.horizontal, 9).padding(.bottom, 9)
        }
      }
    }
    .background(on ? Theme.accentBg : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(on ? Theme.accent : Theme.border, lineWidth: Theme.hairline) }
  }

  /// A preview may be HTML: its tags are taken away and what it says is kept.
  private static func readable(_ source: String) -> String {
    guard source.contains(/<\/?[A-Za-z][^>]*>/) else { return source }
    return source.replacing(/\r\n?/, with: "\n")
      .replacing(/(?i)<(?:br|\/p|\/div|\/section|\/article|\/h[1-6]|\/li|\/tr|\/(?:td|th)|\/pre)\b[^>]*>/, with: "\n")
      .replacing(/(?i)<li\b[^>]*>/, with: "- ").replacing(/<[^>]*>/, with: "")
      .replacing(/(?i)&nbsp;/, with: " ").replacing(/(?i)&amp;/, with: "&").replacing(/(?i)&lt;/, with: "<").replacing(/(?i)&gt;/, with: ">")
      .replacing(/(?i)&quot;/, with: "\"").replacing(/(?i)&#39;|&apos;/, with: "'").replacing(/\n{3,}/, with: "\n\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var answers: [QuestionAnswer] {
    question.questions.map { item in
      var values = chosen[item.id] ?? []
      if let text = other[item.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { values.append(text) }
      return QuestionAnswer(questionId: item.id, values: values)
    }
  }
  private var complete: Bool { answers.allSatisfy { !$0.values.isEmpty } }
}

private struct SubagentCard: View {
  var subagent: SubagentInfo
  var actions: ChatActions
  @Environment(\.chatScale) private var scale
  var body: some View {
    let active = subagent.status == "running" || subagent.status == "starting"
    Button { actions.subagent(subagent.id) } label: {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          HStack(spacing: 6) {
            Circle().fill(active ? Theme.accent : Theme.textFaint).frame(width: 8, height: 8)
            Text(subagent.name).font(.system(size: 12 * scale, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
          }
          .padding(.horizontal, 9).padding(.vertical, 5)
          .background(active ? Theme.accentBg : Theme.surfaceRaised, in: Capsule())
          .overlay { Capsule().strokeBorder(active ? Theme.accent : Theme.border, lineWidth: Theme.hairline) }
          if let role = subagent.role, !role.isEmpty, role != subagent.name { Text(role).font(.system(size: 10 * scale)).foregroundStyle(Theme.textFaint).lineLimit(1) }
          Spacer(minLength: 0)
          Text(SubagentWords.state(subagent.status)).font(.system(size: 10 * scale)).foregroundStyle(active ? Theme.accent : Theme.textFaint)
          Image(systemName: "chevron.right").font(.system(size: 13.5)).foregroundStyle(Theme.textFaint)
        }
        if let text = [subagent.preview, subagent.task].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
          Text(text).font(.system(size: 11 * scale)).lineSpacing(2).foregroundStyle(Theme.textDim).lineLimit(2).multilineTextAlignment(.leading)
        }
      }
      .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
      .card()
    }
    .buttonStyle(PressFade(to: 0.72)).accessibilityLabel("查看子 Agent \(subagent.name)")
  }
}

enum SubagentWords {
  /// On a card of the conversation.
  static func state(_ status: String) -> String { ["starting": "启动中", "running": "工作中", "waiting_input": "等待回答", "idle": "可对话", "completed": "已完成", "failed": "失败", "stopped": "已停止"][status] ?? status }
  /// In the header and on the rail.
  static func short(_ status: String) -> String { status == "waiting_input" ? "待回答" : state(status) }
}

private struct TrajectoryCard: View {
  var record: ChatLog.Trajectory
  @State private var open = false
  @Environment(\.chatScale) private var scale
  var body: some View {
    let tint = record.phase == "failed" ? Theme.danger : record.phase == "running" ? Theme.accent : record.phase == "info" ? Theme.warn : Theme.success
    let symbol = record.phase == "failed" ? "exclamationmark.triangle.fill" : record.phase == "running" ? "arrow.clockwise" : record.phase == "info" ? "ellipsis.circle" : "checkmark.circle.fill"
    let metrics = [record.durationMs.map { $0 < 1000 ? "\($0) ms" : String(format: $0 < 10_000 ? "%.1f s" : "%.0f s", Double($0) / 1000) }, record.inputTokens.map { "\($0) in" }, record.outputTokens.map { "\($0) out" }].compactMap { $0 }.joined(separator: " · ")
    HStack(spacing: 9) {
      Rectangle().fill(tint).frame(width: 3)
      Image(systemName: symbol).font(.system(size: 16.5)).foregroundStyle(tint).frame(width: 22)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          Text(record.title).font(.system(size: 12.5 * scale, weight: .bold)).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
          if !metrics.isEmpty { Text(metrics).font(.custom("Menlo", size: 9.5 * scale)).foregroundStyle(Theme.textFaint) }
        }
        if let detail = record.detail, !detail.isEmpty { Text(detail).font(.system(size: 11 * scale)).lineSpacing(2).foregroundStyle(Theme.textDim).lineLimit(open ? nil : 2) }
      }.padding(.vertical, 9)
      if record.detail?.isEmpty == false { Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 12.5)).foregroundStyle(Theme.textFaint) }
    }
    .padding(.trailing, 11).frame(minHeight: 50)
    .background(Theme.surface)
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    .contentShape(Rectangle())
    .onTapGesture { if record.detail?.isEmpty == false { open.toggle() } }
  }
}

private struct ErrorCard: View {
  var message: String
  var actions: ChatActions
  @Environment(\.chatScale) private var scale
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(message.isEmpty ? "agent 出错了" : message).font(.system(size: 13 * scale)).lineHeight(.exact(points: 19 * scale)).foregroundStyle(Theme.danger).textSelection(.enabled)
      Button("重发上一条", action: actions.resend).buttonStyle(PressFade()).font(.system(size: 12 * scale, weight: .semibold)).foregroundStyle(Theme.accent)
    }
    .padding(11).frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.dangerBg, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }
}

/// What a turn changed: the files, and each one's patch on demand.
private struct ChangesCard: View {
  var files: [FileDiff]
  var actions: ChatActions
  var root: String?
  @State private var open = false
  @State private var shown: String?
  @Environment(\.chatScale) private var scale
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button { open.toggle() } label: {
        HStack(spacing: 7) {
          Image(systemName: "doc.on.doc").font(.system(size: 14.5)).foregroundStyle(Theme.success)
            .frame(width: 25, height: 25).background(Theme.successBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
          Text("本轮改动").font(.system(size: 12.5 * scale, weight: .semibold)).foregroundStyle(Theme.text)
          Text("\(files.count) 个文件").font(.system(size: 10.5 * scale)).foregroundStyle(Theme.textDim).frame(maxWidth: .infinity, alignment: .leading)
          Text("+\(files.reduce(0) { $0 + $1.additions })").font(.system(size: 11 * scale)).monospacedDigit().foregroundStyle(Theme.success)
          Text("−\(files.reduce(0) { $0 + $1.deletions })").font(.system(size: 11 * scale)).monospacedDigit().foregroundStyle(Theme.danger)
          Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 12.5)).foregroundStyle(Theme.textFaint)
        }.padding(.horizontal, 10).padding(.vertical, 7).frame(minHeight: 42)
      }.buttonStyle(PressFade(to: 0.72))
      if open {
        Rectangle().fill(Theme.border).frame(height: Theme.hairline)
        VStack(alignment: .leading, spacing: 0) {
          ForEach(files, id: \.path) { file in
            let path = root.flatMap { ResultFiles.path(file.path, root: $0, explicit: true) } ?? file.path
            Button { actions.file(path) } label: {
              HStack(spacing: 7) {
                Text(path).font(.custom("Menlo", size: 10.5 * scale)).foregroundStyle(Theme.accent).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                Text("+\(file.additions)").font(.system(size: 9.5 * scale)).foregroundStyle(Theme.success)
                Text("−\(file.deletions)").font(.system(size: 9.5 * scale)).foregroundStyle(Theme.danger)
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(Theme.textFaint)
              }.padding(.horizontal, 4).frame(minHeight: 34)
            }.buttonStyle(PressFade(to: 0.72)).accessibilityLabel("预览 \(path)")
            Rectangle().fill(Theme.border).frame(height: Theme.hairline)
            if !file.patch.isEmpty {
              Button { shown = shown == file.path ? nil : file.path } label: {
                Text(shown == file.path ? "收起改动" : "查看改动").font(.system(size: 12 * scale)).foregroundStyle(Theme.accent).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading).padding(.horizontal, 4)
              }.buttonStyle(PressFade(to: 0.72)).accessibilityLabel("查看 \(path) 的改动")
              Rectangle().fill(Theme.border).frame(height: Theme.hairline)
              if shown == file.path { DiffView(file).padding(.vertical, 6) }
            }
          }
        }.padding(.horizontal, 9).padding(.bottom, 8)
      }
    }
    .card(Theme.Radius.md, border: Theme.success)
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }
}
