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
}

struct ChatRowView: View {
  var row: ChatLog.Row
  var size: Double
  var actions: ChatActions
  var live: Bool
  /// The project's folder, when the files an answer names are listed under it: for Codex.
  var root: String?

  var body: some View {
    switch row {
    case .item(let item): ChatItemView(item: item, size: size, actions: actions, live: live, root: root)
    case .group(_, let items, let done, _): GroupView(items: items, done: done, turn: row.isTurn, size: size, actions: actions)
    }
  }
}

/// A message that was sent and has not come back from the computer yet.
struct SendingBubble: View {
  var message: ChatFeed.Sending
  var online: Bool
  var size: Double
  var body: some View {
    VStack(alignment: .trailing, spacing: 3) {
      Text(message.text.isEmpty ? "\(message.pictures) 张图片" : message.text).font(.system(size: size)).padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 18, style: .continuous)).opacity(0.55)
      Text(online ? "发送中…" : "等待连接…").font(.caption2).foregroundStyle(.tertiary)
    }
    .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
  }
}

/// Finished steps, folded into one line.
private struct GroupView: View {
  var items: [ChatLog.Item]
  var done: Bool
  /// One turn of Codex, and not a run of steps.
  var turn = false
  var size: Double
  var actions: ChatActions
  @State private var open = false
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button { withAnimation(.snappy) { open.toggle() } } label: {
        HStack(spacing: 6) {
          if !done { ProgressView().controlSize(.mini) } else { Image(systemName: "checkmark.circle").foregroundStyle(.secondary) }
          Text(!done ? "正在执行 · \(items.count) 项" : turn ? "执行过程 · \(items.count) 项" : "已完成 \(items.count) 项操作").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
          Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
        }
      }.buttonStyle(.plain)
      if open || !done { ForEach(items) { ChatItemView(item: $0, size: size, actions: actions, live: false) } }
    }
  }
}

private struct ChatItemView: View {
  var item: ChatLog.Item
  var size: Double
  var actions: ChatActions
  var live: Bool
  var root: String?

