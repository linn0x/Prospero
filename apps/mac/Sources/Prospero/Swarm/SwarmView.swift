import ProsperoKit
import SwiftUI

struct SwarmView: View {
  @Bindable var room: SwarmRoom
  let model: WindowModel
  let talk: (SessionPane) -> Void
  /// Beside the rest only when there is room for both.
  private static let roster: CGFloat = 220, wide: CGFloat = 760, both: CGFloat = 1080

  private var tab: SwarmRoom.Tab { room.tab ?? (room.detail?.swarm.isBlackboard == true ? .graph : .overview) }

  var body: some View {
    GeometryReader { space in
      if let detail = room.detail {
        let wide = space.size.width >= Self.wide && !detail.members.isEmpty, both = space.size.width >= Self.both
        VStack(spacing: 0) {
          SwarmHeader(room: room, detail: detail, tab: tab, narrow: space.size.width < 620, both: both, controller: controller, headRoom: model.headRoom)
          if let note = room.note { Notice(kind: note.kind, text: note.text) { room.note = nil }.padding(.horizontal, 16).padding(.top, 10) }
          else if let problem = room.problem { Notice(kind: .warning, text: L("Showing the last known state. ", "显示的是上一次读到的状态。") + problem).padding(.horizontal, 16).padding(.top, 10) }
          HStack(spacing: 0) {
            Group {
              if let person = room.person, !both { conversation(person) }
              else {
                switch tab {
                case .overview: SwarmSummaryView(room: room, detail: detail, showsRoster: !wide, controller: controller)
                case .board: SwarmBoard(room: room, detail: detail)
                case .graph: if let board = detail.blackboard { SwarmGraphView(room: room, detail: detail, board: board, narrow: space.size.width < 620) } else { SwarmSummaryView(room: room, detail: detail, showsRoster: !wide, controller: controller) }
                }
              }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if both, let person = room.person {
              Rectangle().fill(Color(Theme.hairline)).frame(width: 1)
              conversation(person, beside: true).frame(width: min(560, space.size.width * 0.42))
            }
            if wide {
              Rectangle().fill(Color(Theme.hairline)).frame(width: 1)
              ScrollView { SwarmRoster(room: room, detail: detail, controller: controller).padding(12) }.frame(width: Self.roster)
            }
          }
        }
        .overlay { if let picture = room.picture { SwarmLightbox(room: room, detail: detail, shown: picture) } }
      } else if let problem = room.problem { Empty(icon: "circle-alert", title: L("The swarm could not be read", "无法读取这个 Swarm"), about: problem).padding(24) }
      else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
    .foregroundStyle(Color(Theme.text)).tint(Color(Theme.accent))
  }
  private var controller: WindowController? { model.app.windows.first { $0.model === model } }

  @ViewBuilder private func conversation(_ person: SwarmRoom.Person, beside: Bool = false) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        PlainIcon(icon: beside ? "x" : "arrow-left", name: L("Back to the swarm", "返回 Swarm")) { room.person = nil }
        let member = room.detail?.members.first { $0.name == person.name }
        if let member { Image(nsImage: Icon.agent(member.agent)).foregroundStyle(Color(Theme.muted)) }
        Text(person.name).font(.ui(size: 13, weight: .semibold)).lineLimit(1)
        if let member { Text(([SwarmWords.state(member.state), member.model].compactMap { $0 } + [(member.workspacePath as NSString).lastPathComponent]).joined(separator: " · ")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1).truncationMode(.middle).help(member.workspacePath) }
        Spacer(minLength: 4)
        Button(L("Open in a Tab", "在标签页中打开")) { model.find(person.session) }.buttonStyle(PillStyle(small: true))
      }.padding(.horizontal, 10).frame(height: 40)
      if let session = model.app.store.sessions[person.session] { MemberTalk(session: session, model: model, shown: talk).id(session.id) }
      else {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity).task(id: person.session) {
          // One that ended may not be among the loaded ones.
          do { if let session = try await model.app.store.client?.session(person.session) { model.app.store.adopt(session) } }
          catch { room.person = nil; room.note = .init(kind: .error, text: describe(error)) }
        }
      }
    }
  }
}

