import KiteloopCore
import KiteloopTestSupport
import XCTest
@testable import Kiteloop

/// `GET /v1/worktrees`, `POST /v1/worktrees/remove` and `POST /v1/worktrees/prune`
/// over a real loopback socket, with git answered by a script: a project's own
/// checkout, one worktree whose work has landed and one that still holds commits.
@MainActor
final class KiteloopControlServerWorktreesTests: XCTestCase {

    private var tempDir: URL!
    private var registry: ControlSessionRegistry!
    private var harness: ControlServerHarness!
    private var root: URL!

    override func setUp() async throws {
        tempDir = try makeTemporaryDirectory(prefix: "control-worktrees")
        registry = ControlSessionRegistry()
        harness = try await ControlServerHarness.start(registry: registry, token: "worktrees-" + UUID().uuidString)
        root = try registerProject(named: "alpha")
    }

    override func tearDown() async throws {
        harness?.stop()
        harness = nil
        registry = nil
    }

    /// git for the project: `removed` is what a removal has taken so far.
    private final class Git: @unchecked Sendable {
        var removed: Set<String> = []
        let root: String

        init(root: String) { self.root = root }

        func answer(_ call: ScriptedSubprocessRunner.Call) -> ScriptedSubprocessRunner.Answer {
            let arguments = call.arguments
            if arguments.contains("list") {
                let blocks = ["worktree \(root)\nHEAD \(String(repeating: "a", count: 40))\nbranch refs/heads/main"]
                    + [("/hand/landed", "b1", "fix/landed"), ("/hand/ahead", "b2", "try/ahead")]
                    .filter { !removed.contains($0.0) }
                    .map { "worktree \($0.0)\nHEAD \($0.1)\nbranch refs/heads/\($0.2)" }
                return .init(output: blocks.joined(separator: "\n\n") + "\n")
            }
            if arguments.contains("rev-list") { return .init(output: (arguments.last ?? "").hasSuffix("b2") ? "2\n" : "0\n") }
            if arguments.contains("log") { return .init(output: "1800000000\n") }
            if arguments.contains("remove") { removed.insert(arguments.last ?? "") }
            return .init()
        }
    }

    private func withGit<T>(_ body: (Git) async throws -> T) async rethrows -> T {
        let git = Git(root: root.path(percentEncoded: false))
        return try await withScriptedSubprocesses(ScriptedSubprocessRunner { git.answer($0) }) { try await body(git) }
    }

    // MARK: - Listing

    func testAProjectsWorktreesAreListedWithWhereEachStands() async throws {
        let (status, body) = try await withGit { _ in try await harness.get("/v1/worktrees?project=alpha") }

        XCTAssertEqual(status, 200)
        XCTAssertEqual(body["project"] as? String, "alpha")
        XCTAssertEqual(body["base"] as? String, "HEAD")
        XCTAssertEqual(body["removable"] as? Int, 1)
        let worktrees = try XCTUnwrap(body["worktrees"] as? [[String: Any]])
        XCTAssertEqual(worktrees.map { $0["standing"] as? String }, ["main", "removable", "keep"])
        XCTAssertEqual(worktrees[2]["reason"] as? String, "2 commits not on aaaaaaa")
        XCTAssertEqual(worktrees[1]["branch"] as? String, "fix/landed")
    }

    func testAListingNeedsAProjectThatIsOpen() async throws {
        let (missing, _) = try await harness.get("/v1/worktrees")
        let (closed, body) = try await harness.get("/v1/worktrees?project=beta")

        XCTAssertEqual(missing, 400)
        XCTAssertEqual(closed, 409)
        XCTAssertEqual(body["error"] as? String, "Project not open in Kiteloop: beta")
    }

    func testAFolderGitCannotListIsRefused() async throws {
        let none = ScriptedSubprocessRunner { _ in .init(status: 128) }

        let (status, _) = try await withScriptedSubprocesses(none) { try await harness.get("/v1/worktrees?project=alpha") }

        XCTAssertEqual(status, 409)
    }

    // MARK: - Removing

    func testAWorktreeWhoseWorkLandedIsRemoved() async throws {
        try await withGit { git in
            let (status, body) = try await harness.post("/v1/worktrees/remove", ["project": "alpha", "path": "/hand/landed"])

            XCTAssertEqual(status, 200)
            XCTAssertEqual((body["removed"] as? [String: Any])?["branch"] as? String, "fix/landed")
            XCTAssertEqual(git.removed, ["/hand/landed"])
        }
    }

    func testAWorktreeThatHoldsCommitsIsRefusedWithWhatItHolds() async throws {
        try await withGit { git in
            let (status, body) = try await harness.post("/v1/worktrees/remove", ["project": "alpha", "path": "/hand/ahead"])

            XCTAssertEqual(status, 409)
            XCTAssertEqual(body["error"] as? String, "Not removed: 2 commits not on aaaaaaa")
            XCTAssertTrue(git.removed.isEmpty)
        }
    }

    func testARemovalNeedsAPath() async throws {
        let (status, _) = try await harness.post("/v1/worktrees/remove", ["project": "alpha"])

        XCTAssertEqual(status, 400)
    }

    // MARK: - Pruning

    func testAPruneTakesOnlyTheWorktreesNothingWouldBeLostWith() async throws {
        try await withGit { git in
            let (status, body) = try await harness.post("/v1/worktrees/prune", ["project": "alpha"])

            XCTAssertEqual(status, 200)
            XCTAssertEqual(body["count"] as? Int, 1)
            XCTAssertEqual(git.removed, ["/hand/landed"])
        }
    }

    func testAPruneNeedsAProjectThatIsOpen() async throws {
        let (missing, _) = try await harness.post("/v1/worktrees/prune", [:])
        let (closed, _) = try await harness.post("/v1/worktrees/prune", ["project": "beta"])

        XCTAssertEqual(missing, 400)
        XCTAssertEqual(closed, 409)
    }

    // MARK: - Fixtures

    private func registerProject(named name: String) throws -> URL {
        let folder = tempDir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rootURL = URL(fileURLWithPath: folder.path(percentEncoded: false), isDirectory: false)
        let project = KiteloopProject(rootURL: rootURL)
        try project.ensureDirectoryExists()
        let eventBus = EventBus(eventsURL: project.eventsURL)
        let orchestrator = Orchestrator(
            runtime: MockAgentRuntime(), eventBus: eventBus,
            subscriptionEngine: SubscriptionEngine(eventBus: eventBus), memoryManager: MemoryManager(project: project))
        let context = ProjectSessionContext(
            runtimeFactory: { MockAgentRuntime() },
            agentCatalogStore: AgentCatalogStore(storageURL: tempDir.appending(path: "catalog.json")),
            packageResolver: nil,
            globalConfigStore: GlobalConfigStore(storageURL: tempDir.appending(path: "config.json")),
            orgManifestLoader: OrgManifestLoader(),
            repoCloneService: RepoCloneService())
        let session = ProjectSession(
            project: project, projectURL: rootURL, orchestrator: orchestrator,
            sessionStore: SessionStore(projectDir: rootURL),
            knowledgeStore: AgentKnowledgeStore(baseURL: project.knowledgeURL),
            knowledgeIndex: KnowledgeIndex(baseURL: project.knowledgeURL), context: context)
        registry.register(session: session, autopilot: BacklogAutopilot())
        return rootURL
    }
}