  var body: some View {
    switch item.body {
    case .user(let text, let attachments): UserBubble(text: text, attachments: attachments, msgId: item.msgId ?? "", size: size, actions: actions)
    case .assistant(let reply): ReplyView(reply: reply, size: size, actions: actions, live: live, files: root.map { reply.done && !reply.text.isEmpty ? ResultFiles.named(in: reply.text, root: $0) : [] } ?? [])
    case .tool(let tool): ToolCard(tool: tool, size: size, actions: actions)
    case .permission(let permission): PermissionCard(permission: permission, actions: actions)
    case .question(let question): QuestionCard(question: question, actions: actions)
    case .subagent(let subagent):
      Button { actions.subagent(subagent.id) } label: {
        HStack(spacing: 10) {
          Image(systemName: "person.2").foregroundStyle(.tint)
          VStack(alignment: .leading, spacing: 2) {
            Text(subagent.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            if let text = subagent.preview ?? subagent.task { Text(text).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
          }
          Spacer()
          if subagent.isLive { ProgressView().controlSize(.mini) }
          Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
        }.card()
      }.buttonStyle(.plain)
    case .trajectory(let record):
      HStack(spacing: 6) {
        Image(systemName: record.phase == "failed" ? "xmark.circle" : record.phase == "running" ? "circle.dotted" : "circle.fill").font(.system(size: 7)).foregroundStyle(record.phase == "failed" ? .red : .secondary)
        Text(record.title).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        if let ms = record.durationMs { Text(ms < 1000 ? "\(ms) ms" : String(format: "%.1f 秒", Double(ms) / 1000)).font(.caption2).foregroundStyle(.tertiary) }
      }
    case .changes(_, let files): ChangesCard(files: files, actions: actions)
    case .turnEnd: EmptyView()
    case .error(let message):
      VStack(alignment: .leading, spacing: 8) {
        Label(message.isEmpty ? "agent 出错了" : message, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.red)
        Button("重发上一条", action: actions.resend).font(.footnote.weight(.medium))
      }.card(tint: .red)
    }
  }
}

private extension View {
  func card(tint: Color? = nil) -> some View {
    padding(12).frame(maxWidth: .infinity, alignment: .leading)
      .background(tint.map { AnyShapeStyle($0.opacity(0.08)) } ?? AnyShapeStyle(Color(.secondarySystemBackground)), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }
}

private struct UserBubble: View {
  var text: String
  var attachments: [UserAttachment]
  var msgId: String
  var size: Double
  var actions: ChatActions
  var body: some View {
    VStack(alignment: .trailing, spacing: 6) {
      if !attachments.isEmpty {
        HStack(spacing: 6) { ForEach(attachments) { Thumb(msgId: msgId, attachment: $0, actions: actions) } }
      }
      if !text.isEmpty {
        Text(text).font(.system(size: size)).textSelection(.enabled).padding(.horizontal, 14).padding(.vertical, 9)
          .background(Color.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
      }
    }
    .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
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
        if let image { Image(uiImage: image).resizable().scaledToFill() }
        else if failed { Button { failed = false; attempt += 1 } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("重试加载图片") }
        else { ProgressView() }
      }
      .frame(width: 84, height: 84).background(.quaternary).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .task(id: attempt) { image = await actions.picture(msgId, attachment.id); failed = image == nil }
    }
  }
}

private struct ReplyView: View {
  var reply: ChatLog.Reply
  var size: Double
  var actions: ChatActions
  var live: Bool
  /// The files the answer names: what the turn made.
  var files: [String] = []
  @State private var thinking = false
  @State private var selecting = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if !reply.reasoning.isEmpty {
        Button { withAnimation(.snappy) { thinking.toggle() } } label: {
          HStack(spacing: 5) {
            Image(systemName: "brain").font(.caption)
            Text("思考过程").font(.footnote.weight(.medium))
            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).rotationEffect(.degrees(thinking ? 90 : 0))
          }.foregroundStyle(.secondary)
        }.buttonStyle(.plain)
        if thinking { Text(reply.reasoning).font(.system(size: size * 0.9)).foregroundStyle(.secondary).textSelection(.enabled).padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2) } }
      }
      if !reply.text.isEmpty {
        MarkdownView(text: reply.text, size: size, file: actions.file)
          .contextMenu {
            Button("复制全文", systemImage: "doc.on.doc") { UIPasteboard.general.string = reply.text; Haptics.success() }
            Button("选择复制", systemImage: "text.cursor") { selecting = true }
          }
      } else if live, reply.reasoning.isEmpty { ProgressView().controlSize(.small) }
      if !files.isEmpty {
        Text("文件产出 · \(files.count)").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
        ForEach(files, id: \.self) { path in
          Button { actions.file(path) } label: {
            HStack(spacing: 6) {
              Image(systemName: "doc.text").font(.caption).foregroundStyle(.tint)
              Text(path).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
              Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }.contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
      }
      if reply.done, let note = footer { Text(note).font(.caption2).foregroundStyle(.tertiary) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .sheet(isPresented: $selecting) {
      NavigationStack {
        ScrollView { Text(reply.text).font(.system(size: size)).textSelection(.enabled).padding().frame(maxWidth: .infinity, alignment: .leading) }
          .navigationTitle("选择复制").navigationBarTitleDisplayMode(.inline)
          .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { selecting = false } } }
      }
    }
  }

  /// How the turn ended when that is worth saying, and what it used.
  private var footer: String? {
    var parts: [String] = []
    if let finish = reply.finish, !["end_turn", "stop", "completed", "success", ""].contains(finish) { parts.append(finish == "interrupted" || finish == "cancelled" ? "已中断" : finish == "max_tokens" || finish == "length" ? "达到长度上限" : finish) }
    if let input = reply.inputTokens, let output = reply.outputTokens, input + output > 0 { parts.append("↑\(Words.tokens(input)) ↓\(Words.tokens(output))") }
    if let cost = reply.costUsd, cost > 0 { parts.append(String(format: "$%.4f", cost)) }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}