enum SwarmWords {
  static func state(_ state: String) -> String {
    switch state {
    case "working": L("Working", "工作中")
    case "waiting", "idle": L("Waiting", "等待中")
    case "killed": L("Ended", "已结束")
    case "failed": L("Failed", "失败")
    case "open": L("Not started", "未开始")
    case "running": L("Exploring", "探索中")
    case "concluded", "completed": L("Done", "已完成")
    case "abandoned": L("Dropped", "已放弃")
    default: state
    }
  }
  /// Whether a dot says so.
  static func isNews(_ state: String) -> Bool { ["working", "running", "concluded", "failed", "question"].contains(state) }
  static func color(_ state: String) -> NSColor {
    switch state { case "working", "running", "concluded": Theme.green; case "failed": Theme.red; case "question": Theme.yellow; default: Theme.muted }
  }
}

private struct SwarmHeader: View {
  @Bindable var room: SwarmRoom
  let detail: SwarmDetail
  let tab: SwarmRoom.Tab
  let narrow, both: Bool
  let controller: WindowController?
  let headRoom: CGFloat
  var body: some View {
    let swarm = detail.swarm
    HStack(spacing: 12) {
      Segments(value: Binding { room.person == nil || both ? tab : nil } set: { room.tab = $0; if !both { room.person = nil } }, options: tabs).frame(width: CGFloat(tabs.count) * (narrow ? 74 : 86))
      Text((narrow ? "" : room.app.projectName(swarm.workspace) + " · ") + status(swarm)).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1).layoutPriority(-1).help(about(swarm))
      Spacer(minLength: 0)
      if room.busy != nil { ProgressView().controlSize(.small) }
      if swarm.isActive, !swarm.isBlackboard { Button { SwarmForms.add(room, controller) } label: { IconLabel(narrow ? "" : L("Add Member", "加成员"), "plus") }.buttonStyle(PillStyle()).accessibilityLabel(L("Add Member", "加成员")) }
      Menu { menu(swarm) } label: { Image(nsImage: Icon.image("ellipsis", 16)).frame(width: 28, height: 28).contentShape(Rectangle()) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("Swarm Actions", "Swarm 操作")).disabled(room.busy != nil)
    }.padding(.leading, 6).padding(.trailing, 6 + headRoom).frame(height: 40)
  }
  private var tabs: [(SwarmRoom.Tab?, String)] {
    let all: [(SwarmRoom.Tab?, String)] = [(.overview, L("Overview", "概览")), (.board, L("Board", "留言板") + (detail.posts.isEmpty ? "" : " \(detail.posts.count)"))]
    return detail.swarm.isBlackboard ? [(.graph, L("Findings", "黑板"))] + all : all
  }
  private func about(_ swarm: SwarmSummary) -> String {
    guard let board = detail.blackboard else { return swarm.workspace }
    func count(_ status: String) -> Int { board.intents.count { $0.status == status } }
    return swarm.workspace + "\n" + L("\(board.facts.count.of("fact")), \(count("open")) open, \(count("running")) running, \(count("concluded")) done, \(board.hints.count) hints", "\(board.facts.count) 条事实，\(count("open")) 个待探索，\(count("running")) 个探索中，\(count("concluded")) 个已完成，\(board.hints.count) 条提示")
  }
  private func status(_ swarm: SwarmSummary) -> String {
    if swarm.status == "completed" { return L("Finished", "已完成") }
    guard swarm.isActive else { return L("Archived", "已归档") }
    if let board = detail.blackboard {
      let running = board.intents.count { $0.status == "running" }
      return (board.config.paused ? L("Paused", "已暂停") : board.activeReason != nil ? L("Thinking about what is next", "正在推理下一步") : running > 0 ? L("Exploring", "探索中") : L("Idle", "空闲")) + " · " + L("\(board.facts.count.of("fact"))", "\(board.facts.count) 条事实")
    }
    return L("\(swarm.memberCount) \(swarm.memberCount == 1 ? "member" : "members") · \(swarm.workingCount) working", "\(swarm.memberCount) 名成员 · \(swarm.workingCount) 名工作中")
  }
  @ViewBuilder private func menu(_ swarm: SwarmSummary) -> some View {
    Button(L("Rename…", "重命名…")) { room.app.ask(L("Rename swarm", "重命名 Swarm"), value: swarm.title, limit: 160, in: controller?.window) { room.act("rename", .rename($0)) } }
    if swarm.isActive {
      if let board = detail.blackboard {
        Button(board.config.paused ? L("Continue", "继续运行") : L("Pause", "暂停")) { room.act("pause", .control(board.config.paused ? "resume" : "pause")) }
        Button(L("Think About What Is Next", "立即推理下一步")) { room.act("reason", .control("trigger_reason")) }
      } else {
        Button(L("Check for a Standstill", "检查是否停滞")) {
          room.act("stall", .checkStall) { result in
            if let stall = result.stall { room.note = .init(kind: stall.stalled ? .warning : .done, text: stall.stalled ? stall.summary : L("The swarm is moving.", "Swarm 正常推进中。")) }
          }
        }
        Button(L("New Channel…", "新建频道…")) { SwarmForms.channel(room, controller) }
      }
      Divider()
      Button(L("Archive…", "归档…")) {
        room.app.confirm(L("Archive “\(swarm.title)”?", "归档「\(swarm.title)」？"), L("All its members stop. What they wrote stays readable.", "所有成员都会停止工作，已有内容仍可查看。"), L("Archive", "归档"), in: controller?.window) { room.act("archive", .archive) }
      }
    }
    Button(L("Delete…", "删除…"), role: .destructive) {
      room.app.confirm(L("Delete “\(swarm.title)”?", "删除「\(swarm.title)」？"), L("Its board and overview are lost for good.", "留言板和概览会永久丢失。"), L("Delete", "删除"), in: controller?.window) { room.act("delete", .delete) }
    }
  }
}

