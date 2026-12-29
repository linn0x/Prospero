import Foundation
import Observation
import ProsperoKit
import SwiftUI

/// Where the app can go.
enum Route: Hashable {
  case session(host: String, sid: String)
  case subagent(host: String, sid: String, agent: String)
  case terminal(host: String, sid: String)
  case files(host: String, sid: String, path: String)
  case preview(host: String, sid: String, path: String, line: Int?)
  case git(host: String, sid: String)
  /// How a computer is reached: its addresses, its port, its relay.
  case computer(host: String)
  /// A computer's own page: how it is doing and every session on it. Pairing lands here.
  case host(host: String)
  case accounts(host: String)
  case bot(host: String, bot: String, thread: String?)
  case settings
  /// The list of terminals or of runs, on top of the home screen as in the old app.
  case home(HomeTab)
  case pair(manual: Bool)
  /// The form that starts a session on a computer, in a folder when one is given.
  case create(host: String, cwd: String?)
}

enum HomeTab: String, CaseIterable, Codable { case assistant, sessions, terminals }

/// What the user chose, kept on the phone.
struct Settings: Codable, Equatable {
  enum Theme: String, Codable, CaseIterable { case system, light, dark }
  var theme = Theme.system
  var chatSize = Settings.chat
  /// The size chat text has until the user picks one.
  static let chat = 17.0
  var recentCount = 5
  var idleReplies = Settings.defaultIdle
  var busyReplies = Settings.defaultBusy
  var terminalSize: Double?
  var splitRatio = 0.38
  static let defaultIdle = ["继续", "go ahead", "看起来不错", "跑一下测试", "解释一下", "总结一下", "提交这些改动"]
  static let defaultBusy = ["等一下", "换个思路", "先别改文件"]
  var scheme: ColorScheme? { theme == .system ? nil : theme == .light ? .light : .dark }
}

/// What the user arranged on one computer.
struct HostPrefs: Codable, Equatable {
  enum Sort: String, Codable { case recent, name }
  var workspaces: [String] = []
  var hidden: Set<String> = []
  var aliases: [String: String] = [:]
  var pinned: Set<String> = []
  var collapsed: Set<String> = []
  var pinnedSessions: Set<String> = []
  var sort = Sort.recent
  /// When each session was last opened here.
  var opened: [String: Double] = [:]
  var readTurns: [String: Int64]?

  func attention(_ session: WireSession) -> SessionAttention {
    session.attention(readAt: readTurns?[session.id])
  }

  func ordered(_ sessions: [WireSession]) -> [WireSession] {
    let ranked = sessions.map { (attention($0).rank, pinnedSessions.contains($0.id) ? 0 : 1, $0) }
    return ranked.sorted { a, b in
      if a.0 != b.0 { return a.0 < b.0 }
      if a.1 != b.1 { return a.1 < b.1 }
      if a.2.createdAt != b.2.createdAt { return a.2.createdAt > b.2.createdAt }
      return a.2.id < b.2.id
    }.map { $0.2 }
  }
  /// Sessions deleted from the computer's page, which stay out of its list. Absent in what was saved before.
  var deleted: Set<String>?
}

struct Draft: Codable, Equatable { var text: String; var at: Double }

@MainActor @Observable final class AppModel {
  let computers: Computers
  private(set) var links: [String: Computer] = [:]
  var current: String? { didSet { defaults.set(current, forKey: "prospero.currentHost") } }
  var tab: HomeTab { didSet { defaults.set(tab.rawValue, forKey: "prospero.tab") } }
  var settings: Settings { didSet { if settings != oldValue { save(settings, "prospero.settings.v1") } } }
  var prefs: [String: HostPrefs] { didSet { if prefs != oldValue { save(prefs, "prospero.hostPrefs.v1") } } }
  @ObservationIgnored private var drafts: [String: Draft]
  /// One stack of pages for each tab.
  var paths: [HomeTab: [Route]] = [:]
  var toast: Toast?
  /// Only the list of computers is a sheet; the old app shows the others as pages, so they are pushed.
  var sheet: Sheet? {
    didSet {
      switch sheet {
      case .pair: sheet = nil; if path.last != .pair(manual: false) { push(.pair(manual: false)) }
      case .settings: sheet = nil; if path.last != .settings { push(.settings) }
      case .newSession(let cwd): sheet = nil; if let current { push(.create(host: current, cwd: cwd)) }
      default: break
      }
    }
  }
  /// What a link asked of the next new-session sheet.
  @ObservationIgnored var launch: Launch?
  /// Text to put into a terminal once it is open, by session. It is typed, never run.
  @ObservationIgnored var typing: [String: String] = [:]
  @ObservationIgnored private let defaults: UserDefaults

  /// The session a computer was asked to make and has not answered for yet.
  var creating: Creating?
  /// What the page of a computer and the form on it have to say, by computer; a touch takes it away.
  var banners: [String: String] = [:]
  /// The conversation a computer would not take up again because it is in use there.
  var conflict: String?

