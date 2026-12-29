import Foundation

/// Any JSON, for requests in which null and nothing differ.
public enum JSON: Codable, Equatable, Sendable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
  case null, bool(Bool), int(Int64), double(Double), string(String), list([JSON]), object([String: JSON])
  public init(stringLiteral value: String) { self = .string(value) }
  public init(integerLiteral value: Int64) { self = .int(value) }
  public init(booleanLiteral value: Bool) { self = .bool(value) }
  public init(arrayLiteral elements: JSON...) { self = .list(elements) }
  public init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { $1 }) }
  public init(nilLiteral: ()) { self = .null }
  public init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    if value.decodeNil() { self = .null }
    else if let some = try? value.decode(Bool.self) { self = .bool(some) }
    else if let some = try? value.decode(Int64.self) { self = .int(some) }
    else if let some = try? value.decode(Double.self) { self = .double(some) }
    else if let some = try? value.decode(String.self) { self = .string(some) }
    else if let some = try? value.decode([JSON].self) { self = .list(some) }
    else { self = .object(try value.decode([String: JSON].self)) }
  }
  public subscript(_ key: String) -> JSON? { if case .object(let all) = self { all[key] } else { nil } }
  public var string: String? { if case .string(let some) = self { some } else { nil } }
  public var bool: Bool? { if case .bool(let some) = self { some } else { nil } }
  public func encode(to encoder: Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .null: try value.encodeNil()
    case .bool(let some): try value.encode(some)
    case .int(let some): try value.encode(some)
    case .double(let some): try value.encode(some)
    case .string(let some): try value.encode(some)
    case .list(let some): try value.encode(some)
    case .object(let some): try value.encode(some)
    }
  }
}

/// A list in which an entry this version cannot read is skipped, not fatal.
struct Readable<Item: Decodable>: Decodable {
  var items: [Item] = []
  private struct Skipped: Decodable {}
  init(from decoder: Decoder) throws {
    var list = try decoder.unkeyedContainer()
    while !list.isAtEnd { if let item = try? list.decode(Item.self) { items.append(item) } else { _ = try list.decode(Skipped.self) } }
  }
}

/// A refusal that arrives with status 200.
public struct FeatureError: Error, Decodable, Equatable, LocalizedError, Sendable {
  public var code, message: String
  public var line, column: Int?
  public init(code: String, message: String) { self.code = code; self.message = message }
  public var errorDescription: String? { message }
}

// MARK: Accounts

/// How an agent signs in. A subscription belongs to the agent's own command line
/// tool. The daemon also keeps API connections as accounts; to the user those are
/// model sources and not accounts.
public struct Account: Decodable, Identifiable, Hashable, Sendable {
  public struct Capabilities: Decodable, Hashable, Sendable { public var sessionKinds: [String]? }
  public struct Profile: Decodable, Hashable, Sendable {
    public var provider: String
    public var `protocol`: String?
    public var baseUrl, model: String
    public var modelCapabilities: ModelCapabilities?
  }
  public struct Binding: Decodable, Hashable, Sendable {
    public var sourceId, routeId: String
    public var revision: Int64
    public var sourceName, routeName: String
    public var credentialId, credentialName: String?
    public var multiCredential: Bool?
    public var legacy, current: Bool
  }
  public struct Validation: Decodable, Hashable, Sendable {
    public var status, detail: String
    public var checkedAt: Int64
    public var engine, cliVersion: String?
    /// "passed", "failed" or "not_tested" for each thing that was tried.
    public var checks: [String: String]?
    public var passed: Bool { status == "passed" }
  }
  public var id, name, status: String
  public var agent: AgentKind
  public var engine: String?
  public var managed: Bool?
  public var isDefault: Bool
  public var capabilities: Capabilities?
  public var apiProfile: Profile?
  public var modelSource: Binding?
  public var apiValidation, apiEngineValidation: Validation?
  public var detail, authMethod: String?
  public var activeSessions: Int?