// MARK: Members

struct SwarmRoster: View {
  let room: SwarmRoom
  let detail: SwarmDetail
  let controller: WindowController?
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      ForEach(Array(detail.roster.enumerated()), id: \.offset) { _, part in
        VStack(alignment: .leading, spacing: 2) {
          if let group = part.group { Text(group).font(.ui(size: 11, weight: .medium)).foregroundStyle(Color(Theme.muted)).padding(.leading, 8).padding(.bottom, 2) }
          ForEach(part.members) { SwarmMemberRow(room: room, detail: detail, member: $0, controller: controller) }
        }
      }
      if detail.swarm.isActive, !detail.members.contains(where: { !$0.isCoordinator }) { Text(L("No other members yet", "还没有其他成员")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).padding(.leading, 8) }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct SwarmMemberRow: View {
  let room: SwarmRoom
  let detail: SwarmDetail
  let member: SwarmMember
  let controller: WindowController?
  @State private var hovering = false
  var body: some View {
    let chosen = room.person?.name == member.name
    HStack(spacing: 8) {
      Button { room.person = .init(name: member.name, session: member.sessionId) } label: {
        HStack(spacing: 8) {
          Image(nsImage: Icon.agent(member.agent)).foregroundStyle(Color(Theme.muted))
          VStack(alignment: .leading, spacing: 1) {
            Text(member.isCoordinator ? L("Coordinator", "协调者") : member.name).font(.ui(size: 13, weight: chosen ? .medium : .regular)).lineLimit(1).strikethrough(member.isKilled)
            Text(member.waiting > 0 ? L("Needs you", "等你处理") + " · \(member.waiting)" : ([SwarmWords.state(member.state)] + [member.model].compactMap { $0 }).joined(separator: " · ")).font(.ui(size: 11)).foregroundStyle(Color(member.waiting > 0 ? Theme.yellow : Theme.muted)).lineLimit(1)
          }
          Spacer(minLength: 0)
          if member.hasWorktree { Image(nsImage: Icon.image("git-branch", 13)).foregroundStyle(Color(Theme.muted)) }
          if !hovering, member.waiting > 0 || SwarmWords.isNews(member.state) { Circle().fill(Color(SwarmWords.color(member.waiting > 0 ? "question" : member.state))).frame(width: 7, height: 7) }
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel(member.name).accessibilityValue(member.waiting > 0 ? L("Needs you", "等你处理") : SwarmWords.state(member.state))
      if hovering { Menu { menu } label: { Image(nsImage: Icon.image("ellipsis", 14)).frame(width: 20, height: 20) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("Member Actions", "成员操作")) }
    }
    .padding(.horizontal, 8).frame(height: 42)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(chosen ? Theme.strong : hovering ? Theme.hover : .clear)))
    .opacity(member.isKilled ? 0.55 : 1)
    .onHover { hovering = $0 }.contextMenu { menu }
    .help([SwarmWords.state(member.state), member.workspacePath, member.wakeMode == "any" ? L("Wakes for every post", "任何留言都会唤醒它") : "", member.lastPostSeq.map { L("Last post #\($0)", "最近留言 #\($0)") } ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"))
  }
  @ViewBuilder private var menu: some View {
    let active = detail.swarm.isActive
    Button(L("Open Conversation", "打开对话")) { room.person = .init(name: member.name, session: member.sessionId) }
    if active, !member.isKilled {
      Button(L("Mention on the Board", "在留言板提及")) { room.draft += (room.draft.isEmpty || room.draft.hasSuffix(" ") ? "" : " ") + "@\(member.name) "; room.person = nil; room.tab = .board }
      Button(L("Change Model…", "更换模型…")) { SwarmForms.model(room, member, controller) }
    }
    if member.hasWorktree { Button(L("Show Folder in Finder", "在访达中显示文件夹")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: member.workspacePath)]) } }
    if active, !member.isCoordinator, !member.isKilled {
      Divider()
      Button(L("End…", "结束…"), role: .destructive) {
        room.app.confirm(L("End \(member.name)?", "结束 \(member.name)？"), member.hasWorktree ? L("It stops at once. Its folder is removed only when everything in it is merged.", "它会立即停止工作。只有内容都已合并时才会删除它的文件夹。") : L("It stops at once.", "它会立即停止工作。"), L("End", "结束"), in: controller?.window) {
          room.act("kill", .kill(member.name, discard: false))
        }
      }
    }
    if active, member.isKilled, member.hasWorktree {
      Divider()
      Button(L("Discard Its Folder…", "丢弃它的文件夹…"), role: .destructive) {
        room.app.confirm(L("Discard the work of \(member.name)?", "丢弃 \(member.name) 的工作？"), L("Everything in \(member.workspacePath) that is not merged is lost.", "\(member.workspacePath) 中没有合并的内容都会丢失。"), L("Discard", "丢弃"), in: controller?.window) { room.act("kill", .kill(member.name, discard: true)) }
      }
    }
  }
}

