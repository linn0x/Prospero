import Foundation
import Testing
@testable import ProsperoKit

private func decode<Value: Decodable>(_ text: String) throws -> Value { try JSONDecoder().decode(Value.self, from: Data(text.utf8)) }
private func encode(_ value: some Encodable) throws -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  return String(decoding: try encoder.encode(value), as: UTF8.self)
}
private let source = """
{"id":"s1","name":"Work","revision":3,"enabled":true,"endpoints":[{"protocol":"anthropic","baseUrl":"https://a.example"},{"protocol":"openai_chat_completions","baseUrl":"https://a.example/v1"}],
"credentials":[{"id":"k1","name":"Default","revision":1}],"defaultRouteId":"r2","createdAt":1,"updatedAt":2,"routes":[
{"id":"r0","name":"off","model":"m0","protocol":"anthropic","credentialId":"k1","enabled":false},
{"id":"r1","name":"one","model":"m1","protocol":"anthropic","credentialId":"k1","enabled":true},
{"id":"r2","name":"two","model":"m2","protocol":"anthropic","credentialId":"k1","enabled":true},
{"id":"r3","name":"chat","model":"m3","protocol":"openai_chat_completions","credentialId":"k1","enabled":true},
{"id":"r4","name":"toolless","model":"m4","protocol":"openai_chat_completions","credentialId":"k1","enabled":true,"modelCapabilities":{"tools":false}}]}
"""

@Test func anAPIConnectionIsNotASubscription() throws {
  let result: AccountResult = try decode("""
    {"accounts":[{"id":"native-claude","agent":"claude","name":"Local","managed":false,"isDefault":false,"status":"signed_in"},
    {"id":"b","agent":"claude","name":"API","managed":true,"isDefault":true,"status":"signed_in","apiProfile":{"provider":"x","baseUrl":"https://a","model":"m"},
     "modelSource":{"sourceId":"s","routeId":"r","revision":1,"sourceName":"S","routeName":"R","legacy":false,"current":true}},
    {"id":"p","agent":"codex","name":"Old","managed":true,"isDefault":false,"status":"signed_in","apiProfile":{"provider":"x","baseUrl":"https://a","model":"m"}},
    {"from":"the future"}]}
    """)
  #expect(result.accounts.count == 3)
  #expect(result.missingAgents.isEmpty)
  #expect(result.accounts.subscriptions.map(\.id) == ["native-claude"])
  #expect(result.accounts.subscriptions[0].isDefault)
  #expect(result.accounts.filter(\.isLegacyProfile).map(\.id) == ["p"])
}

@Test func missingAgentsAreIndependentOfTheSignIn() throws {
  let result: AccountResult = try decode("""
    {"accounts":[{"id":"native-claude","agent":"claude","name":"Local","isDefault":true,"status":"signed_out"},
    {"id":"native-codex","agent":"codex","name":"Local","isDefault":true,"status":"unavailable"}],
    "missingAgents":["trae","agy","shell","grok","opencode"]}
    """)
  #expect(result.missingAgents == ["trae", "agy", "grok", "opencode"])
  #expect(APIProtocol.chat.launchAgent(preferring: "opencode", missing: result.missingAgents) == "pi")
  #expect(APIProtocol.chat.launchAgent(preferring: "agy", missing: []) == "agy")
  #expect(APIProtocol.chat.launchAgent(preferring: "codex", missing: []) == "opencode")
  #expect(APIProtocol.responses.launchAgent(preferring: nil, missing: ["codex", "pi"]) == "codex")
}

