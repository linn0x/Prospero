import PhotosUI
import ProsperoKit
import SwiftUI

/// Where a message is written, as the app before this one drew it: a rounded card with the text on top and, under it,
/// the tools, what will happen to the message, and the button that sends it. Above the card: commands, files, the queue, pictures.
struct Composer: View, Equatable {
  var computer: Computer
  var sid: String
  var session: WireSession?
  /// For a subagent: its name. Text only.
  var subagent: String?
  /// The agent runs or waits for the user: a message is queued or steers.
  var busy: Bool
  var send: (String, [Computer.Picture], String?) -> Void
  var settings: () -> Void = {}
  var policy: () -> Void = {}
  @Environment(AppModel.self) private var model
  @State private var text = ""
  @State private var selection: TextSelection?
  @State private var pictures: [Picture] = []
  @State private var picked: [PhotosPickerItem] = []
  @State private var picking = false
  @State private var camera = false
  @State private var tools = false
  /// What to open once the tools sheet is gone: the system refuses a picker while a sheet still leaves.
  @State private var after: (() -> Void)?
  @State private var expanded = false
  /// The keyboard is up, for this field or for another one of the page.
  @State private var keyboard = false
  /// The files that the path being typed after an @ may mean.
  @State private var found: [String]?
  /// The skills that the word being typed after a $ may mean.
  @State private var skills: [Computer.Suggestion]?
  /// Asks where a picture comes from, as the paperclip of the large field does.
  @State private var asking = false
  @State private var full = false
  @FocusState private var focused: Bool

  /// A picture that will be sent, with what is shown of it: decoded once, not each time the page is drawn.
  struct Picture: Identifiable, Sendable { var id = UUID(); var picture: Computer.Picture; var thumb: UIImage }
  static let most = 6

  /// What it sends with stays the same for one conversation; an answer that streams above it draws the
  /// page thirty times a second and must not draw the field with it.
  nonisolated static func == (a: Composer, b: Composer) -> Bool { a.computer === b.computer && a.sid == b.sid && a.session == b.session && a.subagent == b.subagent && a.busy == b.busy }

  private var plain: Bool { subagent != nil }
  private var archived: Bool { session?.isArchived == true }
  private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var canSend: Bool { !archived && (!trimmed.isEmpty || (!plain && !pictures.isEmpty)) }
  private var size: Double { model.settings.chatSize }

  var body: some View {
    let commands = plain ? [] : Self.commands(session?.agent.rawValue ?? "", text)
    VStack(spacing: 0) {
      if !commands.isEmpty { commandBox(commands) }
      if !plain, Self.partial(text) != nil { fileBox } else if Self.skill(text) != nil { skillBox }
      if !plain, let queue = session?.messageQueue, !queue.isEmpty { queued(queue) }
      if !plain, !pictures.isEmpty { strip }
      card.padding(.horizontal, 12).padding(.top, 6).padding(.bottom, keyboard ? 34 : 0)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboard = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
    }
    .background { Theme.bg.ignoresSafeArea(.all, edges: .bottom) }
    .photosPicker(isPresented: $picking, selection: $picked, maxSelectionCount: max(1, Self.most - pictures.count), matching: .images)
    .onChange(of: picked) { _, items in
      guard !items.isEmpty else { return }
      picked = []
      Task {
        for item in items where pictures.count < Self.most {
          if let data = try? await item.loadTransferable(type: Data.self), let made = await Self.prepare(data) { pictures.append(made) } else { model.say("有图片无法使用") }
        }
      }
    }
    .fullScreenCover(isPresented: $camera) {
      Camera { image in
        guard let image, pictures.count < Self.most else { return }
        Task { if let made = await Self.prepare(image) { pictures.append(made) } }
      }.ignoresSafeArea()
    }
    .sheet(isPresented: $tools, onDismiss: { after?(); after = nil }) { toolSheet }
    .task(id: plain ? nil : Self.partial(text)?.query) {
      guard !plain, let query = Self.partial(text)?.query, computer.isOnline else { found = nil; return }
      found = nil
      try? await Task.sleep(for: .milliseconds(120))
      guard !Task.isCancelled else { return }
      let files = (try? await computer.complete(sid, file: query)) ?? []
      if !Task.isCancelled { found = files }
    }
    .task(id: Self.skill(text)?.query) {
      guard let query = Self.skill(text)?.query, computer.isOnline else { skills = nil; return }
      skills = nil
      try? await Task.sleep(for: .milliseconds(120))
      guard !Task.isCancelled else { return }
      let items = (try? await computer.suggest(sid, skill: query)) ?? []
      if !Task.isCancelled { skills = items }
    }
    .alert("添加图片", isPresented: $asking) {
      Button("从相册选") { pick(library: true) }
      Button("拍一张") { pick(library: false) }
      Button("取消", role: .cancel) {}
    }
    .alert("最多 6 张", isPresented: $full) { Button("OK", role: .cancel) {} } message: { Text("先移除几张再添加。") }
    .onAppear { text = model.draft(sid) }
    .onChange(of: text) { _, now in model.setDraft(sid, now) }
    .onChange(of: sid) { _, now in text = model.draft(now); pictures = [] }
  }