// MARK: Overview

private struct SwarmSummaryView: View {
  let room: SwarmRoom
  let detail: SwarmDetail
  let showsRoster: Bool
  let controller: WindowController?
  var body: some View {
    let overview = detail.overview, swarm = detail.swarm, pictures = detail.pictures
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        VStack(alignment: .leading, spacing: 8) {
          if !overview.goalTitle.isEmpty, overview.goalTitle != swarm.title { Text(overview.goalTitle).font(.ui(size: 18, weight: .semibold)) } else { Text(L("Goal", "目标")).font(.ui(size: 13, weight: .semibold)).foregroundStyle(Color(Theme.muted)) }
          Text(overview.goalLine.isEmpty ? swarm.goal : overview.goalLine).font(.ui(size: 15)).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        if showsRoster, !detail.members.isEmpty { part(L("Members", "成员")) { SwarmRoster(room: room, detail: detail, controller: controller).padding(6).card(0) } }
        if !overview.threads.isEmpty {
          part(L("Work", "分工")) { ForEach(overview.threads) { thread($0) } }
        } else if swarm.isActive, !swarm.isBlackboard {
          Text(L("The coordinator is still dividing the work. It appears here as soon as there is a plan.", "协调者正在拆分任务，有了分工就会显示在这里。")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted))
        }
        if !pictures.isEmpty {
          part(L("Pictures", "截图")) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], alignment: .leading, spacing: 12) {
              ForEach(pictures) { SwarmThumb(room: room, picture: $0, folder: swarm.workspace, about: true) }
            }
          }
        }
      }.padding(24).frame(maxWidth: 860, alignment: .leading).frame(maxWidth: .infinity)
    }
  }
  private func part(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 10) { Text(title).font(.ui(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader); content() }
  }
  private func thread(_ thread: SwarmOverview.Thread) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top) {
        Text(thread.title).font(.ui(size: 14, weight: .medium))
        Spacer(minLength: 12)
        ForEach(detail.members(of: thread)) { member in
          Button { room.person = .init(name: member.name, session: member.sessionId) } label: { HStack(spacing: 5) { if SwarmWords.isNews(member.state) { Circle().fill(Color(SwarmWords.color(member.state))).frame(width: 6, height: 6) }; Text(member.name) } }.buttonStyle(PillStyle(small: true))
        }
      }
      if !thread.goal.isEmpty { Text(thread.goal).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).fixedSize(horizontal: false, vertical: true) }
      ForEach(thread.tasks, id: \.self) { task in
        HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•").foregroundStyle(Color(Theme.muted)); Text(detail.overview.tasks[task] ?? task).fixedSize(horizontal: false, vertical: true) }.font(.ui(size: 13))
      }
      ForEach(detail.reports(of: thread)) { post in
        HStack(alignment: .top, spacing: 8) {
          Image(nsImage: Icon.image("check", 14)).foregroundStyle(Color(Theme.green))
          Text(post.author).font(.ui(size: 13, weight: .medium)) + Text("  ") + Text((try? AttributedString(markdown: post.summary)) ?? AttributedString(post.summary)).font(.ui(size: 13)).foregroundColor(Color(Theme.muted))
        }.lineLimit(3)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).card(14)
  }
}

