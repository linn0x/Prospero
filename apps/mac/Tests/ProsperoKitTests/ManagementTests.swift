import Foundation
import Testing
@testable import ProsperoKit

@Test func relayAddresses() {
  #expect(Relay.accepts("") && Relay.accepts(" wss://relay.example.com/x "))
  for bad in ["ws://a.b", "https://a.b", "wss://", "wss://u:p@a.b", "wss://a.b#x", "wss://a.b?x=1", "nonsense"] { #expect(!Relay.accepts(bad), "\(bad)") }
}

@Test func deviceNames() {
  #expect(Pairing.accepts(name: " 我的手机 ") && Pairing.accepts(name: String(repeating: "x", count: 80)))
  #expect(!Pairing.accepts(name: "  ") && !Pairing.accepts(name: String(repeating: "x", count: 81)) && !Pairing.accepts(name: "a\u{7}b"))
}

@Test func logsLoseTheirSecrets() {
  let hex = String(repeating: "ab12", count: 16)
  let text = LogText.clean("old\nAuthorization: Bearer abcdefghijk\nuri prospero://pair?d=eyJ2Ijo3fQ\nkey sk-ant-REDACTED\n\u{1B}[31mred\u{1B}[0m {\"token\":\"\(hex)\"} \(hex)\n", lines: 4)
  for secret in ["old", "abcdefghijk", "eyJ2", "abcdefghijklmnop", hex, "\u{1B}"] { #expect(!text.contains(secret), "\(secret)") }
  #expect(text.contains("red") && text.split(separator: "\n").count == 4)
}

@Test func decodesRelay() throws {
  let json = #"{"configuredUrl":null,"effectiveUrl":null,"rePairRequired":false,"runtime":{"enabled":false,"state":"disabled","url":null,"routeId":null,"updatedAt":1,"devices":{"total":0,"ready":0,"needsRePair":0}}}"#
  #expect(try JSONDecoder().decode(Relay.self, from: Data(json.utf8)).runtime.state == "disabled")
}
