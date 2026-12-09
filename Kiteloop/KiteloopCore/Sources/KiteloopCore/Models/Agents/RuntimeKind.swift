import Foundation

/// Which runtime runs an agent's sessions.
package enum RuntimeKind: String, Codable, Sendable, CaseIterable {
    case claude
    case copilot
    case ollama

    /// Whether this runtime's sessions can call tools — read a file, run a
    /// command. Only Claude's can: the Copilot bridge and Ollama carry the
    /// conversation and nothing else (`sendToolResult` is a no-op in both), so
    /// an agent on either judges only what its prompt holds.
    package var canUseTools: Bool { self == .claude }
}