  public var usable: Bool { status != "unavailable" && status != "signed_out" }
  /// An account made for one agent can drive another one.
  public var runs: String { engine ?? agent.rawValue }
  public func opens(_ kind: String) -> Bool { capabilities?.sessionKinds?.contains(kind) ?? true }
  public var isSubscription: Bool { apiProfile == nil && modelSource == nil }
  /// Made before there were model sources.
  public var isLegacyProfile: Bool { apiProfile != nil && modelSource == nil }
  public var isNative: Bool { managed != true }
  /// The daemon keeps settings for these.
  public var hasSettings: Bool { isSubscription && ["claude", "codex"].contains(agent.rawValue) }
}

extension [Account] {
  /// Only what the user signs in to. An older daemon could make an API connection
  /// the default; then the agent's own sign-in counts as it.
  public var subscriptions: [Account] {
    let own = filter(\.isSubscription), settled = Set(own.filter(\.isDefault).map(\.agent))
    return own.map { account in
      guard account.isNative, !settled.contains(account.agent) else { return account }
      var account = account
      account.isDefault = true
      return account
    }
  }
}

public struct AccountResult: Decodable, Sendable {
  public var accounts: [Account]
  /// Absent on older computers. Login failures alone cannot rule out an API source or a TUI.
  public var missingAgents: Set<String>
  public var accountId, sessionId: String?
  public var validation, engineValidation: Account.Validation?
  private enum Key: CodingKey { case accounts, missingAgents, accountId, sessionId, validation, engineValidation }
  public init(from decoder: Decoder) throws {
    let box = try decoder.container(keyedBy: Key.self)
    accounts = try box.decode(Readable<Account>.self, forKey: .accounts).items
    missingAgents = try box.decodeIfPresent(Set<String>.self, forKey: .missingAgents) ?? []
    missingAgents.remove("shell")
    accountId = try box.decodeIfPresent(String.self, forKey: .accountId)
    sessionId = try box.decodeIfPresent(String.self, forKey: .sessionId)
    validation = try box.decodeIfPresent(Account.Validation.self, forKey: .validation)
    engineValidation = try box.decodeIfPresent(Account.Validation.self, forKey: .engineValidation)
  }
}

public struct Usage: Decodable, Hashable, Sendable {
  public struct Window: Decodable, Hashable, Sendable {
    public var label: String
    public var utilization: Double
    public var resetsAt: String?
    public var resets: Date? { resetsAt.flatMap { (try? Date($0, strategy: .iso8601)) ?? (try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) } }
    /// Percent that is left.
    public var left: Int { max(0, min(100, Int((100 - utilization).rounded()))) }
  }
  public var agent: AgentKind
  public var accountId: String?
  public var available: Bool
  public var subscription: String?
  public var lifetimeTokens: Int64?
  public var creditsUnlimited: Bool?
  public var creditsBalance, spendUsed, spendLimit: String?
  public var spendRemainingPercent: Double?
  public var windows: [Window]
  public var reason: String?
  public struct Day: Decodable, Hashable, Sendable { public var date: String; public var tokens: Int64 }
  public var dailyUsage: [Day]?
}

/// What Prospero adds to a subscription's own configuration.
public struct AccountConfig: Decodable, Equatable, Sendable {
  public struct Document: Decodable, Equatable, Sendable {
    public var id, label, content, revision: String
    public var writable: Bool
    public var editableKeys: [String]
  }
  public var documents: [Document]
  public var defaultModel, defaultEffort, proxyUrl, noProxy: String?
  public var env: [String: String]?
  public var supportedEfforts: [String]
  public var activeSessions: Int
}