  struct Creating: Equatable { var id = UUID(); var host: String; var started = Date() }
  struct Toast: Equatable { var text: String; var id = UUID() }
  struct Launch { var browse = false; var agent, auth, account: String?; var source: SourceChoice? }
  enum Sheet: Identifiable {
    case pair, hosts, newSession(cwd: String?), settings, more
    var id: String { switch self { case .pair: "pair"; case .hosts: "hosts"; case .newSession: "new"; case .settings: "settings"; case .more: "more" } }
  }

  init(vault: any RemoteVault, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    computers = Computers(vault: vault)
    current = defaults.string(forKey: "prospero.currentHost")
    tab = defaults.string(forKey: "prospero.tab").flatMap(HomeTab.init) ?? .sessions
    var kept: Settings = Self.load("prospero.settings.v1", defaults) ?? Settings()
    // The size nobody chose grew from 15 to 17; one left at the old default follows it, once.
    if !defaults.bool(forKey: "prospero.type.v2") {
      defaults.set(true, forKey: "prospero.type.v2")
      if kept.chatSize == 15 { kept.chatSize = Settings.chat; if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: "prospero.settings.v1") } }
    }
    settings = kept
    prefs = Self.load("prospero.hostPrefs.v1", defaults) ?? [:]
    let week = Date().timeIntervalSince1970 - 7 * 86400
    drafts = (Self.load("prospero.drafts.v1", defaults) ?? [:] as [String: Draft]).filter { $0.value.at > week }
    adoptOldPairings()
    sync()
  }

  private static func load<Value: Decodable>(_ key: String, _ defaults: UserDefaults) -> Value? { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) } }
  private func save<Value: Encodable>(_ value: Value, _ key: String) { if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) } }

  /// The pairings the app before this one made are taken over the first time.
  private func adoptOldPairings() {
    guard !defaults.bool(forKey: "prospero.adoptedLegacy") else { return }
    guard computers.loadError == nil else { return }
    guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first, let bundle = Bundle.main.bundleIdentifier else { return }
    let folder = support.appendingPathComponent(bundle).appendingPathComponent("RCTAsyncLocalStorage_V1")
    do {
      try computers.adopt(Computers.Legacy.read(folder: folder, secret: Computers.Legacy.keychain))
      defaults.set(true, forKey: "prospero.adoptedLegacy")
    } catch { say("无法保存旧配对，稍后重试。\(Words.error(error))") }
  }

  // MARK: Computers

  /// A connection for every paired computer, and none for one that is gone.
  func sync() {
    for paired in computers.list {
      if let link = links[paired.id] { link.update(paired) } else {
        let link = Computer(paired)
        link.onFailure = { [weak self, weak link] reason in
          guard let self, let link, links[paired.id] === link else { return }
          say(current == paired.id ? reason : link.paired.host.name + " · " + reason)
        }
        link.onRoute = { [weak self, weak link] address in
          guard let self, let link, links[paired.id] === link else { return }
          try? computers.change(paired.id) { value in
            guard let actual = value.host.addrs.first(where: { $0 == address || "[\($0)]" == address }) else { return }
            value.host.lastGoodAddr = actual
            value.host.lastConnectedAt = Date().timeIntervalSince1970
          }
          if let value = computers.list.first(where: { $0.id == paired.id }) { link.update(value) }
        }
        links[paired.id] = link
        link.connect()
      }
    }
    for id in links.keys where !computers.list.contains(where: { $0.id == id }) { links[id]?.disconnect(); links[id] = nil }
    if current == nil || links[current!] == nil { current = computers.list.first?.id }
  }
  var computer: Computer? { current.flatMap { links[$0] } }
  func wake() {
    if computers.loadError != nil { computers.reload() }
    adoptOldPairings()
    sync()
    links.values.forEach { $0.wake() }
  }

  func pair(code: String, address: String? = nil) throws {
    let paired = try computers.pair(code: code, address: address)
    sync()
    current = paired.id
  }
  /// After pairing the old app went back to its first page and from there to the page of that computer.
  func paired() {
    guard let current else { return }
    for tab in HomeTab.allCases { paths[tab] = [] }
    tab = .sessions
    paths[.sessions] = [.host(host: current)]
  }
  func remove(_ id: String) {
    do { try computers.remove(id) } catch { say("删除配对失败。\(Words.error(error))"); return }
    let alerts = SessionAlerts.shared
    if alerts.registered(id), let computer = links.removeValue(forKey: id) {
      // Remove the pairing locally at once. Use only the still-open link
      // to retire its registration, then close it even on failure.
      Task {
        defer { computer.disconnect() }
        do {
          guard computer.isOnline, computer.has("push.v1") else { throw PushNotice.Failure.invalid }
          try await computer.stopAlerts()
        } catch { say("手机已移除配对，请在电脑端撤销该设备以停止推送。") }
      }
    }
    alerts.forget(id)
    prefs[id] = nil
    for tab in HomeTab.allCases { paths[tab] = [] }
    sync()
  }

  // MARK: Going places

  var path: [Route] { get { paths[tab] ?? [] } set { paths[tab] = newValue } }
  /// What is on top of the coding home. Terminals and runs are pages there: their own pages follow them,
  /// and going back from them is going back to the sessions.
  var codePath: [Route] {
    get { tab == .assistant || tab == .sessions ? paths[.sessions] ?? [] : [.home(tab)] + (paths[tab] ?? []) }
    set {
      guard tab != .assistant, tab != .sessions else { return paths[.sessions] = newValue }
      if newValue.first == .home(tab) { paths[tab] = Array(newValue.dropFirst()) } else { paths[tab] = []; paths[.sessions] = newValue; tab = .sessions }
    }
  }
  /// The mode last used that was not the assistant.
  var codeTab: HomeTab { tab == .assistant ? .sessions : tab }
  /// From a list, where it replaces what was open.
  func open(_ route: Route) { path = [route] }
  /// From a page, on top of it.
  func push(_ route: Route) { path.append(route) }
  func say(_ text: String) { toast = Toast(text: text) }

  // MARK: Making a session

  /// Asks the computer for a session and goes to it when it comes, unless the wait was given up meanwhile.
  /// The wait belongs to the app, not to the form, so that the list can be looked at while it lasts.
  func create(_ new: Computer.NewSession, on computer: Computer, bind: (@MainActor () async throws -> String?)? = nil) {
    let wait = Creating(host: computer.id)
    creating = wait
    banners[computer.id] = nil
    Task {
      do {
        var new = new
        if let bind, let account = try await bind() { new.accountId = account }
        let session = try await computer.create(new)
        guard creating?.id == wait.id else { return }
        creating = nil
        Haptics.success()
        change(computer.id) { $0.hidden.remove(session.cwd) }
        opened(computer.id, session.id)
        let page: Route = session.kind == .pty ? .terminal(host: computer.id, sid: session.id) : .session(host: computer.id, sid: session.id)
        if session.agent == .shell { tab = .terminals; open(page) } else {
          tab = .sessions
          // The form gives way to the session; a page of the computer under it stays.
          path = path.filter { if case .create = $0 { false } else { true } } + [page]
        }
        if let text = new.goal, session.kind == .structured { computer.send(session.id, text) }
      } catch {
        guard creating?.id == wait.id else { return }
        creating = nil
        if let failure = error as? WireFailure, failure.reason == "conversation_active_writer" || failure.code == "conflict", let title = new.resume?.title { conflict = title; return }
        let text = Words.error(error)
        banners[computer.id] = text.isEmpty ? "创建会话失败，请检查会话列表后重试。" : text
      }
    }
  }
  /// Gives up the wait, not the request: the computer may still make the session.
  func stopCreating(_ text: String) {
    guard let wait = creating else { return }
    creating = nil
    banners[wait.host] = text
    showList(wait.host)
  }
  /// From the form to the list of the computer's sessions, where the wait is still shown.
  func showList(_ host: String) {
    var pages = path.filter { if case .create = $0 { false } else { true } }
    if !pages.contains(.host(host: host)) { pages.append(.host(host: host)) }
    path = pages
  }

  // MARK: Arrangement

  func prefs(_ host: String) -> HostPrefs { prefs[host] ?? HostPrefs() }
  func change(_ host: String, _ change: (inout HostPrefs) -> Void) { var value = prefs(host); change(&value); prefs[host] = value }
  /// Like the Mac, avoid badging pre-existing results on the first sync.
  /// Later connections keep the previous receipts so offline finishes count.
  func importReadTurns() {
    for (id, link) in links where link.listVersion > 0 && prefs(id).readTurns == nil {
      var seen = [String: Int64]()
      for session in link.sessions.values {
        let turn = session.attention()
        if turn.finished { seen[session.id] = turn.stamp }
      }
      change(id) { $0.readTurns = seen }
    }
  }

  struct VisibleTurn: Equatable { let host, sid: String; let stamp: Int64 }
  var visibleTurn: VisibleTurn? {
    switch path.last {
    case .session(let host, let sid), .terminal(let host, let sid):
      guard let session = links[host]?.sessions[sid] else { return nil }
      let state = session.attention()
      guard state.finished || state.waiting else { return nil }
      return VisibleTurn(host: host, sid: sid, stamp: state.stamp)
    default: return nil
    }
  }

  func read(_ turn: VisibleTurn?) {
    guard let turn, prefs(turn.host).readTurns?[turn.sid] != turn.stamp else { return }
    change(turn.host) { prefs in
      var turns = prefs.readTurns ?? [:]
      turns[turn.sid] = turn.stamp
      prefs.readTurns = turns
    }
  }

  func opened(_ host: String, _ sid: String) {
    change(host) { prefs in
      prefs.opened[sid] = Date().timeIntervalSince1970
      if prefs.opened.count > 200 { for (key, _) in prefs.opened.sorted(by: { $0.value < $1.value }).prefix(prefs.opened.count - 200) { prefs.opened[key] = nil } }
    }
  }

  func draft(_ sid: String) -> String { drafts[sid]?.text ?? "" }
  func setDraft(_ sid: String, _ text: String) {
    if text.isEmpty { drafts[sid] = nil } else { drafts[sid] = Draft(text: text, at: Date().timeIntervalSince1970) }
    save(drafts, "prospero.drafts.v1")
  }
}