struct SwarmThumb: View {
  let room: SwarmRoom
  let picture: SwarmPicture
  let folder: String
  var about = false
  @State private var image: NSImage?
  @State private var missing = false
  var body: some View {
    Button { room.picture = picture.id } label: {
      VStack(alignment: .leading, spacing: 6) {
        ZStack {
          Color(Theme.sunken)
          if let image { Image(nsImage: image).resizable().scaledToFit() } else { Image(nsImage: Icon.image("image", 20)).foregroundStyle(Color(Theme.muted)) }
        }.frame(height: 110).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(Theme.border)))
        if about { Text(picture.caption.isEmpty ? (picture.path as NSString).lastPathComponent : picture.caption).font(.ui(size: 12)).lineLimit(1); Text(missing ? L("The file is gone", "文件已不存在") : picture.author).font(.ui(size: 11)).foregroundStyle(Color(Theme.muted)) }
      }
    }.buttonStyle(.plain).disabled(missing).accessibilityLabel(picture.caption.isEmpty ? L("Picture", "图片") : picture.caption)
    .task { image = await SwarmPictures.load(picture.path, in: folder, size: 480); missing = image == nil }
  }
}

private struct SwarmLightbox: View {
  let room: SwarmRoom
  let detail: SwarmDetail
  let shown: String
  @State private var image: NSImage?
  var body: some View {
    let all = detail.pictures, index = all.firstIndex { $0.id == shown } ?? 0
    ZStack {
      Color(Theme.scrim).onTapGesture { room.picture = nil }
      if all.indices.contains(index) {
        VStack(spacing: 12) {
          if let image { Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8)) } else { ProgressView() }
          HStack(spacing: 8) {
            PlainIcon(icon: "arrow-left", name: L("Previous", "上一张")) { room.picture = all[(index + all.count - 1) % all.count].id }.disabled(all.count < 2)
            Text((all[index].caption.isEmpty ? (all[index].path as NSString).lastPathComponent : all[index].caption) + " · " + all[index].author + " · \(index + 1)/\(all.count)").font(.ui(size: 13)).lineLimit(1)
            PlainIcon(icon: "arrow-right", name: L("Next", "下一张")) { room.picture = all[(index + 1) % all.count].id }.disabled(all.count < 2)
            PlainIcon(icon: "x", name: L("Close", "关闭")) { room.picture = nil }
          }.padding(.horizontal, 10).frame(height: 40).background(Capsule().fill(Color(Theme.popover)))
        }.padding(32).task(id: shown) { image = nil; image = await SwarmPictures.load(all[index].path, in: detail.swarm.workspace, size: 2400) }
      }
    }
  }
}

// MARK: Board

private struct SwarmBoard: View {
  @Bindable var room: SwarmRoom
  let detail: SwarmDetail
  @State private var names: [String] = []
  @State private var chosen = 0
  @State private var insert: String?
  private var all: Bool { room.everywhere }

