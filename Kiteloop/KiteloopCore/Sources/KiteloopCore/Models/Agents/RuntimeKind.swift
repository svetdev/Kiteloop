import Foundation

/// Which runtime runs an agent's sessions.
package enum RuntimeKind: String, Codable, Sendable, CaseIterable {
    case claude
    case copilot
    case ollama
}