public enum EnvironmentText {
  public static func text(_ values: [String: String]) -> String { values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n") }
  /// The number of a line that is not NAME=value is thrown.
  public struct BadLine: Error, Equatable { public var line: Int }
  public static func parse(_ text: String) throws -> [String: String] {
    var values: [String: String] = [:]
    for (index, raw) in text.components(separatedBy: .newlines).enumerated() {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.isEmpty || line.hasPrefix("#") { continue }
      guard let equals = line.firstIndex(of: "=") else { throw BadLine(line: index + 1) }
      let name = line[..<equals].trimmingCharacters(in: .whitespaces)
      guard name.range(of: "^[A-Za-z_][A-Za-z0-9_]{0,127}$", options: .regularExpression) != nil else { throw BadLine(line: index + 1) }
      values[name] = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
    }
    return values
  }
}

// MARK: Model sources

public enum APIProtocol: String, Codable, CaseIterable, Hashable, Sendable {
  case anthropic, responses = "openai_responses", chat = "openai_chat_completions"
  public var name: String { switch self { case .anthropic: "Anthropic Messages"; case .responses: "OpenAI Responses"; case .chat: "OpenAI Chat Completions" } }
  public var address: String { self == .anthropic ? "https://api.anthropic.com" : "https://api.openai.com/v1" }
  /// The agents that speak it. OpenCode has no terminal interface with an API model.
  public func agents(_ kind: String) -> [String] {
    switch self { case .anthropic: ["claude", "pi"]; case .responses: ["codex", "pi"]; case .chat: kind == "pty" ? ["pi", "agy"] : ["opencode", "pi", "agy"] }
  }
  /// Opening a specific model source should keep the chosen agent when it can run that model.
  public func launchAgent(preferring preferred: String?, missing: Set<String>) -> String {
    let compatible = agents("structured"), installed = compatible.filter { !missing.contains($0) }
    if let preferred, installed.contains(preferred) { return preferred }
    return installed.first ?? compatible[0]
  }
  public var efforts: [String] { switch self { case .anthropic: ["low", "medium", "high", "xhigh", "max"]; case .responses: ModelCapabilities.efforts; case .chat: [] } }
}

public struct ModelCapabilities: Codable, Hashable, Sendable {
  public static let efforts = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
  public var contextWindow, maxOutputTokens: Int64?
  public var tools, vision, reasoning: Bool?
  public var supportedEfforts: [String]?
  public init() {}
  public var isEmpty: Bool { self == ModelCapabilities() }

  public enum Problem: Error, Equatable { case tokens, bothTokens, output, effort, noReasoning }
  /// What the daemon would refuse.
  public func check(for protocol: APIProtocol) throws {
    for value in [contextWindow, maxOutputTokens] { if let value, !(1...100_000_000).contains(value) { throw Problem.tokens } }
    if `protocol` == .chat, (contextWindow == nil) != (maxOutputTokens == nil) { throw Problem.bothTokens }
    if let contextWindow, let maxOutputTokens, maxOutputTokens > contextWindow { throw Problem.output }
    let efforts = supportedEfforts ?? []
    if efforts.contains(where: { !(`protocol` == .anthropic ? `protocol`.efforts : Self.efforts).contains($0) }) { throw Problem.effort }
    if !efforts.isEmpty, reasoning == false { throw Problem.noReasoning }
  }
  /// From a provider's list, which may know only one of the two limits.
  public func usable(for protocol: APIProtocol) -> ModelCapabilities? {
    var next = self
    if `protocol` == .chat, (contextWindow == nil) != (maxOutputTokens == nil) { next.contextWindow = nil; next.maxOutputTokens = nil }
    return next.isEmpty ? nil : next
  }
}

public struct ModelSource: Decodable, Identifiable, Hashable, Sendable {
  public struct Endpoint: Codable, Hashable, Sendable {
    public var `protocol`: APIProtocol
    public var baseUrl: String
    public var headers: [String: String]?
    public init(protocol: APIProtocol, baseUrl: String, headers: [String: String]? = nil) { self.protocol = `protocol`; self.baseUrl = baseUrl; self.headers = headers }
    /// A complete web address.
    public static func accepts(_ address: String) -> Bool {
      guard address.count <= 2000, let url = URLComponents(string: address.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else { return false }
      return url.user == nil && url.password == nil && url.query == nil && url.fragment == nil
    }
  }
  public struct Credential: Decodable, Identifiable, Hashable, Sendable { public var id, name: String; public var revision: Int64 }
  /// One model, and how to reach it. A new one has no id.
  public struct Route: Codable, Hashable, Sendable {
    public var id: String?
    public var name, model: String
    public var `protocol`: APIProtocol
    public var credentialId: String?
    public var enabled: Bool
    public var modelCapabilities: ModelCapabilities?
    public var defaultEffort: String?
    public init(name: String, model: String, protocol: APIProtocol, credentialId: String?, enabled: Bool = true) {
      self.name = name; self.model = model; self.protocol = `protocol`; self.credentialId = credentialId; self.enabled = enabled
    }
    public init(_ model: CatalogModel, protocol: APIProtocol, credentialId: String?) {
      self.init(name: String(model.name.prefix(80)), model: model.id, protocol: `protocol`, credentialId: credentialId)
      modelCapabilities = model.modelCapabilities?.usable(for: `protocol`)
    }
    /// An agent cannot work with a model that calls no tools.
    public var works: Bool { enabled && modelCapabilities?.tools != false }
    public var efforts: [String] { `protocol` == .chat ? [] : modelCapabilities?.supportedEfforts ?? [] }
  }
  public var id, name: String
  public var revision: Int64
  public var enabled: Bool
  public var endpoints: [Endpoint]
  public var credentials: [Credential]
  public var routes: [Route]
  public var defaultRouteId: String?