private struct ToolCard: View {
  var tool: ChatLog.Tool
  var size: Double
  var actions: ChatActions
  @State private var open = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button { withAnimation(.snappy) { open.toggle() } } label: {
        HStack(spacing: 8) {
          Group {
            if tool.state == "running" { ProgressView().controlSize(.mini) }
            else { Image(systemName: tool.state == "failed" ? "xmark.circle.fill" : "checkmark.circle.fill").foregroundStyle(tool.state == "failed" ? .red : .green) }
          }.frame(width: 18)
          Text(tool.tool).font(.footnote.weight(.semibold)).foregroundStyle(.primary)
          Text(tool.input.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
          Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
        }.contentShape(Rectangle())
      }.buttonStyle(.plain)
      if open {
        if !tool.input.isEmpty { Text(tool.input).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled) }
        if let diff = tool.diff { DiffView(patch: diff.patch) }
        if let output = tool.fullOutput ?? tool.result, !output.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) { Text(output).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled) }.frame(maxHeight: 320)
        }
        if tool.outputTruncated { Text("输出太长，只显示了前面的部分。").font(.caption2).foregroundStyle(.tertiary) }
        if tool.hasMore, tool.fullOutput == nil { Button("查看完整输出") { actions.output(tool.callId) }.font(.footnote.weight(.medium)) }
      }
    }
    .card()
    .contextMenu { Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = [tool.input, tool.fullOutput ?? tool.result ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n"); Haptics.success() } }
  }
}

private struct PermissionCard: View {
  var permission: ChatLog.Permission
  var actions: ChatActions
  var body: some View {
    if permission.isOpen {
      VStack(alignment: .leading, spacing: 10) {
        Label("需要你的许可", systemImage: "hand.raised.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
        Text(permission.action).font(.footnote.weight(.semibold))
        if !permission.summary.isEmpty { Text(permission.summary).font(.system(size: 13, design: .monospaced)).textSelection(.enabled) }
        ForEach(permission.resources, id: \.self) { Text($0).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2) }
        if let diff = permission.diff { DiffView(patch: diff.patch) }
        HStack(spacing: 8) {
          Button("拒绝", role: .destructive) { Haptics.warning(); actions.permission(permission.reqId, "reject") }.buttonStyle(.bordered)
          Spacer()
          Button("始终允许此类操作") { Haptics.medium(); actions.permission(permission.reqId, "always") }.buttonStyle(.bordered)
          Button("允许一次") { Haptics.medium(); actions.permission(permission.reqId, "once") }.buttonStyle(.borderedProminent)
        }.font(.footnote.weight(.medium)).controlSize(.small)
      }.card(tint: .orange)
    } else {
      let rejected = permission.resolved == "reject"
      HStack(spacing: 6) {
        Image(systemName: rejected ? "hand.raised.slash" : "checkmark.shield").font(.caption)
        Text((permission.auto != nil ? "自动允许 · " : rejected ? "已拒绝 · " : "已允许 · ") + permission.action + (permission.summary.isEmpty ? "" : "  " + permission.summary)).font(.footnote).lineLimit(1)
      }.foregroundStyle(rejected ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
    }
  }
}

private struct QuestionCard: View {
  var question: ChatLog.Question
  var actions: ChatActions
  @State private var chosen: [String: Set<String>] = [:]
  @State private var other: [String: String] = [:]

