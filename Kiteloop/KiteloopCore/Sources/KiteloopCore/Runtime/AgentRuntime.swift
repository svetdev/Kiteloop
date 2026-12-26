import Foundation

package enum ResumeStrategy: Sendable {
    case fresh
    case resume(sessionID: String)
    case fork(sessionID: String)
    case compact(sessionID: String)
}

/// How a session about to be started will be driven — everything a runtime may
/// need at spawn time that isn't the agent, the directory or the resume
/// strategy.
package struct SessionOptions: Sendable, Equatable {
    /// True when no human is at the other end: an autopilot worker or reviewer,
    /// or a one-shot headless call. `ClaudeCodeCLIRuntime` reads it to decide
    /// whether the spawned CLI keeps its own memory — see
    /// `ClaudeCodeCLIRuntime.sessionEnvironment(_:unattended:)`.
    package var unattended: Bool = false
    /// True for a session whose mode promises to ask
    /// (`PermissionPrompt.asksBeforeListedTools`) and that a person attends:
    /// it is spawned without the agent's built-in tools approved ahead of
    /// time. Fixed at spawn — the flag cannot be taken back from a process.
    package var asksBeforeListedTools: Bool = false

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(unattended: Bool = false, asksBeforeListedTools: Bool = false) {
        self.unattended = unattended
        self.asksBeforeListedTools = asksBeforeListedTools
    }
}

package protocol AgentRuntime: Sendable {
    func startSession(agent: Agent, cwd: URL, strategy: ResumeStrategy) async throws -> AgentSession
    /// The same, for a caller that knows how the session will be driven.
    ///
    /// Defaulted below to the options-less spelling, so a runtime that spawns
    /// no process — the mock, the replay runtimes, Ollama, the Copilot bridge —
    /// needs no implementation of its own. `ClaudeCodeCLIRuntime` overrides it.
    func startSession(agent: Agent, cwd: URL, strategy: ResumeStrategy, options: SessionOptions) async throws -> AgentSession
    func send(_ message: String, attachments: [ChatAttachment], to session: AgentSession) -> AsyncStream<StreamEvent>
    func sendToolResult(toolCallID: String, content: String, to session: AgentSession) -> AsyncStream<StreamEvent>
    func sendMCPToolResult(requestID: String, result: String, to session: AgentSession)
    func interrupt(session: AgentSession)
    func stop(session: AgentSession)
    /// Whether a session saved as `sessionID` is still there to resume.
    ///
    /// Defaulted below to yes: a runtime that keeps no sessions of its own has
    /// none to have lost.
    func hasSession(_ sessionID: String) async -> Bool
    /// The turns `session` starts on its own, each as a stream of its own from
    /// its opening line through its `result` — a turn no `send` asked for, as
    /// the CLI starts when a background shell or subagent it launched
    /// finishes. The outer stream ends with the session.
    ///
    /// Defaulted below to a stream that ends at once: a runtime that only
    /// answers what it is sent never starts a turn by itself.
    func unpromptedTurns(of session: AgentSession) -> AsyncStream<AsyncStream<StreamEvent>>
    /// What `session` stops to ask — a call waiting on leave to run, the
    /// model's own question, a plan — and each question it takes back. The
    /// session waits on every one without limit; the stream ends with the
    /// session. One listener at a time: a later call takes over.
    ///
    /// Defaulted below to a stream that ends at once: a runtime that never
    /// asks has nothing to say.
    func permissionPrompts(of session: AgentSession) -> AsyncStream<PermissionPrompt.Line>
    /// The reply `session` predicts a person will send next, one after each
    /// turn that has one (`PromptSuggestion`). The stream ends with the
    /// session. One listener at a time: a later call takes over.
    ///
    /// Defaulted below to a stream that ends at once: a runtime that predicts
    /// nothing has nothing to say.
    func promptSuggestions(of session: AgentSession) -> AsyncStream<String>
    /// Writes one line of the host's side of the control channel to `session`
    /// — an answer to a prompt, a change of mode, a task to stop
    /// (`PermissionPrompt`). Defaulted below to nothing.
    func sendControl(_ line: String, to session: AgentSession)
}

extension AgentRuntime {
    package func startSession(agent: Agent, cwd: URL, strategy: ResumeStrategy, options: SessionOptions) async throws -> AgentSession {
        try await startSession(agent: agent, cwd: cwd, strategy: strategy)
    }

    package func unpromptedTurns(of session: AgentSession) -> AsyncStream<AsyncStream<StreamEvent>> {
        AsyncStream { $0.finish() }
    }

    package func permissionPrompts(of session: AgentSession) -> AsyncStream<PermissionPrompt.Line> {
        AsyncStream { $0.finish() }
    }

    package func promptSuggestions(of session: AgentSession) -> AsyncStream<String> {
        AsyncStream { $0.finish() }
    }

    package func sendControl(_ line: String, to session: AgentSession) {}

    package func hasSession(_ sessionID: String) async -> Bool { true }

    package func startSession(agent: Agent, cwd: URL) async throws -> AgentSession {
        try await startSession(agent: agent, cwd: cwd, strategy: .fresh)
    }

    package func startSession(agent: Agent, cwd: URL, resumeSessionID: String?, forkSession: Bool) async throws -> AgentSession {
        let strategy: ResumeStrategy
        if let sessionID = resumeSessionID {
            strategy = forkSession ? .fork(sessionID: sessionID) : .resume(sessionID: sessionID)
        } else {
            strategy = .fresh
        }
        return try await startSession(agent: agent, cwd: cwd, strategy: strategy)
    }

    package func startSession(agent: Agent, cwd: URL, resumeSessionID: String?) async throws -> AgentSession {
        try await startSession(agent: agent, cwd: cwd, resumeSessionID: resumeSessionID, forkSession: false)
    }

    package func send(_ message: String, to session: AgentSession) -> AsyncStream<StreamEvent> {
        send(message, attachments: [], to: session)
    }
}

package struct AgentSession: Identifiable, Sendable {
    package let id: String
    package let agentID: String
    package let startedAt: Date

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(id: String, agentID: String, startedAt: Date) {
        self.id = id
        self.agentID = agentID
        self.startedAt = startedAt
    }
}

package enum RuntimeError: LocalizedError {
    case sessionNotFound
    case processSpawnFailed(String)
    case processNotRunning

    package var errorDescription: String? {
        switch self {
        case .sessionNotFound: return "Agent session not found"
        case .processSpawnFailed(let msg): return "Failed to spawn process: \(msg)"
        case .processNotRunning: return "Process is not running"
        }
    }
}

@MainActor
package class RuntimeRegistry {
    private var runtimes: [RuntimeKind: any AgentRuntime] = [:]

    package func register(_ kind: RuntimeKind, runtime: any AgentRuntime) {
        runtimes[kind] = runtime
    }

    package func runtime(for agent: Agent) -> any AgentRuntime {
        let kind = agent.resolvedRuntimeKind
        return runtimes[kind] ?? runtimes[.claude]!
    }

    package func runtime(for kind: RuntimeKind) -> (any AgentRuntime)? {
        runtimes[kind]
    }

    package var defaultRuntime: any AgentRuntime {
        runtimes[.claude]!
    }

    package var hasRuntime: Bool {
        !runtimes.isEmpty
    }

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init() {}
}
