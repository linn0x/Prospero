import ActivityKit
import Foundation

/// The widget gets an opaque link, a fixed label and a clock. The phone keeps
/// the mapping to a paired computer and session in its own private container.
struct SessionAttributes: ActivityAttributes, Sendable {
  enum Agent: String, Codable, Sendable {
    case claude = "Claude", codex = "Codex", agy = "Antigravity", pi = "Pi", shell = "Shell", other = "Agent"

    init(kind: String) {
      self = switch kind {
      case "claude": .claude
      case "codex": .codex
      case "agy": .agy
      case "pi": .pi
      case "shell": .shell
      default: .other
      }
    }
  }

  struct ContentState: Codable, Hashable, Sendable {
    let began: Date
  }

  let agent: Agent
  let token: UUID
  var url: URL? { URL(string: "prospero://live/\(token.uuidString)") }
}
