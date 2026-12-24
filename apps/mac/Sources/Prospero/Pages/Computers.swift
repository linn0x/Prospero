import ProsperoKit
import SwiftUI

/// Other computers that run Prospero, and their folders.
struct ComputersPage: View {
  let window: WindowModel
  private var app: AppModel { window.app }
  private var remotes: Remotes { app.remotes }
  @State private var adding = false
  @State private var code = ""
  @State private var error: String?
  @State private var browsing: RemoteHost?

  var body: some View {
    Group {
      if let host = browsing { FolderPicker(window: window, host: host) { browsing = nil } } else { list }
    }
    .onAppear { remotes.load() }
  }

  private var list: some View {
    VStack(alignment: .leading, spacing: 0) {
      PageHeader(title: L("Computers", "远程电脑"), about: L("Use the terminals and folders of other computers that run Prospero.", "使用其他运行 Prospero 的电脑上的文件夹和终端。")) {
        if !adding { Button { adding = true; error = nil } label: { IconLabel(L("Add Computer", "添加电脑"), "plus") }.buttonStyle(PillStyle(prominent: true)) }
      }
      if let problem = remotes.problem {
        Notice(kind: .error, text: L("The keychain could not be read: ", "无法读取钥匙串：") + problem, retry: { remotes.load() }).padding(.bottom, 16)
      }
      if let error { Notice(kind: .error, text: error) { self.error = nil }.padding(.bottom, 12) }
      if adding { form }
      if remotes.hosts.isEmpty { if !adding { Empty(icon: "monitor", title: L("No computers yet.", "还没有远程电脑。")) } }
      ForEach(remotes.hosts) { host in card(host) }
    }
  }

  private var form: some View {
    Section(L("New computer", "新电脑"), about: L("On the other computer, open Settings, Phones, Add Device, and copy the pairing code. It gives access to that computer and is kept in the keychain.", "在另一台电脑上打开“设置 › 手机 › 添加设备”，复制配对串。它含访问凭据，会保存在钥匙串里。")) {
      Row {
        VStack(alignment: .trailing, spacing: 10) {
          SecureField("", text: $code, prompt: Text("prospero://pair…")).textFieldStyle(.plain).font(.system(size: 13, design: .monospaced))
            .padding(.horizontal, 10).frame(height: 32).overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(Theme.borderStrong)))
            .accessibilityLabel(L("Pairing code", "配对串")).onSubmit(add)
          HStack(spacing: 8) {
            Button(L("Cancel", "取消")) { adding = false; code = ""; error = nil }.buttonStyle(PillStyle())
            Button(L("Add", "添加"), action: add).buttonStyle(PillStyle(prominent: true)).disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
      }
    }
  }
  private func add() {
    do {
      browsing = try remotes.pair(code)
      adding = false; code = ""; error = nil
    } catch { self.error = (error as? RemoteHost.BadCode).map(describe) ?? L("Could not save it: ", "无法保存：") + error.localizedDescription }
  }

  private func card(_ host: RemoteHost) -> some View {
    let state = remotes.state(host.id)
    return Section(title: host.name) {
      Row {
        HStack(spacing: 8) {
          Circle().fill(Color(Self.color(state))).frame(width: 7, height: 7)
          VStack(alignment: .leading, spacing: 3) {
            Text(remotes.describe(host.id)).font(.ui(size: 13)).fixedSize(horizontal: false, vertical: true)
            Text((host.addrs + (host.relay == nil ? [] : [L("Relay", "中继")])).joined(separator: " · ")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)).lineLimit(1).truncationMode(.tail)
          }
          Spacer(minLength: 8)
          if state == .idle { Button(L("Connect", "连接")) { connect(host) }.buttonStyle(PillStyle()) }
          else if case .failed = state { Button(L("Try Again", "重试")) { connect(host) }.buttonStyle(PillStyle()) }
          else { Button(L("Disconnect", "断开")) { remotes.disconnect(host.id) }.buttonStyle(PillStyle()) }
        }
      }
      ForEach(remotes.workspaces.filter { $0.host == host.id }) { workspace in
        Row {
          HStack(spacing: 10) {
            Image(nsImage: Icon.image("folder", 16)).foregroundStyle(Color(Theme.muted))
            VStack(alignment: .leading, spacing: 2) {
              Text(app.projectName(workspace.id)).font(.ui(size: 13)).lineLimit(1)
              Text(workspace.cwd).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(Theme.muted)).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button(L("Open", "打开")) { window.open(workspace) }.buttonStyle(PillStyle()).accessibilityLabel(L("Open \(app.projectName(workspace.id))", "打开 \(app.projectName(workspace.id))"))
            PlainIcon(icon: "x", name: L("Remove \(app.projectName(workspace.id)) from the list", "从列表移除 \(app.projectName(workspace.id))")) { app.forget(workspace) }
          }
        }
      }
    } actions: {
      HStack(spacing: 4) {
        Button { browsing = host } label: { IconLabel(L("Add Folder", "添加文件夹"), "folder-plus") }.buttonStyle(PillStyle(small: true))
        PlainIcon(icon: "trash-2", name: L("Remove \(host.name)", "移除 \(host.name)")) { remove(host) }
      }
    }
  }
  private static func color(_ state: RemoteLink.State) -> NSColor {
    switch state { case .online: Theme.green; case .connecting, .reconnecting: Theme.yellow; case .failed: Theme.red; case .idle: Theme.muted }
  }
  /// The outcome is shown as the state of the computer.
  private func connect(_ host: RemoteHost) { Task { try? await remotes.connect(host.id) } }
  private func remove(_ host: RemoteHost) {
    app.confirm(L("Remove “\(host.name)”?", "移除“\(host.name)”？"), L("Its folders leave the sidebar. Nothing changes on that computer; to use it again, pair it again.", "它的文件夹会从侧栏移除，那台电脑上的内容不受影响；再次使用需要重新配对。"), L("Remove", "移除")) {
      do { try remotes.remove(host) } catch { self.error = error.localizedDescription }
    }
  }
}