  public func routes(for agent: String, _ kind: String) -> [Route] { enabled ? routes.filter { $0.works && $0.protocol.agents(kind).contains(agent) } : [] }
}

public struct CatalogModel: Decodable, Identifiable, Hashable, Sendable {
  public var id: String
  public var label, owner, description: String?
  public var modelCapabilities: ModelCapabilities?
  public init(id: String) { self.id = id }
  /// `usable` drops what this model says about its limits.
  public func losesLimits(for protocol: APIProtocol) -> Bool { modelCapabilities.map { $0.contextWindow != nil || $0.maxOutputTokens != nil } == true && modelCapabilities?.usable(for: `protocol`)?.contextWindow == nil && modelCapabilities?.usable(for: `protocol`)?.maxOutputTokens == nil }
  public var name: String { let label = label?.trimmingCharacters(in: .whitespaces) ?? ""; return label.isEmpty ? id : label }
  public func matches(_ query: String) -> Bool { query.isEmpty || [id, label, owner, description].contains { $0?.localizedCaseInsensitiveContains(query) == true } }
}

/// API profiles with the same address, which can become one source.
public struct SourceMigration: Decodable, Identifiable, Hashable, Sendable {
  public struct Member: Decodable, Hashable, Sendable { public var id, name, model: String }
  public var id, name: String
  public var `protocol`: APIProtocol
  public var baseUrl: String
  public var credentialCount: Int
  public var accounts: [Member]
}

/// A model of a source, as chosen for a session.
public struct SourceChoice: Codable, Hashable, Sendable {
  public var sourceId, routeId: String
  /// nil for the key of the route.
  public var credentialId: String?
  public init(sourceId: String, routeId: String, credentialId: String? = nil) { self.sourceId = sourceId; self.routeId = routeId; self.credentialId = credentialId }

