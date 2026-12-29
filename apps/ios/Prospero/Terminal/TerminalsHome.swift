import ProsperoKit
import SwiftUI

/// The shell terminals of a computer: a card to start one in a folder, then those that exist.
struct TerminalsHome: View {
  @Environment(AppModel.self) private var model
  @State private var home: String?
  @State private var path = ""
  @State private var picking = false
  @State private var starting = false
  @State private var problem: String?
  @State private var closing: WireSession?
  @State private var deleting: WireSession?
  @State private var restarting: String?

  var body: some View {
    Group {
      if let computer = model.computer {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 10) {
            if serves(computer) { content(computer) } else { unsupported(computer) }
          }
          .padding(Theme.Space.lg).frame(maxWidth: 860).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { computer.wake(); try? await Task.sleep(for: .milliseconds(600)) }
        .task(id: computer.isOnline) { if computer.isOnline, home == nil { home = (try? await computer.folder(RemotePlace()).cwd).map(Self.plain) } }
        .sheet(isPresented: $picking) { FolderPicker(computer: computer, action: "在这里打开终端") { path = $0 } }
        .sheet(item: $closing) { session in
          confirm("关闭终端", "结束此终端进程及其中正在运行的命令。", "xmark", "关闭终端") { computer.end(session.id); closing = nil }
        }
        .sheet(item: $deleting) { session in
          confirm("删除终端", "删除这条已结束的终端记录，工作区目录中的文件会保留。", "trash", "删除终端") { computer.end(session.id); computer.forget(session.id); deleting = nil }
        }
      } else { Empty(title: "没有电脑", symbol: "desktopcomputer") }
    }
    .background(Theme.bg)
    .navigationTitle("\(model.computer?.paired.host.name ?? "设备") · 终端").navigationBarTitleDisplayMode(.inline)
  }

  /// A folder without the slash some computers put at its end.
  private static func plain(_ path: String) -> String { path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path }

  /// Computers from before the capability had a name serve terminals too.
  private func serves(_ computer: Computer) -> Bool {
    guard let info = computer.info else { return true }
    return computer.has("terminal.remote.v1") || ["macos", "darwin", "windows", "win32", "linux"].contains(info.platform?.lowercased() ?? "")
  }

  private func folders(_ computer: Computer) -> [String] {
    var seen = Set<String>([home ?? ""])
    return computer.sessions.values.sorted { $0.createdAt > $1.createdAt }.map { Self.plain($0.cwd) }.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(10).map { $0 }
  }

  @ViewBuilder private func content(_ computer: Computer) -> some View {
    let all = model.prefs(computer.id).ordered(computer.sessions.values.filter { $0.agent == .shell && $0.kind == .pty })
    let running = all.filter { !$0.isOver }.count
    VStack(alignment: .leading, spacing: 14) {
      if !computer.isOnline { connecting(computer) }
      create(computer)
      if let problem { warning(problem) }
      HStack(spacing: 8) {
        Text("已有终端 · \(all.count)").font(.system(size: 15.5, weight: .bold)).foregroundStyle(Theme.text)
        Spacer(minLength: 0)
        if running > 0 {
          HStack(spacing: 5) {
            Circle().fill(Theme.success).frame(width: 6, height: 6)
            Text("\(running) 运行中").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.success)
          }.padding(.horizontal, 9).padding(.vertical, 4).background(Theme.successBg, in: Capsule())
        }
      }.padding(.top, 4)
    }
    .padding(.bottom, 4)
    if all.isEmpty {
      VStack(spacing: 8) {
        Sym("terminal", 22).foregroundStyle(Theme.textFaint)
        Text(computer.isOnline || computer.info != nil ? "还没有打开的 Shell 终端" : "正在读取设备上的终端…").font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.text)
        Text("点击上方「新建终端」即可在主目录或所选工作区启动；离开页面会保留后台进程。").font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Theme.textFaint).multilineTextAlignment(.center)
      }
      .padding(.vertical, 32).padding(.horizontal, 20).frame(maxWidth: .infinity).card(Theme.Radius.lg)
    }
    ForEach(all) { row($0, computer) }
  }

  private func connecting(_ computer: Computer) -> some View {
    HStack(spacing: 10) {
      Circle().fill(Theme.warn).frame(width: 7, height: 7)
      Text("正在连接设备，连接后可新建或进入终端。").font(.system(size: 14)).lineSpacing(2).foregroundStyle(Theme.warn).frame(maxWidth: .infinity, alignment: .leading)
      Button { computer.wake(); computer.connect() } label: {
        Text("重连").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text).padding(.horizontal, 12).padding(.vertical, 6).background(Theme.surface, in: Capsule())
      }.buttonStyle(PressFade(to: 0.6))
    }
    .padding(.horizontal, 14).padding(.vertical, 10).card(Theme.Radius.md, fill: Theme.warnBg, border: Theme.warn.opacity(0.5))
  }

  private func warning(_ text: String) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Sym("exclamationmark.triangle.fill", 16).foregroundStyle(Theme.warn)
      Text(text).font(.system(size: 14)).lineSpacing(2).foregroundStyle(Theme.warn).frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 14).padding(.vertical, 10).card(Theme.Radius.md, fill: Theme.warnBg, border: Theme.warn.opacity(0.5))
  }

  // MARK: Starting one

  private func create(_ computer: Computer) -> some View {
    let chosen = path.trimmingCharacters(in: .whitespaces), atHome = chosen.isEmpty || chosen == home
    return VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        Sym("terminal", 18).foregroundStyle(Theme.text).frame(width: 38, height: 38).card(11, fill: Theme.surfaceRaised)
        VStack(alignment: .leading, spacing: 2) {
          Text("新建 Shell 终端").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.text)
          Text("电脑默认 Shell · 支持中文输入栏、方向键连发、88 列宽屏与链接提取").font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Theme.textFaint)
        }
      }
      VStack(alignment: .leading, spacing: 10) {
        Text("工作区与起始目录").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textDim)
        ScrollView(.horizontal) {
          HStack(spacing: 8) {
            chip("主目录 (~)", "house.fill", 13, on: atHome) { path = "" }
            ForEach(folders(computer), id: \.self) { cwd in chip(Words.name(cwd), "folder.fill", 13, on: chosen == cwd) { path = cwd } }
            chip("浏览…", "folder.badge.plus", 14, on: false) { picking = true }
          }
        }.scrollIndicators(.hidden).scrollClipDisabled()
        HStack(spacing: 4) {
          TextField("", text: $path, prompt: Text(home.map { "\($0)（主目录）" } ?? "留空使用电脑的用户主目录").foregroundStyle(Theme.textFaint))
            .font(.custom("Menlo", size: 14)).foregroundStyle(Theme.text).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
            .onSubmit { start(computer) }
            .accessibilityLabel("终端起始目录")
          if !path.isEmpty {
            Button { path = "" } label: { Sym("xmark.circle.fill", 16).foregroundStyle(Theme.textFaint).frame(width: 30, height: 38) }
              .buttonStyle(PressFade(to: 0.5)).accessibilityLabel("清空目录")
          }
          Button { picking = true } label: { Sym("folder.fill", 17).foregroundStyle(Theme.text).frame(width: 38, height: 38).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 9, style: .continuous)) }
            .buttonStyle(PressFade(to: 0.6)).accessibilityLabel("浏览电脑目录")
        }
        .padding(.leading, 12).padding(.trailing, 4).frame(minHeight: 46).card(Theme.Radius.md, fill: Theme.bg)
      }
      Button { start(computer) } label: {
        HStack(spacing: 8) {
          if starting { ProgressView().tint(Theme.bg) } else { Sym("plus", 17, .semibold) }
          Text(starting ? "正在启动终端…" : "新建终端").font(.system(size: 16, weight: .bold))
        }
        .foregroundStyle(Theme.bg).frame(maxWidth: .infinity, minHeight: 46).background(Theme.text, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
      }
      .buttonStyle(PressFade(to: 0.8)).disabled(starting || !computer.isOnline).opacity(starting || !computer.isOnline ? 0.45 : 1)
    }
    .padding(Theme.Space.lg).card(Theme.Radius.lg)
  }

  private func chip(_ title: String, _ symbol: String, _ points: Double, on: Bool, action: @escaping () -> Void) -> some View {
    Button { Haptics.select(); action() } label: {
      HStack(spacing: 6) {
        Sym(symbol, points)
        Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
      }
      .foregroundStyle(on ? Theme.bg : Theme.text).padding(.horizontal, 11).frame(minHeight: 34).frame(maxWidth: 210)
      .background(on ? Theme.text : Theme.surfaceRaised, in: Capsule())
      .overlay { Capsule().strokeBorder(on ? Theme.text : Theme.border, lineWidth: Theme.hairline) }
    }.buttonStyle(PressFade(to: 0.7)).accessibilityAddTraits(on ? [.isSelected] : [])
  }

  private func start(_ computer: Computer) {
    guard !starting else { return }
    starting = true; problem = nil
    Task {
      defer { starting = false }
      do {
        let typed = path.trimmingCharacters(in: .whitespaces)
        let cwd: String = if !typed.isEmpty { typed } else if let home { home } else { Self.plain(try await computer.folder(RemotePlace()).cwd) }
        guard !cwd.isEmpty else { problem = "请先选择终端起始目录。"; return }
        try await make(cwd, computer)
      } catch { problem = Words.terminal(error) }
    }
  }
  private func make(_ cwd: String, _ computer: Computer) async throws {
    var new = Computer.NewSession(agent: "shell", cwd: cwd)
    new.kind = .pty
    // Started at the size it will be shown at, so that what the shell prints first is not wrapped for another screen.
    let grid = TerminalLook.grid(size: model.settings.terminalSize)
    new.cols = grid.cols; new.rows = grid.rows
    let made = try await computer.create(new)
    Haptics.success()
    model.push(.terminal(host: computer.id, sid: made.id))
  }

  // MARK: Those that exist

  private func row(_ session: WireSession, _ computer: Computer) -> some View {
    let over = session.isOver
    return HStack(spacing: 0) {
      Button { model.push(.terminal(host: computer.id, sid: session.id)) } label: {
        HStack(spacing: 12) {
          Sym("terminal", 18).foregroundStyle(Theme.text).frame(width: 36, height: 36).card(10, fill: Theme.surfaceRaised).opacity(over ? 0.65 : 1)
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
              Text(session.title.isEmpty ? "Shell 终端" : session.title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
              HStack(spacing: 4) {
                if !over { Circle().fill(Theme.success).frame(width: 5, height: 5) }
                Text(over ? "已结束" : "运行中").font(.system(size: 12, weight: .semibold)).foregroundStyle(over ? Theme.textFaint : Theme.success)
              }.padding(.horizontal, 7).padding(.vertical, 2).background(over ? Theme.surfaceRaised : Theme.successBg, in: Capsule()).fixedSize()
            }
            Text("\(Self.plain(session.cwd) == home ? "主目录" : Words.name(session.cwd)) · \(session.cwd)").font(.custom("Menlo", size: 13)).foregroundStyle(Theme.textFaint).lineLimit(1).truncationMode(.middle)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          Sym("chevron.right", 16).foregroundStyle(Theme.textFaint)
        }
        .padding(.vertical, 12).padding(.leading, 14).padding(.trailing, 8).frame(minHeight: 68)
      }
      .buttonStyle(PressRow(radius: Theme.Radius.md))
      .accessibilityLabel("\(session.title.isEmpty ? "Shell 终端" : session.title)，\(over ? "已结束" : "运行中")")
      if over {
        tool("arrow.clockwise", 17, Theme.textDim, "重启终端") { restart(session, computer) }.disabled(restarting != nil)
        tool("trash", 17, Theme.danger, "删除终端") { deleting = session }
      } else {
        tool("xmark", 16, Theme.textDim, "关闭终端") { closing = session }
      }
    }
    .padding(.trailing, 6).card(Theme.Radius.md)
  }
  private func tool(_ symbol: String, _ points: Double, _ tint: Color, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Sym(symbol, points).foregroundStyle(tint).frame(width: 40, height: 40) }
      .buttonStyle(PressRow(radius: 10)).accessibilityLabel(label)
  }

  private func restart(_ session: WireSession, _ computer: Computer) {
    restarting = session.id
    Task {
      defer { restarting = nil }
      do { try await make(session.cwd, computer); computer.forget(session.id) } catch { problem = Words.terminal(error) }
    }
  }

  private func confirm(_ title: String, _ note: String, _ symbol: String, _ action: String, run: @escaping () -> Void) -> some View {
    SheetScaffold(title: title) {
      SheetNote(text: note)
      Button { Haptics.warning(); run() } label: {
        HStack(spacing: 8) {
          Sym(symbol, 17)
          Text(action).font(.system(size: 15.5, weight: .bold))
        }
        .foregroundStyle(Theme.danger).frame(maxWidth: .infinity, minHeight: 46)
        .card(Theme.Radius.md, fill: Theme.dangerBg, border: Theme.danger)
      }.buttonStyle(PressFade(to: 0.7)).accessibilityLabel("确认" + action)
    }
  }

  private func unsupported(_ computer: Computer) -> some View {
    VStack(spacing: 10) {
      Sym("terminal", 22).foregroundStyle(Theme.textFaint)
      Text(computer.info == nil ? "正在确认设备类型…" : "这台电脑没有终端服务").font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.text)
      Text("连接支持终端的电脑后可新建和管理 Shell 终端。").font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Theme.textFaint).multilineTextAlignment(.center)
      Button { computer.wake(); computer.connect() } label: {
        Text("重连设备").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.accent).padding(.horizontal, 16).padding(.vertical, 8).background(Theme.accentBg, in: Capsule())
      }.buttonStyle(PressFade(to: 0.6))
    }
    .padding(.vertical, 32).padding(.horizontal, 20).frame(maxWidth: .infinity).card(Theme.Radius.lg)
  }
}