@Test func bindingRequiresAnAccountEvenOnSuccess() throws {
  for json in [#"{"ok":true}"#, #"{"ok":true,"accountId":" "}"#, #"{"ok":false,"accountId":"stale"}"#] {
    let result: SourceResult = try decode(json)
    #expect(throws: FeatureError.self) { try result.boundAccount() }
  }
  let result: SourceResult = try decode(#"{"ok":true,"accountId":"bound"}"#)
  #expect(try result.boundAccount() == "bound")
}

@Test func aSessionGetsOnlyModelsItsAgentSpeaks() throws {
  let source: ModelSource = try decode(source)
  #expect(source.routes(for: "claude", "structured").map(\.id) == ["r1", "r2"])
  #expect(source.routes(for: "opencode", "structured").map(\.id) == ["r3"])
  #expect(source.routes(for: "opencode", "pty").isEmpty)
  #expect(source.routes(for: "pi", "pty").map(\.id) == ["r1", "r2", "r3"])
  #expect(source.routes(for: "agy", "pty").map(\.id) == ["r3"])
  #expect(SourceChoice.first(in: [source], for: "claude", "pty", preferred: nil)?.routeId == "r2")
  #expect(SourceChoice.first(in: [source], for: "claude", "pty", preferred: .init(sourceId: "s1", routeId: "r1"))?.routeId == "r1")
  #expect(SourceChoice.first(in: [source], for: "claude", "pty", preferred: .init(sourceId: "s1", routeId: "r0"))?.routeId == "r2")
  #expect(SourceChoice.first(in: [source], for: "codex", "pty", preferred: nil) == nil)
  var off = source
  off.enabled = false
  #expect(SourceChoice.first(in: [off], for: "claude", "pty", preferred: nil) == nil)
}

@Test func sourceRequestsHaveTheDaemonsShape() throws {
  let source: ModelSource = try decode(source)
  #expect(try encode(SourceAction.update(source, enabled: false).json) == #"{"enabled":false,"kind":"update","revision":3,"sourceId":"s1"}"#)
  #expect(try encode(SourceAction.setKey(source, id: nil, name: "K", key: "x").json) == #"{"apiKey":"x","kind":"credential.set","name":"K","revision":3,"sourceId":"s1"}"#)
  #expect(try encode(SourceAction.setRoutes(source, [source.routes[4]]).json)
    == #"{"kind":"routes.set","revision":3,"routes":[{"credentialId":"k1","enabled":true,"id":"r4","model":"m4","modelCapabilities":{"tools":false},"name":"toolless","protocol":"openai_chat_completions"}],"sourceId":"s1"}"#)
  let new = try encode(SourceAction.create(operation: "o", name: "N", endpoints: source.endpoints, keyName: "K", key: "x", routes: [source.routes[1]]).json)
  #expect(!new.contains("credentialId") && !new.contains(#""id""#))
  #expect(try encode(["a": JSON.null]) == #"{"a":null}"#)
}

@Test func capabilitiesTheDaemonRefuses() throws {
  var some = ModelCapabilities()
  some.contextWindow = 1000
  #expect(throws: ModelCapabilities.Problem.bothTokens) { try some.check(for: .chat) }
  #expect(some.usable(for: .chat) == nil)
  #expect(some.usable(for: .anthropic) == some)
  some.maxOutputTokens = 2000
  #expect(throws: ModelCapabilities.Problem.output) { try some.check(for: .anthropic) }
  some.maxOutputTokens = 100
  some.supportedEfforts = ["ultra"]
  #expect(throws: ModelCapabilities.Problem.effort) { try some.check(for: .anthropic) }
  try some.check(for: .responses)
  some.reasoning = false
  #expect(throws: ModelCapabilities.Problem.noReasoning) { try some.check(for: .responses) }
}

@Test func environmentText() throws {
  #expect(try EnvironmentText.parse("# note\n\nB=2=3\n A = x ") == ["A": "x", "B": "2=3"])
  #expect(EnvironmentText.text(["B": "2", "A": "1"]) == "A=1\nB=2")
  #expect(throws: EnvironmentText.BadLine(line: 2)) { try EnvironmentText.parse("A=1\n2B=3") }
}

@Test func usageShowsWhatIsLeft() throws {
  let window: Usage.Window = try decode(#"{"label":"5h","utilization":61.6,"resetsAt":"2026-01-02T03:04:05.678Z"}"#)
  #expect(window.left == 38 && window.resets != nil)
}

@Test func onlyLaunchersWithAPolicyFlagOfferTerminalApprovals() {
  for agent in ["claude", "codex", "agy", "pi", "opencode", "shell", "grok", "trae"] {
    let kind = AgentKind(rawValue: agent)
    #expect(kind.terminalPolicy == ["claude", "codex", "agy"].contains(agent))
    if agent != "shell" { #expect(kind.chatApprovals == (agent != "agy")) }
  }
}