  /// What it stands for now, if the agent can still use it.
  public func find(in sources: [ModelSource], for agent: String, _ kind: String) -> (source: ModelSource, route: ModelSource.Route)? {
    guard let source = sources.first(where: { $0.id == sourceId }), let route = source.routes(for: agent, kind).first(where: { $0.id == routeId }) else { return nil }
    if let credentialId, !source.credentials.contains(where: { $0.id == credentialId }) { return nil }
    return (source, route)
  }
  /// The preferred one, else the default of a source, else any.
  public static func first(in sources: [ModelSource], for agent: String, _ kind: String, preferred: SourceChoice?) -> SourceChoice? {
    if let preferred, preferred.find(in: sources, for: agent, kind) != nil { return preferred }
    for source in sources.sorted(by: { ($0.id == preferred?.sourceId ? 0 : 1) < ($1.id == preferred?.sourceId ? 0 : 1) }) {
      let routes = source.routes(for: agent, kind)
      if let id = (routes.first { $0.id == source.defaultRouteId } ?? routes.first)?.id { return SourceChoice(sourceId: source.id, routeId: id) }
    }
    return nil
  }
}

public struct SourceResult: Decodable, Sendable {
  public var ok: Bool
  public var sources: [ModelSource]?
  public var models: [CatalogModel]?
  public var migrations: [SourceMigration]?
  public var skippedAccounts: Int?
  public var accountId: String?
  public var error: FeatureError?
  /// A successful bind without an id must never fall back to a subscription.
  public func boundAccount() throws -> String {
    guard ok, let accountId, !accountId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw error ?? FeatureError(code: "missing_account", message: "电脑没有返回模型源绑定的账号，请刷新后重试。")
    }
    return accountId
  }
  private enum Key: CodingKey { case ok, sources, models, migrations, skippedAccounts, accountId, error }
  public init(from decoder: Decoder) throws {
    let box = try decoder.container(keyedBy: Key.self)
    ok = try box.decode(Bool.self, forKey: .ok)
    sources = try box.decodeIfPresent(Readable<ModelSource>.self, forKey: .sources)?.items
    models = try box.decodeIfPresent(Readable<CatalogModel>.self, forKey: .models)?.items
    migrations = try box.decodeIfPresent(Readable<SourceMigration>.self, forKey: .migrations)?.items
    skippedAccounts = try box.decodeIfPresent(Int.self, forKey: .skippedAccounts)
    accountId = try box.decodeIfPresent(String.self, forKey: .accountId)
    error = try box.decodeIfPresent(FeatureError.self, forKey: .error)
  }
}

extension JSON {
  public static func from(_ capabilities: ModelCapabilities) -> JSON {
    var value: [String: JSON] = [:]
    value["contextWindow"] = capabilities.contextWindow.map(JSON.int)
    value["maxOutputTokens"] = capabilities.maxOutputTokens.map(JSON.int)
    value["tools"] = capabilities.tools.map(JSON.bool)
    value["vision"] = capabilities.vision.map(JSON.bool)
    value["reasoning"] = capabilities.reasoning.map(JSON.bool)
    value["supportedEfforts"] = capabilities.supportedEfforts.map { .list($0.map(JSON.string)) }
    return .object(value)
  }
  static func from(_ endpoint: ModelSource.Endpoint) -> JSON {
    var value: [String: JSON] = ["protocol": .string(endpoint.protocol.rawValue), "baseUrl": .string(endpoint.baseUrl.trimmingCharacters(in: .whitespaces))]
    if let headers = endpoint.headers, !headers.isEmpty { value["headers"] = .object(headers.mapValues(JSON.string)) }
    return .object(value)
  }
  static func from(_ route: ModelSource.Route) -> JSON {
    var value: [String: JSON] = ["name": .string(route.name.trimmingCharacters(in: .whitespaces)), "model": .string(route.model.trimmingCharacters(in: .whitespaces)),
      "protocol": .string(route.protocol.rawValue), "enabled": .bool(route.enabled)]
    value["id"] = route.id.map(JSON.string)
    value["credentialId"] = route.credentialId.map(JSON.string)
    if let capabilities = route.modelCapabilities, !capabilities.isEmpty { value["modelCapabilities"] = from(capabilities) }
    value["defaultEffort"] = route.protocol == .chat ? nil : route.defaultEffort.map(JSON.string)
    return .object(value)
  }
}

public enum SourceAction: Sendable {
  case list
  /// `operation` makes a repeated request harmless.
  case create(operation: String, name: String, endpoints: [ModelSource.Endpoint], keyName: String, key: String, routes: [ModelSource.Route])
  case update(ModelSource, name: String? = nil, enabled: Bool? = nil, endpoints: [ModelSource.Endpoint]? = nil, defaultRoute: String? = nil)
  case setKey(ModelSource, id: String?, name: String, key: String?)
  case removeKey(ModelSource, String)
  case setRoutes(ModelSource, [ModelSource.Route])
  case removeRoute(ModelSource, String)
  case delete(ModelSource)
  case models(ModelSource, APIProtocol, key: String)
  case bind(ModelSource, route: String, key: String?, agent: String)
  case migrations
  case migrate(SourceMigration, name: String, into: ModelSource?)
  case restore([String])