  var body: some View {
    if question.isOpen {
      VStack(alignment: .leading, spacing: 12) {
        ForEach(question.questions) { item in
          VStack(alignment: .leading, spacing: 8) {
            if !item.header.isEmpty { Text(item.header).font(.caption.weight(.semibold)).foregroundStyle(.blue) }
            Text(item.question).font(.subheadline.weight(.medium))
            ForEach(item.options, id: \.label) { option in
              let on = chosen[item.id]?.contains(option.label) == true
              Button {
                Haptics.select()
                if item.multiSelect { if on { chosen[item.id]?.remove(option.label) } else { chosen[item.id, default: []].insert(option.label) } } else { chosen[item.id] = [option.label] }
              } label: {
                HStack(alignment: .top, spacing: 8) {
                  Image(systemName: on ? (item.multiSelect ? "checkmark.square.fill" : "largecircle.fill.circle") : (item.multiSelect ? "square" : "circle")).foregroundStyle(on ? Color.accent : .secondary)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(option.label).font(.subheadline).foregroundStyle(.primary)
                    if let more = option.description, !more.isEmpty { Text(more).font(.footnote).foregroundStyle(.secondary) }
                  }
                  Spacer(minLength: 0)
                }.contentShape(Rectangle())
              }.buttonStyle(.plain)
            }
            if item.allowOther || item.options.isEmpty {
              let text = Binding(get: { other[item.id] ?? "" }, set: { other[item.id] = $0 })
              Group { if item.secret == true { SecureField("输入内容", text: text) } else { TextField("其他答案", text: text, axis: .vertical) } }.textFieldStyle(.roundedBorder).font(.subheadline)
            }
          }
        }
        HStack {
          Button("跳过") { actions.question(question.reqId, [], true) }.buttonStyle(.bordered)
          Spacer()
          Button("提交") { Haptics.medium(); actions.question(question.reqId, answers, false) }.buttonStyle(.borderedProminent).disabled(!complete)
        }.font(.footnote.weight(.medium)).controlSize(.small)
      }.card(tint: .blue)
    } else {
      HStack(spacing: 6) {
        Image(systemName: "questionmark.bubble").font(.caption)
        Text(question.cancelled ? "已跳过提问" : "已回答：" + (question.answers ?? []).flatMap(\.values).joined(separator: "、")).font(.footnote).lineLimit(2)
      }.foregroundStyle(.secondary)
    }
  }

  private var answers: [QuestionAnswer] {
    question.questions.map { item in
      var values = item.options.map(\.label).filter { chosen[item.id]?.contains($0) == true }
      if let text = other[item.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { values.append(text) }
      return QuestionAnswer(questionId: item.id, values: values)
    }
  }
  private var complete: Bool { answers.allSatisfy { !$0.values.isEmpty } }
}

private struct ChangesCard: View {
  var files: [FileDiff]
  var actions: ChatActions
  @State private var showing: FileDiff?
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("本轮改动").font(.footnote.weight(.semibold))
        Spacer()
        Text("+\(files.reduce(0) { $0 + $1.additions })").foregroundStyle(.green) + Text("  −\(files.reduce(0) { $0 + $1.deletions })").foregroundStyle(.red)
      }.font(.footnote.monospacedDigit())
      ForEach(files, id: \.path) { file in
        Button { showing = file } label: {
          HStack(spacing: 6) {
            Image(systemName: "doc.text").font(.caption).foregroundStyle(.secondary)
            Text(file.path).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(.primary).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 4)
            Text("+\(file.additions) −\(file.deletions)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }
    .card()
    .sheet(item: Binding(get: { showing.map { Shown(file: $0) } }, set: { showing = $0?.file })) { shown in
      NavigationStack {
        ScrollView { DiffView(patch: shown.file.patch, limit: .max).padding() }
          .navigationTitle(Words.name(shown.file.path)).navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("关闭") { showing = nil } }
            ToolbarItem(placement: .confirmationAction) { Button("打开文件") { showing = nil; actions.file(shown.file.path) } }
          }
      }
    }
  }
  private struct Shown: Identifiable { var file: FileDiff; var id: String { file.path } }
}