  // MARK: The card

  private var card: some View {
    VStack(spacing: 4) {
      HStack(alignment: .top, spacing: 0) {
        // The old field kept what is typed a little above its placeholder; the field's own prompt moves
        // with the typing, so it stays unseen for VoiceOver and the one that is seen is drawn here.
        TextField("", text: $text, selection: $selection, prompt: Text(placeholder).foregroundStyle(.clear), axis: .vertical)
          .lineLimit(expanded ? 7...9 : 1...6)
          .focused($focused).font(.system(size: size)).lineHeight(.exact(points: (size * 1.5).rounded())).foregroundStyle(Theme.text).tint(Theme.accent)
          .autocorrectionDisabled().textInputAutocapitalization(.never)
          .disabled(archived)
          .padding(.leading, 8).padding(.trailing, 4).padding(.vertical, expanded ? 10 : 6)
          .frame(minHeight: expanded ? min(220, max(160, UIScreen.main.bounds.height * 0.22)) : 38, alignment: expanded ? .top : .center)
          .offset(y: expanded ? -0.5 : -1.5)
          .overlay(alignment: expanded ? .topLeading : .leading) {
            if text.isEmpty {
              Text(placeholder).font(.system(size: size)).lineHeight(.exact(points: (size * 1.5).rounded())).foregroundStyle(Theme.textFaint).lineLimit(1)
                .padding(.leading, 8).padding(.top, expanded ? 10 : 0).offset(y: expanded ? 5 : 3.2)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
          }
          .accessibilityLabel("消息")
        Button {
          expanded.toggle(); focused = true
        } label: {
          Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").font(.system(size: 15.5)).foregroundStyle(Theme.textFaint)
            .frame(width: 30, height: 30).background(expanded ? Theme.surfaceRaised : .clear, in: Circle()).contentShape(Circle().inset(by: -10))
        }
        .buttonStyle(Pressed(shape: Circle())).padding(.top, 2).padding(.trailing, 2)
        .accessibilityLabel(expanded ? "收起输入框" : "放大输入框")
      }
      if expanded { expandedRow } else { row }
    }
    .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 8)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(focused ? Theme.textFaint : Theme.border, lineWidth: Theme.hairline) }
    .shadow(color: .black.opacity(0.05), radius: 5, y: 2)
    .frame(maxWidth: 880)
  }

  private var placeholder: String {
    if let subagent { return "给 \(subagent) 发消息…" }
    if busy { return "排队，或引导当前任务…" }
    return "发消息给 \(session?.agent.rawValue ?? "Agent")…"
  }

  private var row: some View {
    HStack(spacing: 6) {
      Button {
        focused = false
        tools = true
      } label: {
        Image(systemName: "plus").font(.system(size: 17.5, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 34, height: 34).background(Theme.surfaceRaised, in: Circle())
      }.buttonStyle(Pressed(shape: Circle())).accessibilityLabel("添加图片或快捷操作")
      if !plain, let session {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            if let controls = session.agentControls {
              let plan = controls.currentMode == "plan"
              pill(plan ? "Plan 模式" : controls.currentModel.flatMap { $0.split(separator: "/").last.map(String.init) } ?? session.model.flatMap { $0.split(separator: "/").last.map(String.init) } ?? "模型",
                   tone: plan ? .accent : .plain, chevron: true, label: session.agent.rawValue == "deepseek" ? "模型与推理强度" : "模型与 Plan 模式", action: settings)
            }
            let policy = session.approvalPolicy ?? "strict"
            if !session.agent.chatApprovals {
              Text("工具免审批").font(.caption).foregroundStyle(Theme.warn)
            } else {
              pill(Policy.label(policy), tone: policy == "yolo" ? .danger : .plain, label: "审批策略：\(Policy.label(policy))", action: self.policy)
            }
          }.padding(.horizontal, 2)
        }.frame(maxWidth: .infinity)
      } else { Spacer(minLength: 0) }
      if focused { dismissKey }
      if trimmed.isEmpty, pictures.isEmpty { VoiceButton { spoken in text = Speech.append(spoken, to: text) } }
      if busy, !plain, !canSend {
        Button { Haptics.medium(); computer.interrupt(sid) } label: {
          Image(systemName: "stop.circle").font(.system(size: 18)).foregroundStyle(Theme.danger).frame(width: 34, height: 34).background(Theme.dangerBg, in: Circle())
        }.buttonStyle(Shrink()).accessibilityLabel("停止当前任务")
      } else {
        if busy, !plain { steerButton }
        sendButton
      }
    }.padding(.horizontal, 2)
  }

  private var expandedRow: some View {
    VStack(spacing: 4) {
      Rectangle().fill(Theme.border).frame(height: Theme.hairline)
      HStack(spacing: 7) {
        if focused { dismissKey }
        if !plain {
          Button { if pictures.count >= Self.most { full = true } else { asking = true } } label: {
            Image(systemName: "paperclip").font(.system(size: 17.5)).foregroundStyle(Theme.textDim).frame(width: 34, height: 34).background(Theme.surfaceRaised, in: Circle())
          }.buttonStyle(Pressed(shape: Circle())).accessibilityLabel("添加图片")
        }
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 7) {
            ForEach(Self.quick, id: \.label) { tool in
              Button { insert(tool.value, back: tool.back) } label: {
                Text(tool.label).font(.custom("Menlo-Bold", size: 13)).foregroundStyle(Theme.text).padding(.horizontal, 11).frame(minWidth: 54, minHeight: 34).background(Theme.surfaceRaised, in: Capsule())
              }.buttonStyle(Pressed(shape: Capsule())).accessibilityLabel("插入\(tool.label)")
            }
          }.padding(.horizontal, 2)
        }.frame(maxWidth: .infinity)
        VoiceButton { spoken in text = Speech.append(spoken, to: text) }
        if busy, !plain, canSend { steerButton }
        sendButton
      }.padding(.horizontal, 2).frame(minHeight: 40)
    }
  }

  private static let quick: [(label: String, value: String, back: Int)] = [("@ 文件", "@", 0), ("/ 命令", "/", 0), ("$ Skill", "$", 0), ("# 标题", "# ", 0), ("` 代码", "`", 0), ("``` 代码块", "```\n\n```", 4)]

  private var dismissKey: some View {
    Button { focused = false } label: {
      Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.textDim).frame(width: 40, height: 40).background(Theme.surfaceRaised, in: Circle())
    }.buttonStyle(Pressed(shape: Circle())).accessibilityLabel("收起键盘")
  }

  /// While the agent works the arrow queues; this one says it to the agent now.
  private var steerButton: some View {
    Button { deliver("steer") } label: {
      Text("引导").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.warn)
        .padding(.horizontal, 12).frame(height: 34).background(Theme.warnBg, in: Capsule())
    }
    .buttonStyle(Shrink()).accessibilityLabel("发送引导")
  }

  private var sendButton: some View {
    Button { deliver(busy && !plain ? "queue" : nil) } label: {
      Image(systemName: "arrow.up").font(.system(size: 17.5, weight: .semibold)).foregroundStyle(canSend ? Theme.bg : Theme.textFaint)
        .frame(width: 34, height: 34).background(canSend ? Theme.text : Theme.surfaceRaised, in: Circle()).opacity(canSend ? 1 : 0.55)
    }
    .buttonStyle(Shrink()).disabled(!canSend)
    .accessibilityLabel(busy && !plain ? "加入消息队列" : "发送消息")
  }

  private enum Tone { case plain, accent, warn, danger }
  private func pill(_ title: String, tone: Tone, chevron: Bool = false, label: String, action: @escaping () -> Void) -> some View {
    let (ink, ground): (Color, Color) = switch tone {
    case .plain: (Theme.textDim, Theme.surfaceRaised); case .accent: (Theme.accent, Theme.accentBg); case .warn: (Theme.warn, Theme.warnBg); case .danger: (Theme.danger, Theme.dangerBg)
    }
    return Button(action: action) {
      HStack(spacing: 4) {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(ink).lineLimit(1)
        if chevron { Image(systemName: "chevron.down").font(.system(size: 10)).foregroundStyle(tone == .plain ? Theme.textFaint : ink) }
      }
      .padding(.horizontal, 10).padding(.vertical, 4).frame(minHeight: 28).background(ground, in: Capsule()).contentShape(Capsule().inset(by: -6))
    }.buttonStyle(PressFade(to: 0.68)).accessibilityLabel(label)
  }

  private func deliver(_ delivery: String?) {
    guard canSend else { return }
    Haptics.light()
    send(String(trimmed.prefix(100_000)), pictures.map(\.picture), delivery)
    text = ""; pictures = []; expanded = false
  }

  /// Puts text where the cursor is, and the cursor after it, or `back` signs before its end.
  private func insert(_ value: String, back: Int = 0) {
    var at = text.endIndex
    if case .selection(let range)? = selection?.indices, range.upperBound <= text.endIndex, range.lowerBound <= range.upperBound {
      text.replaceSubrange(range, with: value)
      at = text.index(range.lowerBound, offsetBy: value.count, limitedBy: text.endIndex) ?? text.endIndex
    } else { text += value }
    if back > 0 { at = text.index(at, offsetBy: -back, limitedBy: text.startIndex) ?? at }
    focused = true
    let place = at
    // The field takes the new text first; a cursor set at once would be put back at the end.
    Task { selection = TextSelection(insertionPoint: place) }
    Haptics.select()
  }

  // MARK: The sheet behind the plus

  private var toolSheet: some View {
    let replies = busy ? model.settings.busyReplies : model.settings.idleReplies
    return SheetScaffold(title: "快捷输入与附件") {
      if !replies.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("快捷回复").font(.system(size: 12.5, weight: .bold)).foregroundStyle(Theme.textDim)
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
              ForEach(replies, id: \.self) { reply in
                Button { tools = false; Haptics.light(); send(reply, [], busy && !plain ? "queue" : nil) } label: {
                  Text(reply).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.textDim).padding(.horizontal, 14).padding(.vertical, 7).frame(minHeight: 32).background(Theme.surfaceRaised, in: Capsule())
                }.buttonStyle(Pressed(shape: Capsule())).accessibilityLabel("快速发送：\(reply)")
              }
            }.padding(.horizontal, 10).padding(.top, 7).padding(.bottom, 3)
          }.padding(.horizontal, -10)
        }.padding(.bottom, 8)
      }
      if !plain {
        ActionRow(label: "从相册选择图片", detail: "最多添加 \(Self.most) 张截图或照片", symbol: "photo") { after = { pick(library: true) }; tools = false }
        ActionRow(label: "拍照上传", detail: "使用相机拍摄并附加到消息", symbol: "paperclip") { after = { pick(library: false) }; tools = false }
      }
      ActionRow(label: "引用项目文件 (@)", detail: "搜索并关联当前工作区的文件路径", symbol: "folder.fill") { tools = false; insert("@") }
      ActionRow(label: "调用 Skill ($)", detail: "选择当前项目可用的 Agent Skill", symbol: "command") { tools = false; insert("$") }
      ActionRow(label: "斜杠命令 (/)", detail: "切换模型、进入 Plan 或压缩上下文", symbol: "terminal") { tools = false; insert("/") }
    }
  }

  private func pick(library: Bool) {
    guard pictures.count < Self.most else { return model.say("最多添加 \(Self.most) 张图片") }
    if library { picking = true } else if UIImagePickerController.isSourceTypeAvailable(.camera) { camera = true } else { model.say("这台设备没有可用的相机") }
  }

  // MARK: Above the card

  /// The commands the app answers itself, for the agents that have them.
  static func commands(_ agent: String, _ text: String) -> [(cmd: String, desc: String)] {
    let typed = text.trimmingCharacters(in: .whitespaces).lowercased()
    guard typed.hasPrefix("/"), !typed.contains(" "), ["claude", "codex"].contains(agent) else { return [] }
    let all = [("/skills", "浏览并插入可用 Skill"), ("/compact", "压缩上下文"), ("/model", "打开模型与模式设置"), ("/plan", "切换到 Plan 模式")]
    return all.filter { $0.0.hasPrefix(typed) && $0.0 != typed }.map { (cmd: $0.0, desc: $0.1) }
  }

  private func commandBox(_ commands: [(cmd: String, desc: String)]) -> some View {
    VStack(spacing: 3) {
      ForEach(commands, id: \.cmd) { command in
        Button { text = command.cmd == "/skills" ? "$" : command.cmd; focused = true; Haptics.select() } label: {
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(command.cmd).font(.custom("Menlo", size: 14.5)).foregroundStyle(Theme.accent)
            Text(command.desc).font(.system(size: 13.5)).foregroundStyle(Theme.textDim).frame(maxWidth: .infinity, alignment: .leading)
          }.padding(.vertical, 8).padding(.horizontal, 10)
        }.buttonStyle(PressRow(radius: 9, fill: Theme.surfaceRaised))
      }
    }
    .padding(.horizontal, 10).padding(.top, 6).frame(maxWidth: .infinity).background(Theme.surface)
  }

  /// The path that is being typed after an @ at the end of the text, and where the @ is.
  static func partial(_ text: String) -> (start: String.Index, query: String)? {
    if let quoted = text.firstMatch(of: /(?:^|[\s(\[{,])@"([^"\n]*)\z/) { return (text.index(quoted.1.startIndex, offsetBy: -2), String(quoted.1)) }
    if let bare = text.firstMatch(of: /(?:^|[\s(\[{,])@([^\s\])},;]*)\z/) { return (text.index(before: bare.1.startIndex), String(bare.1)) }
    return nil
  }

  /// The word that is being typed after a $ at the end of the text, or after "/skills ", and where it starts.
  static func skill(_ text: String) -> (start: String.Index, query: String)? {
    if let named = text.firstMatch(of: /^\/skills\s+([^\n]*)\z/.ignoresCase()) { return (text.startIndex, String(named.1)) }
    if text.firstMatch(of: /^\/[^\s]*\z/) != nil { return nil }
    if let bare = text.firstMatch(of: /(?:^|[\s(\[{,])\$([A-Za-z0-9._:-]*)\z/) { return (text.index(before: bare.1.startIndex), String(bare.1)) }
    return nil
  }

  /// One tap puts the file in place of what was typed; a folder goes on being completed.
  private var fileBox: some View {
    suggestions("@ 项目文件", count: found?.count) {
      ForEach((found ?? []).prefix(8), id: \.self) { path in
        suggestion("@", ProjectPath.name(path.hasSuffix("/") ? String(path.dropLast()) : path) + (path.hasSuffix("/") ? "/" : ""), path.dropLast().contains("/") ? path : nil, head: true, label: "插入文件 \(path)") {
          guard let start = Self.partial(text)?.start else { return }
          let folder = path.hasSuffix("/"), spaced = path.contains(" ")
          text = String(text[..<start]) + "@" + (spaced ? "\"" : "") + path + (folder ? "" : spaced ? "\" " : " ")
        }
      }
    }
  }

  private var skillBox: some View {
    suggestions("$ Agent Skills", count: skills?.count) {
      ForEach((skills ?? []).prefix(8), id: \.self) { item in
        suggestion("$", item.label, item.detail, skill: true, label: "插入Skill \(item.label)") {
          guard let start = Self.skill(text)?.start else { return }
          text = String(text[..<start]) + "$" + item.value + " "
        }
      }
    }
  }

  private func suggestions<Rows: View>(_ title: String, count: Int?, @ViewBuilder rows: () -> Rows) -> some View {
    VStack(spacing: 4) {
      HStack {
        Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.textDim)
        Spacer()
        if let count { Text("\(count) 项").font(.system(size: 11)).foregroundStyle(Theme.textFaint) } else { ProgressView().controlSize(.small).tint(Theme.textFaint) }
      }.padding(.horizontal, 7).frame(minHeight: 22)
      if count == 0 { Text("没有匹配项").font(.system(size: 13.5)).foregroundStyle(Theme.textFaint).padding(.horizontal, 9).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading) }
      rows()
    }
    .padding(.horizontal, 10).padding(.top, 7).padding(.bottom, 6)
    .background(Theme.surface)
    .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
  }

  private func suggestion(_ sigil: String, _ name: String, _ detail: String?, head: Bool = false, skill: Bool = false, label: String, choose: @escaping () -> Void) -> some View {
    Button { choose(); Haptics.select() } label: {
      HStack(spacing: 9) {
        Text(sigil).font(.custom("Menlo-Bold", size: 14.5)).foregroundStyle(Theme.accent).frame(width: 25, height: 25).background(skill ? Theme.warnBg : Theme.accentBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        VStack(alignment: .leading, spacing: 2) {
          Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
          if let detail, !detail.isEmpty { Text(detail).font(.system(size: 12)).foregroundStyle(Theme.textFaint).lineLimit(1).truncationMode(head ? .head : .tail) }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.padding(.horizontal, 9).padding(.vertical, 5).frame(minHeight: 43)
    }
    .buttonStyle(PressRow(radius: 9, fill: Theme.surfaceRaised))
    .accessibilityLabel(label)
  }

  private var strip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 10) {
        ForEach(Array(pictures.enumerated()), id: \.element.id) { index, picture in
          Image(uiImage: picture.thumb).resizable().scaledToFill().frame(width: 58, height: 58).background(Theme.surfaceRaised).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) {
              Button { pictures.removeAll { $0.id == picture.id } } label: {
                Text("×").font(.system(size: 15.5)).foregroundStyle(Theme.text).frame(width: 18, height: 18).background(Theme.pressed, in: Circle())
                  .padding(2).background(Theme.surface, in: Circle()).frame(width: 44, height: 44, alignment: .topTrailing).contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityLabel("移除第 \(index + 1) 张图片")
            }
        }
      }.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
    }
    .background(Theme.surface)
  }

  /// What waits for the turn to end: up to four are shown.
  private func queued(_ queue: [WireQueued]) -> some View {
    VStack(spacing: 5) {
      HStack {
        Text("待发送 · \(queue.count)").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
        Spacer()
        Text("当前任务结束后自动继续").font(.system(size: 11)).foregroundStyle(Theme.textFaint)
      }
      ForEach(Array(queue.prefix(4).enumerated()), id: \.element.id) { index, item in
        HStack(spacing: 8) {
          Text(item.kind == "guide" ? "引导" : "#\(index + 1)").font(.system(size: 10, weight: .bold)).foregroundStyle(item.kind == "guide" ? Theme.warn : Theme.textDim)
            .padding(.horizontal, 5).padding(.vertical, 2).frame(minWidth: 28).background(item.kind == "guide" ? Theme.warnBg : Theme.accentBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
          if item.internal != true, item.attachmentCount == 0, !item.text.isEmpty {
            // Its pictures could not come back with it, so only plain text is taken back.
            Button { Haptics.select(); computer.unqueue(sid, item.id); text = trimmed.isEmpty ? item.text : item.text + "\n\n" + trimmed; focused = true } label: {
              HStack(spacing: 5) {
                Text(item.text).font(.system(size: 12.5)).foregroundStyle(Theme.textDim).lineLimit(1)
                Image(systemName: "pencil").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.textFaint)
              }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(PressFade(to: 0.68)).accessibilityLabel("取回修改排队消息 \(index + 1)")
          } else {
            Text(item.text.isEmpty ? "\(item.attachmentCount) 张图片" : item.text).font(.system(size: 12.5)).foregroundStyle(Theme.textDim).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          }
          if item.kind == "queue", busy, item.internal != true {
            Button { Haptics.select(); computer.steer(sid, queued: item.id) } label: {
              Text("改为引导").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.warn).padding(.horizontal, 7).padding(.vertical, 4).background(Theme.warnBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous)).contentShape(Rectangle().inset(by: -5))
            }.buttonStyle(PressFade(to: 0.68)).accessibilityLabel("把排队消息 \(index + 1) 改为引导")
          }
          Button { computer.unqueue(sid, item.id) } label: {
            Text("×").font(.system(size: 19)).foregroundStyle(Theme.textFaint).frame(height: 22).contentShape(Rectangle().inset(by: -8))
          }.buttonStyle(PressFade()).accessibilityLabel("取消排队消息 \(index + 1)")
        }
        .padding(.horizontal, 8).frame(minHeight: 30).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
      if queue.count > 4 { Text("另有 \(queue.count - 4) 条").font(.system(size: 11)).foregroundStyle(Theme.textFaint) }
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(Theme.surface)
    .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
  }

  // MARK: Pictures

  /// Makes what is sent and what is shown, away from the main thread.
  static func prepare(_ data: Data) async -> Picture? {
    await Task.detached(priority: .userInitiated) { UIImage(data: data).flatMap(make) }.value
  }
  private static func prepare(_ image: UIImage) async -> Picture? {
    await Task.detached(priority: .userInitiated) { make(image) }.value
  }
  nonisolated private static func make(_ image: UIImage) -> Picture? {
    guard let small = jpeg(image), let thumb = image.preparingThumbnail(of: CGSize(width: 174, height: 174)) ?? UIImage(data: small) else { return nil }
    return Picture(picture: .init(mimeType: "image/jpeg", data: small), thumb: thumb)
  }

  /// JPEG with the long edge at most 1568 points and under 6 MB.
  nonisolated static func jpeg(_ image: UIImage) -> Data? {
    let longest = max(image.size.width, image.size.height) * image.scale, scale = min(1, 1568 / max(1, longest))
    let size = CGSize(width: (image.size.width * image.scale * scale).rounded(), height: (image.size.height * image.scale * scale).rounded())
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1; format.opaque = true
    let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in UIColor.white.setFill(); UIRectFill(CGRect(origin: .zero, size: size)); image.draw(in: CGRect(origin: .zero, size: size)) }
    for quality in [0.85, 0.7, 0.5, 0.3] { if let data = drawn.jpegData(compressionQuality: quality), data.count <= 6 << 20 { return data } }
    return nil
  }
}

enum Policy {
  static func label(_ policy: String) -> String { policy == "strict" ? "逐条批准" : policy == "yolo" ? "YOLO" : "半自动" }
}

/// A round or pill button of the composer: it darkens while pressed.
private struct Pressed<S: Shape>: ButtonStyle {
  var shape: S
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.overlay { if configuration.isPressed { shape.fill(Theme.pressed.opacity(0.6)) } }.contentShape(shape)
  }
}

/// The send and stop buttons shrink a little while pressed.
private struct Shrink: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label.scaleEffect(configuration.isPressed ? 0.93 : 1).contentShape(Circle().inset(by: -6)) }
}

private struct Camera: UIViewControllerRepresentable {
  var taken: (UIImage?) -> Void
  func makeCoordinator() -> Coordinator { Coordinator(taken: taken) }
  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.delegate = context.coordinator
    return picker
  }
  func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    var taken: (UIImage?) -> Void
    init(taken: @escaping (UIImage?) -> Void) { self.taken = taken }
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) { taken(info[.originalImage] as? UIImage); picker.dismiss(animated: true) }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { taken(nil); picker.dismiss(animated: true) }
  }
}