extension AppModel {
  func forget(_ workspace: RemoteWorkspace) {
    confirm(L("Remove “\(projectName(workspace.id))” from the list?", "从列表移除“\(projectName(workspace.id))”？"), L("Only the entry on this Mac goes. The files and sessions over there stay.", "只移除这台 Mac 上的入口，远程的文件和会话不受影响。"), L("Remove", "移除")) { [remotes] in remotes.forget(workspace) }
  }
}

/// Walks through the folders of another computer.
private struct FolderPicker: View {
  let window: WindowModel
  let host: RemoteHost
  let close: () -> Void
  @State private var place = RemotePlace()
  @State private var folder: RemoteFolder?
  @State private var error: String?
  @State private var filter = ""
  @State private var attempt = 0
  private struct Request: Equatable { var place: RemotePlace; var attempt: Int }

  var body: some View {
    let found = (folder?.folders ?? []).filter { filter.isEmpty ? !$0.hasPrefix(".") : $0.localizedCaseInsensitiveContains(filter) }
    SubPage(title: host.name, back: L("Computers", "远程电脑"), about: L("Choose a folder to add to the sidebar.", "选择要添加到侧栏的文件夹。"), close: close) {
      if let error { Notice(kind: .error, text: error).padding(.bottom, 8); Button(L("Try Again", "重试")) { attempt += 1 }.buttonStyle(PillStyle()).padding(.bottom, 16) }
      Section {
        Row {
          HStack(spacing: 6) {
            PlainIcon(icon: "arrow-up", name: L("Enclosing folder", "上一级")) { if let up = place.parent ?? drives { go(up) } }.disabled(place.parent == nil && drives == nil)
            PlainIcon(icon: "house", name: L("Home folder", "主目录")) { go(RemotePlace()) }.disabled(place == RemotePlace())
            Text(folder?.place == place ? folder?.cwd ?? "" : "…").font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.head).help(folder?.cwd ?? "")
            Spacer(minLength: 8)
            if folder?.place != place, error == nil { ProgressView().controlSize(.small) }
            Field(name: L("Filter folders", "筛选文件夹"), text: $filter, prompt: L("Filter", "筛选"), limit: 200).frame(width: 160)
          }
        }
        ForEach(found.prefix(200), id: \.self) { name in
          Button { go(place.entering(name)) } label: {
            Row { HStack(spacing: 10) { Image(nsImage: Icon.image("folder", 16)).foregroundStyle(Color(Theme.muted)); Text(name).font(.ui(size: 13)).lineLimit(1); Spacer(); Image(nsImage: Icon.image("chevron-right", 13)).foregroundStyle(Color(Theme.muted)) } }.contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityLabel(name)
        }
        if folder?.place == place, found.isEmpty { Row { Text(filter.isEmpty ? L("No folders in here.", "这里没有子文件夹。") : L("No matching folders.", "没有匹配的文件夹。")).font(.ui(size: 13)).foregroundStyle(Color(Theme.muted)) } }
        if found.count > 200 { Row { Text(L("\(found.count - 200) more; type a name to find them.", "还有 \(found.count - 200) 个，输入名称筛选。")).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)) } }
      }
    } actions: {
      Button { add() } label: { IconLabel(L("Add This Folder", "添加当前文件夹"), "plus") }.buttonStyle(PillStyle(prominent: true)).disabled(folder?.place != place || place.root == "computer")
    }
    .task(id: Request(place: place, attempt: attempt)) {
      error = nil
      do { folder = try await window.app.remotes.folder(place, on: host.id) } catch {
        if !Task.isCancelled { self.error = (error as? RemoteProblem).map(Remotes.describe) ?? error.localizedDescription }
      }
    }
  }
  private var drives: RemotePlace? { folder?.hasDrives == true && place.root == "home" ? RemotePlace(root: "computer") : nil }
  private func go(_ next: RemotePlace) { place = next; filter = "" }
  private func add() {
    guard let folder else { return }
    let workspace = window.app.remotes.add(folder.cwd, on: host.id)
    close()
    window.open(workspace)
  }
}
