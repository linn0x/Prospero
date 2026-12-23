import AppKit
import ProsperoKit

/// The other computers this one was paired with, and their terminals.
@MainActor @Observable
final class Remotes {
  private(set) var hosts: [RemoteHost] = []
  private(set) var states: [String: RemoteLink.State] = [:]
  private(set) var sessions: [String: [String: RemoteSession]] = [:]
  /// The keychain could not be read.
  private(set) var problem: String?
  /// Workspaces that are being opened.
  private(set) var opening: Set<String> = []
  @ObservationIgnored private var links: [String: RemoteLink] = [:]
  @ObservationIgnored private var isRead = false
  @ObservationIgnored private let vault: any RemoteVault
  @ObservationIgnored private unowned let app: AppModel

  init(_ app: AppModel) {
    self.app = app
    // Tests never touch the user's keychain.
    vault = ProcessInfo.processInfo.environment["PROSPERO_REMOTE_VAULT"].map { FileVault(URL(fileURLWithPath: $0)) }
      ?? KeychainVault(service: Bundle.main.bundleIdentifier ?? "ai.prospero.desktop")
  }

  /// Nothing is read before it is needed: the system may ask for permission.
  func load() {
    guard !isRead else { return }
    do {
      hosts = try vault.read().map { try JSONDecoder().decode([RemoteHost].self, from: $0) } ?? []
      isRead = true
      problem = nil
    } catch { problem = error.localizedDescription }
  }
  private func save(_ next: [RemoteHost]) throws {
    // Without the old list a new one would replace it.
    guard isRead else { throw DaemonError(status: 0, code: "vault", message: problem ?? "", retryable: true) }
    try vault.write(JSONEncoder().encode(next))
    hosts = next
  }

  var workspaces: [RemoteWorkspace] { app.preferences.values.remoteWorkspaces }
  func workspace(_ id: String) -> RemoteWorkspace? { workspaces.first { $0.id == id } }
  func host(_ id: String) -> RemoteHost? { hosts.first { $0.id == id } }
  func state(_ host: String) -> RemoteLink.State { states[host] ?? .idle }

  // MARK: Computers

  @discardableResult
  func pair(_ code: String) throws -> RemoteHost {
    load()
    var host = try RemoteHost(code: code)
    if let old = hosts.first(where: { $0.id == host.id }) { host.keep(old); links.removeValue(forKey: host.id)?.disconnect(); states[host.id] = nil }
    try save(hosts.filter { $0.id != host.id } + [host])
    return host
  }
  func remove(_ host: RemoteHost) throws {
    try save(hosts.filter { $0.id != host.id })
    links.removeValue(forKey: host.id)?.disconnect()
    states[host.id] = nil
    sessions[host.id] = nil
    for workspace in workspaces where workspace.host == host.id { forget(workspace) }
  }

  func link(_ id: String) -> RemoteLink? {
    if let link = links[id] { return link }
    load()
    guard let host = host(id) else { return nil }
    let link = RemoteLink(host, handlers: .init(
      state: { [weak self] state in DispatchQueue.main.async { self?.changed(id, state) } },
      sessions: { [weak self] list in DispatchQueue.main.async { if self?.links[id] != nil { self?.sessions[id] = list } } }))
    links[id] = link
    return link
  }
  private func changed(_ id: String, _ state: RemoteLink.State) {
    guard links[id] != nil else { return }
    states[id] = state
    if state.isOnline, let index = hosts.firstIndex(where: { $0.id == id }) {
      var next = hosts
      next[index].lastConnectedAt = Date().timeIntervalSince1970
      try? save(next)
    }
  }
  private func reach(_ id: String) throws -> RemoteLink {
    guard let link = link(id) else { throw DaemonError(status: 0, code: "remote", message: problem ?? L("That computer is not paired any more. Pair it again in Settings, under Computers.", "这台电脑已不在配对列表中，请到“设置 › 远程电脑”重新配对。"), retryable: false) }
    return link
  }
  func connect(_ host: String) async throws { try await reach(host).connect() }
  func disconnect(_ host: String) { links.removeValue(forKey: host)?.disconnect(); states[host] = nil; sessions[host] = nil }
  func folder(_ place: RemotePlace, on host: String) async throws -> RemoteFolder { try await reach(host).folder(place) }

  // MARK: Workspaces

  func add(_ cwd: String, on host: String) -> RemoteWorkspace {
    let new = RemoteWorkspace(host: host, cwd: cwd)
    if workspace(new.id) == nil { app.preferences.values.remoteWorkspaces.append(new) }
    return new
  }
  /// Only the entry goes. The folder and its terminals stay as they are.
  func forget(_ workspace: RemoteWorkspace) {
    for window in app.windows { window.model.leave(workspace.id) }
    app.preferences.values.remoteWorkspaces.removeAll { $0.id == workspace.id }
    app.preferences.values.pinnedProjects.remove(workspace.id)
    app.preferences.values.projectNames[workspace.id] = nil
  }

