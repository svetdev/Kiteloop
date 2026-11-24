import KiteloopCore
import KiteloopTestSupport
import XCTest
@testable import Kiteloop

/// What an intercepted tool call is answered with, for the tools the
/// interceptor answers itself.
@MainActor
final class ToolInterceptorHandleTests: XCTestCase {

    private func orchestrator() -> Orchestrator {
        Orchestrator(runtime: MockAgentRuntime())
    }

    private func answer(_ tool: InterceptedTool, _ input: String, from orchestrator: Orchestrator) async -> String {
        await ToolInterceptor.handle(tool: tool, input: input, agentID: "coder", orchestrator: orchestrator)
    }

    func testInputThatIsNotAJSONObjectIsRefused() async {
        let result = await answer(.askHuman, "not json", from: orchestrator())

        XCTAssertEqual(result, "Error: invalid input JSON")
    }

    func testAskingThePersonHandsOverTheQuestion() async {
        let orchestrator = orchestrator()
        let asked = await answer(.askHuman, #"{"question": "Ship it?"}"#, from: orchestrator)
        let unasked = await answer(.askHuman, "{}", from: orchestrator)

        XCTAssertEqual(asked, "__WAITING_FOR_HUMAN__:Ship it?")
        XCTAssertEqual(unasked, "__WAITING_FOR_HUMAN__:Agent needs your input")
    }

    func testSavingKnowledgeIsNotAnsweredHere() async {
        let result = await answer(.saveKnowledge, "{}", from: orchestrator())

        XCTAssertEqual(result, "Error: save_knowledge must be handled via ChatViewModel")
    }

    // MARK: - recall_knowledge

    func testARecallNeedsAQuery() async {
        let result = await answer(.recallKnowledge, #"{"query": "   "}"#, from: orchestrator())

        XCTAssertEqual(result, "Error: query is required")
    }

    func testARecallWithNoKnowledgeAndNoMemorySaysTheServiceIsMissing() async {
        let result = await answer(.recallKnowledge, #"{"query": "permissions"}"#, from: orchestrator())

        XCTAssertEqual(result, "Error: knowledge recall service not available")
    }

    func testARecallIsAnsweredFromTheAgentsKnowledge() async throws {
        let orchestrator = orchestrator()
        let store = AgentKnowledgeStore(baseURL: try makeTemporaryDirectory(prefix: "interceptor-knowledge"))
        defer { store.stop() }
        orchestrator.configureKnowledgeRecall(store: store)

        let result = await answer(.recallKnowledge, #"{"topic": "permissions"}"#, from: orchestrator)

        XCTAssertFalse(result.hasPrefix("Error:"), result)
        XCTAssertFalse(result.contains("# From your memory"), "an agent with no memory is shown none")
    }

    // MARK: - discover_agents

    func testADiscoveryNeedsAQuery() async {
        let result = await answer(.discoverAgents, "{}", from: orchestrator())

        XCTAssertEqual(result, "Error: query is required")
    }

    func testADiscoveryWithNoCardsToSearchSaysSo() async {
        let result = await answer(.discoverAgents, #"{"query": "review"}"#, from: orchestrator())

        XCTAssertEqual(result, "Error: agent card service not available")
    }

    func testADiscoveryIsAnsweredAsAJSONListOfAgents() async throws {
        let orchestrator = orchestrator()
        let store = AgentKnowledgeStore(baseURL: try makeTemporaryDirectory(prefix: "interceptor-cards"))
        defer { store.stop() }
        orchestrator.configureAgentCards(knowledgeStore: store)

        let result = await answer(.discoverAgents, #"{"query": "review", "projectID": "p", "limit": 3}"#, from: orchestrator)

        let found = try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [Any]
        XCTAssertEqual(found?.count, 0, "nobody is registered, so nobody matches: \(result)")
    }
}
