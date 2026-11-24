import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents

/// What a runtime gets for nothing from the protocol, and how the registry
/// picks the runtime for an agent.
final class AgentRuntimeDefaultsTests: XCTestCase {

    /// A runtime that implements only what the protocol requires and writes
    /// down how each session was asked for.
    private final class Stub: AgentRuntime, @unchecked Sendable {
        let name: String
        private(set) var strategies: [ResumeStrategy] = []
        private(set) var sent: [(message: String, attachments: Int)] = []

        init(_ name: String = "stub") { self.name = name }

        func startSession(agent: Agent, cwd: URL, strategy: ResumeStrategy) async throws -> AgentSession {
            strategies.append(strategy)
            return AgentSession(id: "s-\(strategies.count)", agentID: agent.id, startedAt: Date(timeIntervalSince1970: 0))
        }

        func send(_ message: String, attachments: [ChatAttachment], to session: AgentSession) -> AsyncStream<StreamEvent> {
            sent.append((message, attachments.count))
            return AsyncStream { $0.finish() }
        }

        func sendToolResult(toolCallID: String, content: String, to session: AgentSession) -> AsyncStream<StreamEvent> {
            AsyncStream { $0.finish() }
        }

        func sendMCPToolResult(requestID: String, result: String, to session: AgentSession) {}
        func interrupt(session: AgentSession) {}
        func stop(session: AgentSession) {}
    }

    private func agent(runtimeKind: String? = nil) -> Agent {
        var agent = Agent(id: "a", name: "A", model: "sonnet", systemPrompt: "", tools: [], denied: [],
                          permissionMode: "default", state: .idle)
        agent.runtimeKind = runtimeKind
        return agent
    }

    private let cwd = URL(filePath: "/tmp")

    private func word(_ strategy: ResumeStrategy) -> String {
        switch strategy {
        case .fresh: return "fresh"
        case .resume(let id): return "resume \(id)"
        case .fork(let id): return "fork \(id)"
        case .compact(let id): return "compact \(id)"
        }
    }

    func testASessionAskedForWithNoStrategyStartsFresh() async throws {
        let stub = Stub()

        let session = try await stub.startSession(agent: agent(), cwd: cwd)
        _ = try await stub.startSession(agent: agent(), cwd: cwd, resumeSessionID: nil)

        XCTAssertEqual(session.agentID, "a")
        XCTAssertEqual(stub.strategies.map(word), ["fresh", "fresh"])
    }

    func testASessionIDResumesAndForksOnlyWhenAsked() async throws {
        let stub = Stub()

        _ = try await stub.startSession(agent: agent(), cwd: cwd, resumeSessionID: "old")
        _ = try await stub.startSession(agent: agent(), cwd: cwd, resumeSessionID: "old", forkSession: true)

        XCTAssertEqual(stub.strategies.map(word), ["resume old", "fork old"])
    }

    func testARuntimeThatTakesNoOptionsIsStartedWithoutThem() async throws {
        let stub = Stub()

        _ = try await stub.startSession(agent: agent(), cwd: cwd, strategy: .compact(sessionID: "old"),
                                        options: SessionOptions(unattended: true))

        XCTAssertEqual(stub.strategies.map(word), ["compact old"])
        XCTAssertNotEqual(SessionOptions(unattended: true), SessionOptions())
    }

    func testARuntimeWithNothingOfItsOwnToSayStreamsNothing() async throws {
        let stub = Stub()
        let session = try await stub.startSession(agent: agent(), cwd: cwd)

        var turns = 0, prompts = 0
        for await _ in stub.unpromptedTurns(of: session) { turns += 1 }
        for await _ in stub.permissionPrompts(of: session) { prompts += 1 }
        stub.sendControl("{}", to: session)
        for await _ in stub.send("hello", to: session) {}

        XCTAssertEqual(turns + prompts, 0)
        XCTAssertEqual(stub.sent.map(\.message), ["hello"])
        XCTAssertEqual(stub.sent.map(\.attachments), [0])
    }

    func testEachRuntimeErrorSaysWhatWentWrong() {
        XCTAssertEqual(RuntimeError.sessionNotFound.errorDescription, "Agent session not found")
        XCTAssertEqual(RuntimeError.processSpawnFailed("no claude").errorDescription, "Failed to spawn process: no claude")
        XCTAssertEqual(RuntimeError.processNotRunning.errorDescription, "Process is not running")
    }

    @MainActor
    func testAnAgentGetsItsOwnKindOfRuntimeAndClaudeWhenItsKindHasNone() {
        let registry = RuntimeRegistry()
        XCTAssertFalse(registry.hasRuntime)
        let claude = Stub("claude"), ollama = Stub("ollama")
        registry.register(.claude, runtime: claude)
        registry.register(.ollama, runtime: ollama)

        XCTAssertTrue(registry.hasRuntime)
        XCTAssertEqual((registry.runtime(for: agent(runtimeKind: "ollama")) as? Stub)?.name, "ollama")
        XCTAssertEqual((registry.runtime(for: agent(runtimeKind: "copilot")) as? Stub)?.name, "claude")
        XCTAssertEqual((registry.defaultRuntime as? Stub)?.name, "claude")
        XCTAssertNil(registry.runtime(for: .copilot))
        XCTAssertNotNil(registry.runtime(for: .ollama))
    }
}