  var json: JSON {
    func on(_ source: ModelSource, _ kind: String, _ more: [String: JSON?] = [:]) -> JSON {
      .object(["kind": .string(kind), "sourceId": .string(source.id), "revision": .int(source.revision)].merging(more.compactMapValues { $0 }) { $1 })
    }
    switch self {
    case .list: return ["kind": "list"]
    case .create(let operation, let name, let endpoints, let keyName, let key, let routes):
      // A new source has one key, which all its models use.
      return ["kind": "create", "operationId": .string(operation), "name": .string(name), "endpoints": .list(endpoints.map(JSON.from)),
        "credential": ["name": .string(keyName), "apiKey": .string(key)], "routes": .list(routes.map { var route = $0; route.id = nil; route.credentialId = nil; return .from(route) })]
    case .update(let source, let name, let enabled, let endpoints, let route):
      return on(source, "update", ["name": name.map(JSON.string), "enabled": enabled.map(JSON.bool), "endpoints": endpoints.map { .list($0.map(JSON.from)) }, "defaultRouteId": route.map(JSON.string)])
    case .setKey(let source, let id, let name, let key): return on(source, "credential.set", ["credentialId": id.map(JSON.string), "name": .string(name), "apiKey": key.map(JSON.string)])
    case .removeKey(let source, let id): return on(source, "credential.remove", ["credentialId": .string(id)])
    case .setRoutes(let source, let routes): return on(source, "routes.set", ["routes": .list(routes.map(JSON.from))])
    case .removeRoute(let source, let id): return on(source, "route.remove", ["routeId": .string(id)])
    case .delete(let source): return on(source, "delete")
    case .models(let source, let kind, let key): return on(source, "models", ["protocol": .string(kind.rawValue), "credentialId": .string(key), "refresh": true])
    case .bind(let source, let route, let key, let agent): return on(source, "bind", ["routeId": .string(route), "credentialId": key.map(JSON.string), "agent": .string(agent)])
    case .migrations: return ["kind": "migration.preview"]
    case .migrate(let migration, let name, let target):
      var value: [String: JSON] = ["kind": "migration.apply", "migrationId": .string(migration.id), "name": .string(name)]
      if let target { value["target"] = ["sourceId": .string(target.id), "revision": .int(target.revision)] }
      return .object(value)
    case .restore(let ids): return ["kind": "migration.rollback", "accountIds": .list(ids.map(JSON.string))]
    }
  }
}

extension DaemonClient {
  private struct Models: Decodable { var ok: Bool; var models: Readable<CatalogModel>; var error: FeatureError? }
  private struct Config: Decodable { var ok: Bool; var config: AccountConfig?; var error: FeatureError? }

  private func account<Value: Decodable>(_ kind: String, _ body: [String: JSON] = [:], timeout: TimeInterval = 45) async throws -> Value {
    try await post("/v1/accounts", JSON.object(body.merging(["type": .string(kind), "requestId": .string(UUID().uuidString)]) { $1 }), timeout: timeout)
  }
  public func accountList() async throws -> AccountResult { try await account("agent.accounts.list") }
  public func accounts() async throws -> [Account] { try await accountList().accounts }
  /// For "claude" or "codex", apart from the agent's own sign-in.
  public func createAccount(_ agent: String, name: String) async throws -> AccountResult { try await account("agent.account.create", ["agent": .string(agent), "name": .string(name)]) }
  /// The session in which the agent's own tool asks the user to sign in.
  public func logIn(_ id: String) async throws -> String {
    let result: AccountResult = try await account("agent.account.login", ["accountId": .string(id), "cols": 120, "rows": 40])
    guard let session = result.sessionId else { throw FeatureError(code: "no_session", message: "No sign-in session was returned.") }
    return session
  }
  public func logOut(_ id: String) async throws { let _: AccountResult = try await account("agent.account.logout", ["accountId": .string(id)]) }
  public func deleteAccount(_ id: String) async throws { let _: AccountResult = try await account("agent.account.delete", ["accountId": .string(id)]) }
  public func setDefault(account id: String) async throws { let _: AccountResult = try await account("agent.account.default", ["accountId": .string(id)]) }
  public func rename(account id: String, to name: String) async throws { let _: AccountResult = try await account("agent.account.rename", ["accountId": .string(id), "name": .string(name)]) }

