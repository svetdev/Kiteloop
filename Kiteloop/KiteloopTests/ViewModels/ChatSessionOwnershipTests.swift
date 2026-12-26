import XCTest
import KiteloopCore
@testable import Kiteloop

/// A chat owns the CLI session it answers from: the id the CLI reports is
/// what the chat keeps, what a switch back resumes, and what is said to have
/// gone when the runtime no longer has it. And the context figure is what the
/// last call was sent, not every call of the turn added together.
@MainActor
final class ChatSessionOwnershipTests: XCTestCase {
    private var mock: MockAgentRuntime!
    private var orchestrator: Orchestrator!
    private var vm: ChatViewModel!
    private var store: SessionStore!
    private var projectDir: URL!

    override func setUp() async throws {
        mock = MockAgentRuntime()
        orchestrator = Orchestrator(runtime: mock)
        orchestrator.addAgent(Self.agent("test"))
        projectDir = try makeTemporaryDirectory(prefix: "kiteloop-session-ownership")
        vm = ChatViewModel(agentID: "test", projectURL: projectDir, orchestrator: orchestrator)
        try await orchestrator.startAgent("test", cwd: projectDir)
        store = SessionStore(projectDir: projectDir)
        vm.setupSessionStore(store)
    }

    private static func agent(_ id: String, name: String = "Test") -> Agent {
        Agent(id: id, name: name, model: "sonnet", systemPrompt: "", tools: [],
              denied: [], permissionMode: "default", state: .idle)
    }

    private func reply(sessionID: String, closing: TokenUsage? = nil) -> [StreamEvent] {
        var payload = StreamEvent.ResultPayload(
            text: "ack", costUSD: 0.001, durationMs: 10,
            inputTokens: 30, outputTokens: 1,
            cacheCreationInputTokens: 2_000, cacheReadInputTokens: 150_000,
            sessionID: sessionID, permissionDenials: [])
        payload.closingUsage = closing
        return [.assistantText("ack"), .result(payload)]
    }

    private func say(_ text: String, answeredFrom sessionID: String, closing: TokenUsage? = nil) async {
        mock.events = reply(sessionID: sessionID, closing: closing)
        vm.inputText = text
        await vm.send()
    }

    private var resumed: String? {
        if case .resume(let id)? = mock.lastStrategy { return id }
        return nil
    }

    private var saidTheSessionHasGone: Bool {
        vm.messages.contains {
            if case .system = $0.sender, case .text(let text) = $0.content { return text == ChatViewModel.sessionGoneNote }
            return false
        }
    }

    private var startedFresh: Bool {
        if case .fresh? = mock.lastStrategy { return true }
        return false
    }

    // MARK: - The id a chat keeps

    func testAChatKeepsTheSessionTheCLIAnsweredFrom() async throws {
        await say("hello", answeredFrom: "cli-1")

        XCTAssertEqual(vm.currentSession?.claudeSessionID, "cli-1")
        XCTAssertEqual(SessionStore(projectDir: projectDir).sessions(for: "test").first?.claudeSessionID, "cli-1",
                       "and it is on disk, not only in the view model")
    }

    /// The id written on the way out of a chat used to be the app's own name
    /// for the process, which the CLI has never heard of.
    func testLeavingAChatDoesNotReplaceItsSessionWithTheAppsOwnProcessID() async throws {
        await say("hello", answeredFrom: "cli-1")
        let first = try XCTUnwrap(vm.currentSession)

        await vm.startNewChat()

        XCTAssertEqual(store.sessions(for: "test").first { $0.id == first.id }?.claudeSessionID, "cli-1")
        XCTAssertNil(vm.currentSession?.claudeSessionID, "a new chat has answered from nowhere yet")
        XCTAssertTrue(startedFresh)
    }

    func testSwitchingBackResumesTheSessionThatChatAnsweredFrom() async throws {
        await say("hello", answeredFrom: "cli-1")
        let first = try XCTUnwrap(vm.currentSession)
        await vm.startNewChat()
        await say("another", answeredFrom: "cli-2")

        await vm.switchToSession(first)

        XCTAssertEqual(resumed, "cli-1")
        XCTAssertEqual(vm.claudeSessionID, "cli-1")
    }