/// An agent's terminal that was archived without its conversation being known
/// goes on only once the conversation is named: the computer finds those that fit.
struct NativePicker: View {
  var computer: Computer
  var sid: String
  var archiving = false
  var done: (WireSession?) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var found: [ResumableConversation]?
  @State private var problem: String?
  @State private var busy = false

  static func needed(_ session: WireSession, _ computer: Computer) -> Bool {
    session.needsLink && computer.has("session.lifecycle.v1")
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          if let found {
            if found.isEmpty { Text("没有匹配的对话，可以粘贴原生对话 ID 查询。").foregroundStyle(.secondary) }
            ForEach(found) { item in
              Button { submit(item.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                  Text(item.title).foregroundStyle(.primary).lineLimit(2)
                  Text("\(item.id) · \(Words.ago(item.updatedAt))").font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
              }.disabled(busy)
            }
          } else if problem == nil { HStack { Spacer(); ProgressView(); Spacer() } }
        } footer: {
          if let problem { Text(problem).foregroundStyle(.red) }
          else { Text(archiving ? "选择这个终端使用的对话，停止执行并归档，以后可以接着聊。" : "选择原生对话后会从它接着做，不会重发中断的指令。") }
        }
        Section {
          Button(archiving ? "不关联，直接归档" : "不关联，重新开始") { submit(nil) }.disabled(busy)
        }
      }
      .navigationTitle(archiving ? "关联并归档" : "接回原生对话").navigationBarTitleDisplayMode(.inline)
      .searchable(text: $query, prompt: "搜索标题或粘贴原生对话 ID")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
        if busy { ToolbarItem(placement: .confirmationAction) { ProgressView() } }
      }
    }
    .interactiveDismissDisabled(busy)
    .task(id: query) {
      found = nil; problem = nil
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled, !busy else { return }
      do {
        let matches = try await computer.nativeCandidates(sid, query: query)
        if !Task.isCancelled, !busy { found = matches }
      } catch { if !Task.isCancelled, !busy { problem = Words.error(error) } }
    }
  }

  private func submit(_ native: String?) {
    busy = true
    Task {
      defer { busy = false }
      do {
        let session = if archiving { try await computer.archive(sid, native: native) } else { try await computer.resume(sid, native: native) }
        Haptics.success(); dismiss(); done(session)
      } catch { problem = Words.error(error) }
    }
  }
}
