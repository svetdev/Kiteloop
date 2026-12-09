import XCTest
import KiteloopCore
@testable import Kiteloop

/// The `/v1/outcomes…` endpoints over a real loopback socket and a real
/// `ProjectSession`: an outcome created, edited, read with its backlog
/// roll-up, given evidence and moved by a proposal — and each refusal the
/// rules owe a caller. What is asserted is also what landed under the
/// project's `.kiteloop/`.
@MainActor
final class KiteloopControlServerOutcomesTests: XCTestCase {

    private var tempDir: URL!
    private var registry: ControlSessionRegistry!
    private var harness: ControlServerHarness!
    private let token = "control-outcomes-token-" + UUID().uuidString

    override func setUp() async throws {
        tempDir = try makeTemporaryDirectory(prefix: "control-outcomes")
        registry = ControlSessionRegistry()
        harness = try await ControlServerHarness.start(registry: registry, token: token)
    }

    override func tearDown() async throws {
        harness?.stop()
        harness = nil
        registry = nil
    }

    private let hypothesis: [String: Any] = [
        "project": "video-player", "kind": "hypothesis", "title": "Preloading cuts startup",
        "claim": "Preloading the manifest cuts startup", "positiveWhen": "p50 startup drops 20% over a week",
        "servedBy": ["item-1", "item-2", "gone"]
    ]

    // MARK: - Shape