  var body: some View {
    let channels = detail.channels.filter { !$0.archived }, posts = channels.count < 2 || all ? detail.posts : detail.posts.filter { $0.channel == room.channel || $0.kind == "system" }
    VStack(spacing: 0) {
      if channels.count > 1 {
        HStack(spacing: 6) {
          chip(L("All", "全部"), on: all) { room.everywhere = true }
          ForEach(channels) { channel in chip("#" + channel.name, on: !all && room.channel == channel.name) { room.everywhere = false; room.channel = channel.name }.help(channel.topic) }
          Spacer()
        }.padding(.horizontal, 16).padding(.top, 12)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 18) {
          if posts.isEmpty { Text(L("No posts here yet. Mention a member with @ to wake it.", "这里还没有留言。用 @ 提及成员可以唤醒它。")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)).frame(maxWidth: .infinity).padding(.top, 60) }
          ForEach(posts) { post in SwarmPostRow(room: room, detail: detail, post: post, folder: detail.swarm.workspace, channel: all && post.channel != "main" ? post.channel : nil) }
        }.padding(.horizontal, 24).padding(.vertical, 18).frame(maxWidth: 860).frame(maxWidth: .infinity)
      }.defaultScrollAnchor(.bottom)
      if detail.swarm.isActive { composer(channels) }
    }
    .onAppear { if !channels.contains(where: { $0.name == room.channel }) { room.channel = "main" } }
  }
  private func chip(_ title: String, on: Bool, _ press: @escaping () -> Void) -> some View {
    Button(action: press) { Text(title).font(.ui(size: 12, weight: on ? .medium : .regular)).foregroundStyle(Color(on ? Theme.text : Theme.muted)).padding(.horizontal, 10).frame(height: 24).background(Capsule().fill(Color(on ? Theme.strong : .clear))).contentShape(Capsule()) }
      .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
  }

  private func composer(_ channels: [SwarmChannel]) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if !names.isEmpty {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(Array(names.enumerated()), id: \.element) { index, name in
            Button { take(name) } label: { Text("@" + name).font(.ui(size: 13)).padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).background(RoundedRectangle(cornerRadius: 6).fill(Color(index == chosen ? Theme.hover : .clear))).contentShape(Rectangle()) }.buttonStyle(.plain)
          }
        }.padding(4)
        Rectangle().fill(Color(Theme.hairline)).frame(height: 1)
      }
      HStack(alignment: .bottom, spacing: 8) {
        PostField(text: $room.draft, name: L("Message to the board", "留言"), prompt: channels.count > 1 ? L("Write to #\(room.channel), @ for a member", "发到 #\(room.channel)，@ 提及成员") : L("Write to the board, @ for a member", "写留言，@ 提及成员"),
          mention: { typed in names = typed.map { Array(SwarmText.mentions($0, in: detail).prefix(7)) } ?? []; chosen = 0 },
          move: { step in
            guard !names.isEmpty else { return false }
            guard let step else { names = []; return true }
            if step == 0 { take(names[chosen]) } else { chosen = (chosen + step + names.count) % names.count }
            return true
          }, send: room.post, insert: $insert)
        PlainIcon(icon: "at-sign", name: L("Mention", "提及")) { insert = "@" }.padding(.bottom, 7)
        Button(action: room.post) { IconLabel(L("Post", "发布"), "send") }.buttonStyle(PillStyle(prominent: true)).disabled(room.busy != nil || room.draft.allSatisfy(\.isWhitespace)).padding(.bottom, 6).padding(.trailing, 6)
      }
    }
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(Theme.composer))).overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color(Theme.borderStrong)))
    .frame(maxWidth: 812).padding(.horizontal, 24).padding(.bottom, 16).frame(maxWidth: .infinity)
  }
  private func take(_ name: String) { insert = name; names = [] }
}

private struct SwarmPostRow: View {
  let room: SwarmRoom
  let detail: SwarmDetail
  let post: SwarmPost
  let folder: String
  let channel: String?
  var body: some View {
    let time = Text(Date(timeIntervalSince1970: Double(post.createdAt) / 1000), format: .dateTime.hour().minute())
    if post.kind == "system" || post.kind == "model_switch" {
      HStack(alignment: .firstTextBaseline, spacing: 8) { Text(post.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true); time }.font(.ui(size: 12)).foregroundStyle(Color(Theme.muted))
    } else {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          let name = Text(post.author == "user" ? L("You", "你") : post.author == "coordinator" ? L("Coordinator", "协调者") : post.author).font(.ui(size: 13, weight: .semibold))
          if detail.members.contains(where: { $0.name == post.author }) { Button { _ = go(post.author) } label: { name }.buttonStyle(.plain).accessibilityLabel(L("Open ", "打开 ") + post.author) } else { name }
          if post.kind == "done" { Tag(text: L("Done", "完成"), color: Theme.green) }
          if let channel { Text("#" + channel).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)) }
          time.font(.ui(size: 11)).foregroundStyle(Color(Theme.muted))
          Spacer()
        }
        PostText(text: SwarmText.linked(post.text, in: detail), folder: folder) { link in
          guard let target = SwarmText.target(of: link) else { return false }
          if target.isChannel { room.channel = target.name; room.everywhere = false } else { _ = go(target.name) }
          return true
        }
        if !post.screenshots.isEmpty {
          HStack(spacing: 8) { ForEach(post.screenshots, id: \.self) { shot in SwarmThumb(room: room, picture: SwarmPicture(path: shot.path, caption: shot.caption, author: post.author, seq: post.seq, createdAt: post.createdAt), folder: folder).frame(width: 170) } }.padding(.top, 4)
        }
      }
    }
  }
}