  /// Its terminals, newest first.
  func terminals(in workspace: RemoteWorkspace) -> [RemoteSession] {
    (sessions[workspace.host]?.values).map { $0.filter { RemoteWorkspace(host: workspace.host, cwd: $0.cwd).id == workspace.id }.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) } } ?? []
  }
  func session(_ id: String) -> RemoteSession? { RemoteSession.parse(id).flatMap { sessions[$0.host]?[$0.session] } }
  func workspace(of id: String) -> String? {
    guard let place = RemoteSession.parse(id), let session = session(id) else { return nil }
    let key = RemoteWorkspace(host: place.host, cwd: session.cwd).id
    return workspace(key)?.id
  }
  func name(_ id: String) -> String? {
    guard RemoteSession.parse(id) != nil else { return nil }
    guard let session = session(id) else { return L("Terminal", "终端") }
    return Session.label(session.title, agent: session.agent, workspace: session.cwd)
  }

  /// The newest terminal there, or a new one.
  func open(_ workspace: RemoteWorkspace, new: Bool = false, _ show: @escaping @MainActor (String) -> Void) {
    guard !opening.contains(workspace.id) else { return }
    opening.insert(workspace.id)
    app.perform(L("Could not open “\(app.projectName(workspace.id))”", "无法打开“\(app.projectName(workspace.id))”")) { [self] in
      defer { opening.remove(workspace.id) }
      let link = try reach(workspace.host)
      try await link.connect()
      // The list arrives on the main thread a moment after the connection.
      await Task.yield()
      if !new, let last = terminals(in: workspace).first { return show(RemoteSession.id(last.id, on: workspace.host)) }
      let session = try await link.create(in: workspace.cwd)
      sessions[workspace.host, default: [:]][session.id] = session
      show(RemoteSession.id(session.id, on: workspace.host))
    }
  }
  func end(_ id: String) {
    guard let place = RemoteSession.parse(id) else { return }
    app.confirm(L("End this terminal?", "结束这个终端？"), L("Programs running in it on the other computer are stopped.", "远程电脑上正在其中运行的程序也会停止。"), L("End Terminal", "结束终端")) { [self] in
      links[place.host]?.end(place.session)
      for window in app.windows { window.model.close(id) }
    }
  }

  func describe(_ host: String) -> String {
    switch state(host) {
    case .idle: L("Not connected", "未连接")
    case .connecting: L("Connecting…", "正在连接…")
    case .reconnecting: L("Reconnecting…", "正在重新连接…")
    case .online(let relay): relay ? L("Connected through a relay", "已连接（中继）") : L("Connected", "已连接")
    case .failed(let problem): Self.describe(problem)
    }
  }
  static func describe(_ problem: RemoteProblem) -> String {
    switch problem {
    case .unreachable: L("The computer could not be reached. Check that it is on, runs Prospero and is on the same network or relay.", "连接不上这台电脑。请确认它已开机、正在运行 Prospero，并且在同一网络或已启用中继。")
    case .closed: L("The other computer ended the connection.", "远程电脑断开了连接。")
    case .timeout: L("The other computer did not answer in time.", "远程电脑没有及时响应。")
    case .unpaired: L("The pairing was revoked. Create a new code on that computer.", "配对已失效，请在那台电脑上重新生成配对串。")
    case .untrusted: L("Another computer answered at this address. Pair it again if this is expected.", "这个地址上的电脑与配对时不是同一台。如果是你更换的，请重新配对。")
    case .outdated: L("Prospero on that computer is too old. Update it first.", "那台电脑上的 Prospero 版本过旧，请先更新。")
    case .relay(let code):
      switch code {
      case "route_not_found", "route_unavailable": L("The other computer is not connected to its relay.", "远程电脑没有连接到中继。")
      case "unauthorized", "device_revoked": L("The relay refused this pairing. Create a new code on that computer.", "中继拒绝了这个配对，请在那台电脑上重新生成配对串。")
      default: L("The relay could not make the connection.", "中继无法建立连接。") + " (\(code))"
      }
    case .refused(let reason): reason.isEmpty ? L("The other computer refused.", "远程电脑拒绝了请求。") : reason
    case .cancelled: L("Cancelled.", "已取消。")
    case .unknownOutcome: L("The connection ended before the answer. The terminal may have been opened; look at the list before trying again.", "没有收到结果，终端可能已经打开。请先查看列表再重试。")
    }
  }
}

func describe(_ code: RemoteHost.BadCode) -> String {
  switch code {
  case .notACode: L("This is not a pairing code. It begins with prospero://pair.", "这不是配对串。配对串以 prospero://pair 开头。")
  case .damaged: L("The pairing code is incomplete. Copy it again.", "配对串不完整，请重新复制。")
  case .newer: L("This code is from a newer Prospero. Update this one first.", "配对串来自更新版本的 Prospero，请先更新本机。")
  }
}
