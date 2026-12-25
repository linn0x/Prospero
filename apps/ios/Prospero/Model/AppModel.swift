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
  case computer(host: String)
  case accounts(host: String)
  case run(host: String, run: String)
  case bot(host: String, bot: String, thread: String?)
  case settings
}

enum HomeTab: String, CaseIterable, Codable { case assistant, sessions, terminals, orchestration }

/// What the user chose, kept on the phone.
struct Settings: Codable, Equatable {
  enum Theme: String, Codable, CaseIterable { case system, light, dark }
  var theme = Theme.system
  var chatSize = 15.0
  var recentCount = 5
  var idleReplies = Settings.defaultIdle
  var busyReplies = Settings.defaultBusy
  var terminalSize: Double?
  var splitRatio = 0.38
  static let defaultIdle = ["继续", "运行测试并修复失败", "总结一下刚才的改动", "提交这些改动"]
  static let defaultBusy = ["先停一下", "换个思路", "只改必要的部分"]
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
  var sheet: Sheet?
  /// What a link asked of the next new-session sheet.
  @ObservationIgnored var launch: Launch?
  /// Text to put into a terminal once it is open, by session. It is typed, never run.
  @ObservationIgnored var typing: [String: String] = [:]
  @ObservationIgnored private let defaults: UserDefaults

  struct Toast: Equatable { var text: String; var id = UUID() }
  struct Launch { var browse = false; var agent, auth, account: String? }
  enum Sheet: Identifiable {
    case pair, hosts, newSession(cwd: String?), settings
    var id: String { switch self { case .pair: "pair"; case .hosts: "hosts"; case .newSession: "new"; case .settings: "settings" } }
  }

  init(vault: any RemoteVault, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    computers = Computers(vault: vault)
    current = defaults.string(forKey: "prospero.currentHost")
    tab = defaults.string(forKey: "prospero.tab").flatMap(HomeTab.init) ?? .sessions
    settings = Self.load("prospero.settings.v1", defaults) ?? Settings()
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
    defaults.set(true, forKey: "prospero.adoptedLegacy")
    guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first, let bundle = Bundle.main.bundleIdentifier else { return }
    let folder = support.appendingPathComponent(bundle).appendingPathComponent("RCTAsyncLocalStorage_V1")
    computers.adopt(Computers.Legacy.read(folder: folder, secret: Computers.Legacy.keychain))
  }

  // MARK: Computers

  /// A connection for every paired computer, and none for one that is gone.
  func sync() {
    for paired in computers.list {
      if let link = links[paired.id] { link.update(paired) } else {
        let link = Computer(paired)
        link.onRoute = { [weak self] address in try? self?.computers.change(paired.id) { $0.host.lastGoodAddr = address; $0.host.lastConnectedAt = Date().timeIntervalSince1970 } }
        links[paired.id] = link
        link.connect()
      }
    }
    for id in links.keys where !computers.list.contains(where: { $0.id == id }) { links[id]?.disconnect(); links[id] = nil }
    if current == nil || links[current!] == nil { current = computers.list.first?.id }
  }
  var computer: Computer? { current.flatMap { links[$0] } }
  func wake() { links.values.forEach { $0.wake() } }

  func pair(code: String, address: String? = nil) throws {
    let paired = try computers.pair(code: code, address: address)
    sync()
    current = paired.id
  }
  func remove(_ id: String) {
    try? computers.remove(id)
    prefs[id] = nil
    for tab in HomeTab.allCases { paths[tab] = [] }
    sync()
  }

  // MARK: Going places

  var path: [Route] { get { paths[tab] ?? [] } set { paths[tab] = newValue } }
  /// From a list, where it replaces what was open.
  func open(_ route: Route) { path = [route] }
  /// From a page, on top of it.
  func push(_ route: Route) { path.append(route) }
  func say(_ text: String) { toast = Toast(text: text) }

  // MARK: Arrangement

  func prefs(_ host: String) -> HostPrefs { prefs[host] ?? HostPrefs() }
  func change(_ host: String, _ change: (inout HostPrefs) -> Void) { var value = prefs(host); change(&value); prefs[host] = value }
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