private extension SwarmPostRow {
  func go(_ name: String) -> Bool {
    guard let member = detail.members.first(where: { $0.name.lowercased() == name.lowercased() }) else { return false }
    room.person = .init(name: member.name, session: member.sessionId)
    return true
  }
}

// MARK: Findings

private struct SwarmGraphView: View {
  let room: SwarmRoom
  let detail: SwarmDetail
  let board: SwarmBlackboard
  let narrow: Bool
  @State private var selected: String?
  @State private var finishing = false
  private var listed: Bool { room.listed ?? narrow }
  @State private var text = ""
  private var active: Bool { detail.swarm.isActive }

  var body: some View {
    let graph = SwarmGraph(board)
    VStack(spacing: 0) {
      Group { if listed { list } else {
      ScrollView([.horizontal, .vertical]) {
        ZStack(alignment: .topLeading) {
          SwiftUI.Canvas { context, _ in
            let places = Dictionary(graph.nodes.map { ($0.id, $0) }) { a, _ in a }
            for edge in graph.edges {
              guard let a = places[edge.from], let b = places[edge.to] else { continue }
              let from = CGPoint(x: a.x + SwarmGraph.width, y: a.y + SwarmGraph.height / 2), to = CGPoint(x: b.x, y: b.y + SwarmGraph.height / 2), bend = max(24, abs(to.x - from.x) / 2)
              var line = Path(); line.move(to: from); line.addCurve(to: to, control1: CGPoint(x: from.x + bend, y: from.y), control2: CGPoint(x: to.x - bend, y: to.y))
              let lit = selected == edge.from || selected == edge.to, dashed = ["abandoned", "failed", "open"].contains(edge.status)
              context.stroke(line, with: .color(Color(lit ? Theme.accent : Theme.borderStrong)), style: StrokeStyle(lineWidth: lit ? 2 : 1.4, dash: dashed ? [4, 4] : []))
            }
          }
          ForEach(graph.nodes, id: \.id) { node in card(node.id).frame(width: SwarmGraph.width, height: SwarmGraph.height).offset(x: node.x, y: node.y) }
        }.frame(width: graph.size.width, height: graph.size.height)
      }
      } }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay(alignment: .topTrailing) { PlainIcon(icon: listed ? "git-branch" : "list", name: listed ? L("Show as Graph", "显示为图谱") : L("Show as List", "显示为列表")) { room.listed = !listed }.padding(8) }
      Rectangle().fill(Color(Theme.hairline)).frame(height: 1)
      ScrollView { below.padding(16).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 190)
    }
  }

