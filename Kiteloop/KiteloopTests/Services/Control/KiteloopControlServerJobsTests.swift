import XCTest
import KiteloopCore
import KiteloopTestSupport
@testable import Kiteloop

/// The `/v1/jobs…` endpoints, and filing a job item through
/// `POST /v1/backlog/items`, over a real loopback socket, a real
/// `ProjectSession` and a project root that is a git repository.
@MainActor
final class KiteloopControlServerJobsTests: XCTestCase {

    private var tempDir: URL!
    private var registry: ControlSessionRegistry!
    private var harness: ControlServerHarness!
    private let token = "control-jobs-token-" + UUID().uuidString

    override func setUp() async throws {
        tempDir = try makeTemporaryDirectory(prefix: "control-jobs")
        registry = ControlSessionRegistry()
        harness = try await ControlServerHarness.start(registry: registry, token: token)
    }

    override func tearDown() async throws {
        harness?.stop()
        harness = nil
        registry = nil
    }

    func testListingStartingAndCancellingAJob() async throws {
        let session = try registerProject()

        let (listed, list) = try await harness.get("/v1/jobs?project=lint-app")
        XCTAssertEqual(listed, 200)
        XCTAssertEqual(list["running"] as? [String], [])
        XCTAssertEqual(list["shortJobMaxMinutes"] as? Int, 30)
        let waiting = try XCTUnwrap((list["jobs"] as? [[String: Any]])?.first)
        XCTAssertEqual(waiting["item"] as? String, "pass")
        XCTAssertEqual(waiting["phase"] as? String, "waiting")
        XCTAssertEqual(waiting["slot"] as? String, "long", "no timeout: is long")
        XCTAssertEqual(waiting["waitingFor"] as? String,
                       "waiting for a person to start it — the project's autonomy is below land")

        let (started, job) = try await harness.post("/v1/jobs/start", ["project": "lint-app", "item": "pass"])
        XCTAssertEqual(started, 202, "\(job)")
        XCTAssertEqual(job["phase"] as? String, "running")
        XCTAssertEqual(job["command"] as? String, "sleep 30")
        XCTAssertEqual(session.backlogViewModel.item(withID: "pass")?.status, .active)
        let (_, running) = try await harness.get("/v1/jobs?project=lint-app")
        XCTAssertEqual(running["running"] as? [String], ["pass"])
        let (_, projects) = try await harness.get("/v1/projects")
        let project = try XCTUnwrap((projects["projects"] as? [[String: Any]])?.first)
        let jobs = try XCTUnwrap(project["jobs"] as? [[String: Any]], "a running job is reported beside run")
        XCTAssertEqual(jobs.first?["item"] as? String, "pass")
        XCTAssertEqual(jobs.first?["slot"] as? String, "long")
        let (_, autopilot) = try await harness.get("/v1/autopilot?project=lint-app")
        XCTAssertEqual((autopilot["jobs"] as? [[String: Any]])?.map { $0["item"] as? String }, ["pass"])

        let (again, refusal) = try await harness.post("/v1/jobs/start", ["project": "lint-app", "item": "pass"])
        XCTAssertEqual(again, 409)
        XCTAssertEqual(refusal["error"] as? String, "pass is active — only a ready job starts")

        let (cancelled, stopped) = try await harness.post("/v1/jobs/cancel", ["project": "lint-app", "item": "pass"])
        XCTAssertEqual(cancelled, 200)
        XCTAssertEqual(stopped["phase"] as? String, "cancelled")
        XCTAssertEqual(session.backlogViewModel.item(withID: "pass")?.status, .blocked)
    }

    func testCancellingAJobThatIsNotRunningIs409() async throws {
        try registerProject()
        let (status, body) = try await harness.post("/v1/jobs/cancel", ["project": "lint-app", "item": "pass"])
        XCTAssertEqual(status, 409)
        XCTAssertEqual(body["error"] as? String, "pass has no running job")
    }

    func testListingNeedsAProjectAndASaneLineCount() async throws {
        try registerProject()
        let (missing, _) = try await harness.get("/v1/jobs")
        let (tooMany, _) = try await harness.get("/v1/jobs?project=lint-app&lines=500")
        XCTAssertEqual(missing, 400)
        XCTAssertEqual(tooMany, 400)
    }

    func testFilingAJobItemWritesTheFlowAndTheCommandAtDraft() async throws {
        let session = try registerProject()
        let (status, body) = try await harness.post("/v1/backlog/items", [
            "project": "lint-app", "title": "Second lint pass", "note": "Lint every package.",
            "job": ["run": "./scripts/lint.sh --all", "commit": ["reports/lint.json"], "timeout": "6h"]
        ])
        XCTAssertEqual(status, 201, "\(body)")
        XCTAssertEqual(body["flow"] as? String, "job")
        let id = try XCTUnwrap(body["item"] as? String)
        let item = try XCTUnwrap(session.backlogViewModel.item(withID: id))
        XCTAssertEqual(item.flow, .job)
        XCTAssertEqual(item.status, .draft)
        XCTAssertEqual(session.backlogViewModel.loadDetail(for: item)?.job,
                       JobSpec(run: "./scripts/lint.sh --all", commitPaths: ["reports/lint.json"], timeout: 21600))

        let (bad, refusal) = try await harness.post("/v1/backlog/items", [
            "project": "lint-app", "title": "Broken", "job": ["commit": ["x"]]
        ])
        XCTAssertEqual(bad, 400)
        XCTAssertEqual(refusal["error"] as? String, "\"job\" must be an object with a non-empty \"run\"")
    }

    // MARK: - Fixture

    @discardableResult
    private func registerProject() throws -> ProjectSession {
        let root = tempDir.appendingPathComponent("lint-app", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appending(path: "backlog"), withIntermediateDirectories: true)
        let rootURL = URL(fileURLWithPath: root.path(percentEncoded: false), isDirectory: false)
        let project = KiteloopProject(rootURL: rootURL)
        try project.ensureDirectoryExists()
        try """
        # lint-app Backlog

        ## Now

        - [ ] pass | Full lint pass | flow:job | ready → [detail](backlog/pass.md)
        """.write(to: root.appending(path: "BACKLOG.md"), atomically: true, encoding: .utf8)
        try "---\nrun: sleep 30\n---\n## What\nA pass.\n".write(to: root.appending(path: "backlog/pass.md"),
                                                                atomically: true, encoding: .utf8)
        let path = root.path(percentEncoded: false)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"],
                     ["add", "."], ["commit", "-qm", "base"]] {
            XCTAssertEqual(SubprocessOutput.git(["-C", path] + args).status, 0, "git \(args)")
        }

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