    func testCreatingThenListingReportsStatusAndTheBacklogRollup() async throws {
        let session = try registerProject()

        let (created, body) = try await harness.post("/v1/outcomes", hypothesis)
        XCTAssertEqual(created, 201)
        XCTAssertEqual((body["outcome"] as? [String: Any])?["id"] as? String, "preloading-cuts-startup")

        let (status, list) = try await harness.get("/v1/outcomes?project=video-player")
        XCTAssertEqual(status, 200)
        XCTAssertEqual(list["count"] as? Int, 1)
        let outcome = try XCTUnwrap((list["outcomes"] as? [[String: Any]])?.first)
        XCTAssertEqual(outcome["status"] as? String, "open")
        let backlog = try XCTUnwrap(outcome["backlog"] as? [String: Any])
        XCTAssertEqual(backlog["counts"] as? [String: Int], ["ready": 1, "draft": 1])
        XCTAssertEqual(backlog["missing"] as? [String], ["gone"])
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: session.project.kiteloopDirURL.appending(path: "outcomes.json").path(percentEncoded: false)))
    }

    func testPatchingAJudgedStatusIs409NamingTheProposalsRoute() async throws {
        try registerProject()
        _ = try await harness.post("/v1/outcomes", hypothesis)

        let (status, body) = try await patch(["project": "video-player", "outcome": "preloading-cuts-startup",
                                              "status": "supported"])

        XCTAssertEqual(status, 409)
        XCTAssertTrue((body["error"] as? String)?.contains("POST /v1/outcomes/proposals") == true)
    }

    func testPatchChangesTheFieldsNamedAndDeleteRemovesTheOutcome() async throws {
        try registerProject()
        _ = try await harness.post("/v1/outcomes", hypothesis)

        let (patched, body) = try await patch(["project": "video-player", "outcome": "preloading-cuts-startup",
                                               "title": "Preload the manifest"])
        XCTAssertEqual(patched, 200)
        XCTAssertEqual(body["changed"] as? [String], ["title"])

        let (deleted, _) = try await remove("/v1/outcomes?project=video-player&outcome=preloading-cuts-startup")
        let (again, _) = try await remove("/v1/outcomes?project=video-player&outcome=preloading-cuts-startup")
        XCTAssertEqual(deleted, 200)
        XCTAssertEqual(again, 404)
    }

    // MARK: - Evidence

    func testEvidenceMovesATestCaseAndIsRecordedWithWhoPostedIt() async throws {
        try registerProject()
        _ = try await harness.post("/v1/outcomes", [
            "project": "video-player", "kind": "test-case", "title": "Captions render", "scenario": "Turn captions on",
            "axes": ["platform": ["ios", "android"]]
        ])

        let (status, body) = try await harness.post("/v1/outcomes/evidence", [
            "project": "video-player", "outcome": "captions-render", "method": "automated",
            "cell": ["platform": "ios"], "result": "pass", "source": "ci-42"
        ])

        XCTAssertEqual(status, 201)
        XCTAssertEqual(body["status"] as? String, "partial")
        XCTAssertEqual((body["evidence"] as? [String: Any])?["by"] as? String, "control")
        let (_, history) = try await harness.get("/v1/outcomes/history?project=video-player&outcome=captions-render")
        let events = (history["history"] as? [[String: Any]])?.compactMap { $0["event"] as? String }
        XCTAssertEqual(events, ["statusChanged", "evidenceAdded", "created"])
    }

    func testEvidenceForACellTheAxesDoNotHaveIs400() async throws {
        try registerProject()
        _ = try await harness.post("/v1/outcomes", [
            "project": "video-player", "kind": "test-case", "title": "Captions render", "scenario": "S",
            "axes": ["platform": ["ios", "android"]]
        ])

        let (status, _) = try await harness.post("/v1/outcomes/evidence", [
            "project": "video-player", "outcome": "captions-render", "method": "manual",
            "cell": ["platform": "web"], "result": "pass"
        ])

        XCTAssertEqual(status, 400)
    }

    // MARK: - Proposals

    func testAProposalMovesTheHypothesisOnlyWhenApprovedAndLocksPositiveWhen() async throws {
        try registerProject()
        _ = try await harness.post("/v1/outcomes", hypothesis)

        let (filed, body) = try await harness.post("/v1/outcomes/proposals", [
            "project": "video-player", "outcome": "preloading-cuts-startup", "status": "measuring",
            "reason": "Instrumentation shipped", "files": ["metrics/startup.csv"]
        ])
        XCTAssertEqual(filed, 201)
        let id = try XCTUnwrap((body["proposal"] as? [String: Any])?["id"] as? String)
        let (_, pending) = try await harness.get("/v1/outcomes/proposals?project=video-player")
        XCTAssertEqual(pending["count"] as? Int, 1)

        let (approved, answer) = try await harness.post("/v1/outcomes/proposals/approve", ["project": "video-player", "id": id])
        let (twice, _) = try await harness.post("/v1/outcomes/proposals/approve", ["project": "video-player", "id": id])
        XCTAssertEqual(approved, 200)
        XCTAssertEqual(answer["answer"] as? String, "approved")
        XCTAssertEqual(twice, 404)

        let (locked, _) = try await patch(["project": "video-player", "outcome": "preloading-cuts-startup",
                                           "positiveWhen": "p50 startup drops 5%"])
        XCTAssertEqual(locked, 409)
        let (_, list) = try await harness.get("/v1/outcomes?project=video-player")
        XCTAssertEqual((list["outcomes"] as? [[String: Any]])?.first?["status"] as? String, "measuring")
    }

    func testAnsweringAProposalIsAHumanGate() async throws {
        let (status, _) = try await harness.post("/v1/outcomes/proposals/reject",
                                                 ["project": "video-player", "id": "op-1"], bearer: "not-the-token")
        XCTAssertEqual(status, 401)
        XCTAssertTrue(ControlRouter.match(method: "POST", path: "/v1/outcomes/proposals/approve")?.isHumanGate == true)
    }

    // MARK: - Errors

    func testMissingAndUnknownProjects() async throws {
        try registerProject()
        let (missing, body) = try await harness.get("/v1/outcomes")
        let (unknown, _) = try await harness.get("/v1/outcomes?project=checkout-study")
        let (badLimit, _) = try await harness.get("/v1/outcomes/history?project=video-player&limit=0")
        XCTAssertEqual(missing, 400)
        XCTAssertEqual(body["error"] as? String, "Missing ?project=")
        XCTAssertEqual(unknown, 409)
        XCTAssertEqual(badLimit, 400)
    }

    // MARK: - Helpers

    private func patch(_ body: [String: Any]) async throws -> (Int, [String: Any]) {
        try await harness.send("/v1/outcomes", method: "PATCH", body: body, bearer: harness.token)
    }

    private func remove(_ path: String) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: harness.url(path))
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(harness.token)", forHTTPHeaderField: "Authorization")
        return try await harness.send(request)
    }

    /// A real `ProjectSession` over a throwaway directory named `video-player`,
    /// its backlog holding one ready item and one draft.
    @discardableResult
    private func registerProject() throws -> ProjectSession {
        let root = tempDir.appendingPathComponent("video-player", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let rootURL = URL(fileURLWithPath: root.path(percentEncoded: false), isDirectory: false)
        let project = KiteloopProject(rootURL: rootURL)
        try project.ensureDirectoryExists()
        try """
        # video-player Backlog

        ## Now

        - [ ] item-1 | Preload the manifest | ready | size: S
        - [ ] item-2 | Measure startup | draft | size: S
        """.write(to: root.appending(path: "BACKLOG.md"), atomically: true, encoding: .utf8)

        let eventBus = EventBus(eventsURL: project.eventsURL)
        let orchestrator = Orchestrator(
            runtime: MockAgentRuntime(),
            eventBus: eventBus,
            subscriptionEngine: SubscriptionEngine(eventBus: eventBus),
            memoryManager: MemoryManager(project: project)
        )
        let session = ProjectSession(
            project: project,
            projectURL: rootURL,
            orchestrator: orchestrator,
            sessionStore: SessionStore(projectDir: rootURL),
            knowledgeStore: AgentKnowledgeStore(baseURL: project.knowledgeURL),
            knowledgeIndex: KnowledgeIndex(baseURL: project.knowledgeURL),
            context: ProjectSessionContext(
                runtimeFactory: { MockAgentRuntime() },
                agentCatalogStore: AgentCatalogStore(storageURL: tempDir.appendingPathComponent("catalog.json")),
                packageResolver: nil,
                globalConfigStore: GlobalConfigStore(storageURL: tempDir.appendingPathComponent("global.json")),
                orgManifestLoader: OrgManifestLoader(),
                repoCloneService: RepoCloneService()
            )
        )
        registry.register(session: session, autopilot: BacklogAutopilot())
        return session
    }
}