  public func config(of id: String) async throws -> AccountConfig {
    let result: Config = try await account("agent.account.config.get", ["accountId": .string(id)])
    guard result.ok, let config = result.config else { throw result.error ?? FeatureError(code: "storage", message: "No configuration.") }
    return config
  }
  /// Only the named fields change; null clears one.
  public func setConfig(of id: String, _ document: AccountConfig.Document, _ changes: [String: JSON]) async throws -> AccountConfig {
    let result: Config = try await account("agent.account.config.set", changes.merging(["accountId": .string(id), "documentId": .string(document.id), "revision": .string(document.revision)]) { $1 })
    guard result.ok, let config = result.config else { throw result.error ?? FeatureError(code: "storage", message: "No configuration.") }
    return config
  }
  public func usage() async throws -> [Usage] {
    struct Result: Decodable { var accounts: Readable<Usage>? }
    let result: Result = try await get("/v1/usage", timeout: 30)
    return result.accounts?.items ?? []
  }

  /// Sends small requests that may cost credits. `engine` also starts the agent.
  public func test(profile id: String, engine: Bool) async throws -> Account.Validation? {
    let result: AccountResult = try await account("agent.account.api.test", engine ? ["accountId": .string(id), "scope": "engine"] : ["accountId": .string(id)], timeout: engine ? 95 : 50)
    return engine ? result.engineValidation : result.validation
  }
  public func configure(profile id: String, name: String, address: String?, model: String?, key: String?, protocol kind: APIProtocol? = nil, capabilities: JSON? = nil) async throws {
    var body: [String: JSON] = ["accountId": .string(id), "name": .string(name)]
    body["baseUrl"] = address.map(JSON.string)
    body["model"] = model.map(JSON.string)
    body["apiKey"] = key.map(JSON.string)
    if let kind { body["protocol"] = .string(kind.rawValue); body["provider"] = .string(kind == .anthropic ? "anthropic_compatible" : "openai_compatible") }
    body["modelCapabilities"] = capabilities
    let _: AccountResult = try await account("agent.account.api.configure", body)
  }

  /// The models at an address that is not saved yet.
  public func models(at endpoint: ModelSource.Endpoint, key: String) async throws -> [CatalogModel] {
    guard case .object(let address) = JSON.from(endpoint) else { return [] }
    let result: Models = try await account("agent.account.api.models.get", address.merging(["apiKey": .string(key)]) { $1 }, timeout: 35)
    if let error = result.error, !result.ok { throw error }
    return result.models.items
  }
  /// The models at the address of an older profile, read with its saved key.
  public func models(of account: String) async throws -> [CatalogModel] {
    let result: Models = try await self.account("agent.account.api.models.get", ["accountId": .string(account)], timeout: 35)
    if let error = result.error, !result.ok { throw error }
    return result.models.items
  }
  public func sources(_ action: SourceAction) async throws -> SourceResult {
    let body: JSON = ["type": "model.source.action", "requestId": .string(UUID().uuidString), "action": action.json]
    let result: SourceResult = try await post("/v1/model-sources", body, timeout: 45)
    guard result.ok else { throw result.error ?? FeatureError(code: "storage", message: "The model source could not be changed.") }
    return result
  }
  /// Between two turns; a terminal restarts in its place.
  public func setSource(of session: String, _ source: ModelSource, _ route: String, key: String?, agent: String, effort: String? = nil) async throws {
    struct Done: Decodable {}
    var body: [String: JSON] = ["sourceId": .string(source.id), "routeId": .string(route), "revision": .int(source.revision), "agent": .string(agent)]
    body["credentialId"] = key.map(JSON.string)
    body["effort"] = effort.map(JSON.string)
    let _: Done = try await post("/v1/agent-sessions/\(session)/model-source", JSON.object(body), timeout: 60)
  }
}