    func testTwoAgentsOfOneNameKeepASessionEach() async throws {
        orchestrator.addAgent(Self.agent("twin", name: "Test"))
        try await orchestrator.startAgent("twin", cwd: projectDir)
        let twin = ChatViewModel(agentID: "twin", projectURL: projectDir, orchestrator: orchestrator)
        twin.setupSessionStore(store)

        await say("hello", answeredFrom: "cli-1")
        mock.events = reply(sessionID: "cli-twin")
        twin.inputText = "hello"
        await twin.send()

        XCTAssertEqual(vm.claudeSessionID, "cli-1")
        XCTAssertEqual(twin.claudeSessionID, "cli-twin")
        XCTAssertNil(KiteloopProject(rootURL: projectDir).loadConfig().agentSessionIDs,
                     "nothing is kept under the name they share")
    }

    func testAnUnattendedRunsSessionDoesNotBecomeTheChats() async throws {
        await say("hello", answeredFrom: "cli-1")
        orchestrator.stopAgent("test")
        orchestrator.setUnattended("test", true)
        try await orchestrator.startAgent("test", cwd: projectDir)
        XCTAssertEqual(orchestrator.liveSessionIsUnattended(for: "test"), true)

        await say("work the item", answeredFrom: "cli-run")

        XCTAssertEqual(vm.currentSession?.claudeSessionID, "cli-1")
    }

    // MARK: - A session that has gone

    func testAChatWhoseSessionHasGoneStartsANewOneAndSaysSo() async throws {
        await say("hello", answeredFrom: "cli-1")
        let first = try XCTUnwrap(vm.currentSession)
        await vm.startNewChat()
        mock.lostSessionIDs = ["cli-1"]

        await vm.switchToSession(first)

        XCTAssertTrue(startedFresh, "a session that is not there is not resumed")
        XCTAssertTrue(saidTheSessionHasGone)
        XCTAssertNil(store.sessions(for: "test").first { $0.id == first.id }?.claudeSessionID,
                     "and the dead id is taken off the chat, so it is said once")
    }

    func testAChatWhoseSessionIsStillThereSaysNothing() async throws {
        await say("hello", answeredFrom: "cli-1")
        let first = try XCTUnwrap(vm.currentSession)
        await vm.startNewChat()

        await vm.switchToSession(first)

        XCTAssertFalse(saidTheSessionHasGone)
    }

    // MARK: - A routine's chat

    func testARoutinesFreshChatIsMarkedAndIsNotTheOneReopened() async throws {
        await say("hello", answeredFrom: "cli-1")
        let mine = try XCTUnwrap(vm.currentSession)

        await vm.startNewChat(routine: "Morning brief")
        await say("the brief", answeredFrom: "cli-routine")

        XCTAssertEqual(vm.currentSession?.routine, "Morning brief")
        // What a relaunch does: a view model over the same store.
        let relaunched = ChatViewModel(agentID: "test", projectURL: projectDir, orchestrator: orchestrator)
        relaunched.setupSessionStore(SessionStore(projectDir: projectDir))
        XCTAssertEqual(relaunched.currentSession?.id, mine.id)
        XCTAssertEqual(relaunched.claudeSessionID, "cli-1")
    }

    // MARK: - The context figure

    func testThereIsNoContextFigureBeforeATurnHasMeasuredOne() {
        XCTAssertNil(vm.contextOccupancy)
    }

    /// A turn of several calls reports their sum on `result`; the window holds
    /// only what the last one was sent.
    func testTheContextFigureIsTheLastCallsNotTheTurnsSum() async throws {
        let closing = TokenUsage(inputTokens: 5, outputTokens: 900, cacheCreationTokens: 600, cacheReadTokens: 43_000)
        await say("hello", answeredFrom: "cli-1", closing: closing)

        XCTAssertEqual(vm.contextOccupancy?.tokens, 43_605)
    }

    func testARuntimeThatReportsNoCallOfItsOwnLeavesTheTurnsCounters() async throws {
        await say("hello", answeredFrom: "cli-1")
        XCTAssertEqual(vm.contextOccupancy?.tokens, 152_030)
    }

    func testAnotherChatDoesNotInheritTheFigure() async throws {
        await say("hello", answeredFrom: "cli-1", closing: TokenUsage(inputTokens: 5, cacheReadTokens: 43_000))

        await vm.startNewChat()

        XCTAssertNil(vm.contextOccupancy)
    }
}