  private var list: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 6) {
        ForEach(board.facts.map(\.id) + board.intents.map(\.id), id: \.self) { card($0) }
      }.padding(16).padding(.trailing, 28).frame(maxWidth: 860).frame(maxWidth: .infinity)
    }
  }
  private func card(_ id: String) -> some View {
    let fact = board.facts.first { $0.id == id }, intent = board.intents.first { $0.id == id }
    let color = intent.map { SwarmWords.color($0.status) } ?? Theme.accent
    return Button { selected = selected == id ? nil : id; text = "" } label: {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 5) { Circle().fill(Color(color)).frame(width: 6, height: 6); Text(fact != nil ? L("Fact", "事实") : SwarmWords.state(intent?.status ?? "")); Spacer(); Text(id) }.font(.ui(size: 11)).foregroundStyle(Color(Theme.muted))
        Text(fact?.description ?? intent?.description ?? "").font(.ui(size: 12)).lineLimit(listed ? 6 : 2).multilineTextAlignment(.leading)
        Spacer(minLength: 0)
      }.padding(9).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(fact != nil ? Theme.raised : Theme.content)))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(selected == id ? Theme.accent : Theme.border), style: StrokeStyle(lineWidth: selected == id ? 2 : 1, dash: fact == nil && selected != id ? [4, 3] : [])))
      .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(id)
  }

  @ViewBuilder private var below: some View {
    if let fact = board.facts.first(where: { $0.id == selected }) {
      VStack(alignment: .leading, spacing: 12) {
        said(fact.id, fact.creator, fact.description)
        if active {
          entry(L("What to look into from here", "从这条事实出发，探索什么"), L("Explore", "探索")) { room.act("intent", .intent(from: fact.id, $0)) { _ in text = "" } }
          Button(L("Finish With This…", "以此作为结论…")) {
            room.app.confirm(L("Is the goal reached?", "目标达成了吗？"), L("The swarm finishes with this fact as its answer.", "Swarm 会以这条事实作为答案并结束。"), L("Finish", "完成"), in: nil) { room.act("complete", .complete(facts: [fact.id], fact.description)) }
          }.buttonStyle(PillStyle(small: true))
        }
      }
    } else if let intent = board.intents.first(where: { $0.id == selected }) {
      VStack(alignment: .leading, spacing: 12) {
        said(intent.id, intent.creator, intent.description)
        HStack(spacing: 8) {
          if let session = intent.sessionId { Button(L("Open Conversation", "打开对话")) { room.person = .init(name: intent.workerName ?? intent.id, session: session) }.buttonStyle(PillStyle(small: true)) }
          if active, intent.isOpen {
            if intent.status == "running" { Button(L("Ask for a Conclusion", "要求给出结论")) { room.act("conclude", .conclude(intent.id, nil)) }.buttonStyle(PillStyle(small: true)) }
            Button(L("Drop", "放弃")) { room.act("abandon", .abandon(intent.id)) }.buttonStyle(PillStyle(small: true))
          }
        }
        if active, intent.isOpen { entry(L("Conclude it yourself", "由你直接写下结论"), L("Conclude", "下结论")) { room.act("conclude", .conclude(intent.id, $0)) { _ in text = "" } } }
      }
    } else {
      VStack(alignment: .leading, spacing: 10) {
        if active, finishing {
          entry(L("The answer, in your words", "写下最终结论"), L("Finish", "完成")) { room.act("complete", .complete(facts: board.facts.map(\.id), $0)) { _ in text = ""; finishing = false } }
          Button(L("Cancel", "取消")) { finishing = false; text = "" }.buttonStyle(PillStyle(small: true))
        } else if active {
          entry(L("Give a hint", "给一条提示"), L("Add", "添加")) { room.act("hint", .hint($0)) { _ in text = "" } }
          if !board.facts.isEmpty { Button(L("Finish the Search…", "结束探索…")) { finishing = true; text = "" }.buttonStyle(PillStyle(small: true)) }
        }
        ForEach(board.hints) { hint in HStack(alignment: .firstTextBaseline, spacing: 8) { Text(L("Hint", "提示")).foregroundStyle(Color(Theme.muted)); Text(hint.content).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }.font(.ui(size: 13)) }
        if board.hints.isEmpty { Text(L("Choose a card to read it or go on from it.", "点一张卡片查看内容，或从它继续。")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) }
      }
    }
  }
  private func said(_ id: String, _ creator: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("\(id) · \(creator == "user" ? L("You", "你") : creator)").font(.ui(size: 11)).foregroundStyle(Color(Theme.muted))
      Text(text).font(.ui(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
  }
  private func entry(_ name: String, _ action: String, _ go: @escaping (String) -> Void) -> some View {
    let ready = !text.allSatisfy(\.isWhitespace) && room.busy == nil
    return HStack(spacing: 8) {
      Field(name: name, text: $text, prompt: name, limit: 8000)
        .onKeyPress(.return) { if ready { go(text.trimmingCharacters(in: .whitespacesAndNewlines)) }; return .handled }
      Button(action) { go(text.trimmingCharacters(in: .whitespacesAndNewlines)) }.buttonStyle(PillStyle()).disabled(!ready)
    }.frame(maxWidth: 640)
  }
}
