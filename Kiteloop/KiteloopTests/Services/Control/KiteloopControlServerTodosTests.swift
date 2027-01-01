import XCTest
import KiteloopCore
import KiteloopTestSupport
@testable import Kiteloop

/// The person's to-dos over the control API, where they and an unacknowledged
/// alarm stand in the one waiting list, a project's overview in one read, and
/// the morning's push — answered in process through `handle(_:)`.
@MainActor
final class KiteloopControlServerTodosTests: XCTestCase {

    private var tempDir: URL!
    private var registry: ControlSessionRegistry!
    private var tokens: ControlScopedTokens!
    private var server: KiteloopControlServer!
    private var center: NoticeCenter!
    private var board: TodoBoard!
    private var pushed: [Notice] = []
    private let token = "control-token-todos"
    /// Thursday 24 December 2026, 19:00 UTC.
    private var now = Date(timeIntervalSince1970: 1_798_138_800)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    override func setUp() async throws {
        tempDir = try makeTemporaryDirectory(prefix: "control-todos")
        registry = ControlSessionRegistry()
        tokens = ControlScopedTokens(url: tempDir.appending(path: "control-scoped-tokens.json"))
        center = NoticeCenter()
        center.log = NoticeLog(url: tempDir.appending(path: "notices.jsonl"))
        center.push = { [unowned self] notice, _ in
            self.pushed.append(notice)
            return "sent to 1 phone(s)"
        }
        center.banner = { _ in }
        center.now = { [unowned self] in self.now }
        board = TodoBoard()
        board.now = { [unowned self] in self.now }
        board.calendar = { [unowned self] in self.calendar }
        server = KiteloopControlServer(registry: registry, token: token, scopedTokens: tokens)
        server.notices = center
        server.todos = board
    }

    // MARK: - The to-dos

    func testAToDoIsAddedListedDoneReopenedAndRemoved() async throws {
        let session = try registerProject(named: "house")

        let added = await call("POST", "/v1/todos", body: ["project": "house", "title": "Order paint",
                                                           "note": "exterior white", "due": "2026-12-28"])
        XCTAssertEqual(added.status, 200)
        XCTAssertEqual(added.json["id"] as? String, "order-paint")
        XCTAssertEqual(added.json["addedBy"] as? String, "control")
        XCTAssertEqual([added.json["open"] as? Bool, added.json["due"] as? Bool], [true, false])
        _ = await call("POST", "/v1/todos", body: ["project": "house", "title": "Call the plumber"])

        let listed = await call("GET", "/v1/todos", query: ["project": "house"])
        XCTAssertEqual((listed.json["todos"] as? [[String: Any]])?.map { $0["id"] as? String },
                       ["call-the-plumber", "order-paint"], "the one due comes first")
        XCTAssertEqual([listed.json["open"] as? Int, listed.json["due"] as? Int], [2, 1])
        XCTAssertEqual(try String(contentsOf: TodoStore(projectRoot: session.project.rootURL).url, encoding: .utf8), """
        # To do

        - [ ] Order paint | id:order-paint | due:2026-12-28 | by:control | added:2026-12-24
          exterior white
        - [ ] Call the plumber | id:call-the-plumber | by:control | added:2026-12-24

        """)

        let done = await call("POST", "/v1/todos/call-the-plumber/done", query: ["project": "house"])
        XCTAssertEqual([done.status, done.json["open"] as? Bool == false ? 1 : 0], [200, 1])
        XCTAssertEqual(done.json["doneOn"] as? String, "2026-12-24")
        let open = await call("GET", "/v1/todos", query: ["project": "house"])
        let all = await call("GET", "/v1/todos", query: ["project": "house", "all": "true"])
        XCTAssertEqual((open.json["todos"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual((all.json["todos"] as? [[String: Any]])?.count, 2)

        let reopened = await call("POST", "/v1/todos/call-the-plumber/reopen", body: ["project": "house"])
        XCTAssertEqual(reopened.json["open"] as? Bool, true)
        let removed = await call("DELETE", "/v1/todos/order-paint", query: ["project": "house"])
        XCTAssertEqual(removed.json["removed"] as? String, "order-paint")
        XCTAssertEqual(board.todos(in: session.project.rootURL).map(\.id), ["call-the-plumber"])
    }

    func testWhatCannotBeDoneIsRefusedSayingWhy() async throws {
        _ = try registerProject(named: "house")

        let untitled = await call("POST", "/v1/todos", body: ["project": "house"])
        let both = await call("POST", "/v1/todos", body: ["project": "house", "title": "t", "due": "2026-12-28",
                                                          "repeat": "monthly:last"])
        let nowhere = await call("POST", "/v1/todos", body: ["project": "barn", "title": "t"])
        let unnamed = await call("GET", "/v1/todos")
        let missing = await call("POST", "/v1/todos/nope/done", query: ["project": "house"])
        let gone = await call("DELETE", "/v1/todos/nope", query: ["project": "house"])

        XCTAssertEqual([untitled.status, both.status, nowhere.status, unnamed.status, missing.status, gone.status],
                       [400, 400, 404, 400, 404, 404])
        XCTAssertEqual(untitled.json["error"] as? String, "\"title\" is what there is to do")
        XCTAssertEqual(both.json["error"] as? String, "a to-do takes \"due\" or \"repeat\", not both")
        XCTAssertEqual(missing.json["error"] as? String, "No to-do nope")
    }

    func testAReadTokenListsAndAnOperateTokenAddsAndTicks() async throws {
        _ = try registerProject(named: "house")
        let read = tokens.mint(name: "dashboard", scope: .read).token
        let operate = tokens.mint(name: "sensors", scope: .operate).token

        let refused = await call("POST", "/v1/todos", body: ["project": "house", "title": "t"], bearer: read)
        let added = await call("POST", "/v1/todos", body: ["project": "house", "title": "Change the filter"], bearer: operate)
        let listed = await call("GET", "/v1/todos", query: ["project": "house"], bearer: read)
        let ticked = await call("POST", "/v1/todos/change-the-filter/done", query: ["project": "house"], bearer: operate)
        let anonymous = await call("GET", "/v1/todos", query: ["project": "house"], bearer: nil)

        XCTAssertEqual([refused.status, added.status, listed.status, ticked.status, anonymous.status],
                       [403, 200, 200, 200, 401])
        XCTAssertEqual(added.json["addedBy"] as? String, "sensors (operate)")
    }

    func testAToDoThatRepeatsComesBackWhenItsDayFalls() async throws {
        let session = try registerProject(named: "vault")
        _ = await call("POST", "/v1/todos", body: ["project": "vault", "title": "Review the summary", "repeat": "monthly:last"])

        let before = await call("GET", "/v1/todos", query: ["project": "vault"])
        now = now.addingTimeInterval(7 * 86_400)
        let atMonthEnd = await call("GET", "/v1/todos", query: ["project": "vault"])
        _ = await call("POST", "/v1/todos/review-the-summary/done", query: ["project": "vault"])
        let ticked = await call("GET", "/v1/todos", query: ["project": "vault"])
        now = now.addingTimeInterval(31 * 86_400)
        let nextMonth = await call("GET", "/v1/todos", query: ["project": "vault"])

        XCTAssertEqual([before, atMonthEnd, ticked, nextMonth].map { $0.json["due"] as? Int }, [0, 1, 0, 1])
        XCTAssertEqual(TodoStore(projectRoot: session.project.rootURL).all().first?.done, "2026-12-31")
    }

    // MARK: - The one waiting list

    func testADueToDoAndAnAlarmStandInTheWaitingListUntilEachIsCleared() async throws {
        _ = try registerProject(named: "house")
        _ = await call("POST", "/v1/todos", body: ["project": "house", "title": "Order paint"])
        _ = await call("POST", "/v1/todos", body: ["project": "house", "title": "Later", "due": "2027-01-15"])
        let leak = await center.raise(Notice(id: "leak", at: now, title: "Water on the floor", text: "Sensor 3",
                                             source: "sensors", project: "house", urgency: .alarm))
        await center.raise(Notice(id: "stray", at: now, title: "Disk full", text: "", source: "mac", urgency: .alarm))

        let waiting = await call("GET", "/v1/attention")
        let rows = try XCTUnwrap(waiting.json["rows"] as? [[String: Any]])
        XCTAssertEqual(waiting.json["summary"] as? String, "2 alarms · 1 to do")
        let todo = try XCTUnwrap(rows.first { $0["kind"] as? String == "todo" })
        XCTAssertEqual(todo["todoId"] as? String, "order-paint")
        XCTAssertEqual(todo["answer"] as? [String: String], ["method": "POST", "path": "/v1/todos/order-paint/done"])
        let alarm = try XCTUnwrap(rows.first { $0["noticeId"] as? String == leak.id })
        XCTAssertEqual(alarm["kind"] as? String, "alarm")
        XCTAssertEqual(alarm["caller"] as? String, "sensors")
        XCTAssertEqual((alarm["project"] as? [String: Any])?["name"] as? String, "house")
        XCTAssertEqual(alarm["answer"] as? [String: String], ["method": "POST", "path": "/v1/notices/leak/acknowledge"])
        let stray = try XCTUnwrap(rows.first { $0["noticeId"] as? String == "stray" })
        XCTAssertEqual((stray["project"] as? [String: Any])?["name"] as? String, "Kiteloop",
                       "an alarm that names no open project is the app's")

        _ = await call("POST", "/v1/todos/order-paint/done", query: ["project": "house"])
        _ = await call("POST", "/v1/notices/leak/acknowledge")
        _ = await call("POST", "/v1/notices/stray/acknowledge")
        let after = await call("GET", "/v1/attention")
        XCTAssertEqual(after.json["count"] as? Int, 0)
    }

    func testAClickedRowGoesToItsCardItsButtonOrItsProject() {
        let house = WaitingOnYou.ProjectReading(
            id: "/p/house", name: "house", path: "/p/house",
            alarms: [.init(id: "leak", title: "Water on the floor", source: "sensors")],
            todos: [.init(id: "paint", title: "Order paint")])
        let rows = WaitingOnYou.capture(projects: [house], alarms: [.init(id: "stray", title: "Disk full", source: "mac")]).rows
        var taken: [String] = []

        for row in rows {
            WaitingGateRoute.take(row, change: { taken.append("change \($0)") },
                                  acknowledge: { taken.append("acknowledge \($0)") },
                                  open: { taken.append("open \($0)") })
        }

        XCTAssertEqual(taken.sorted(), ["acknowledge stray", "open /p/house", "open /p/house"],
                       "an alarm with a project is acknowledged on that project's Overview")
    }

    // MARK: - The numbers

    func testAReadingIsWrittenDownListedShownOnTheOverviewAndItsGoalSaidOnce() async throws {
        _ = try registerProject(named: "house")

        let first = await call("POST", "/v1/numbers", body: ["project": "house", "name": "stars", "value": 48,
                                                             "label": "GitHub stars", "goal": 50])
        XCTAssertEqual(first.status, 200)
        XCTAssertEqual([first.json["label"] as? String, first.json["name"] as? String], ["GitHub stars", "stars"])
        XCTAssertEqual(first.json["reachedGoal"] as? Bool, false)
        XCTAssertTrue(pushed.isEmpty)

        now += 3600
        let second = await call("POST", "/v1/numbers", body: ["project": "house", "name": "stars", "value": 51])
        XCTAssertEqual(second.json["change"] as? Double, 3)
        XCTAssertEqual(pushed.map(\.text), ["GitHub stars reached 50: now 51"])
        XCTAssertEqual(pushed.first?.project, "house")
        now += 3600
        _ = await call("POST", "/v1/numbers", body: ["project": "house", "name": "stars", "value": 52])
        XCTAssertEqual(pushed.count, 1, "over its goal already: said once")

        let listed = await call("GET", "/v1/numbers", query: ["project": "house"])
        XCTAssertEqual((listed.json["numbers"] as? [[String: Any]])?.map { $0["value"] as? Double }, [52])
        let overview = await call("GET", "/v1/overview", query: ["project": "house"])
        XCTAssertEqual((overview.json["numbers"] as? [[String: Any]])?.first?["goal"] as? Double, 50)

        let refused = await call("POST", "/v1/numbers", body: ["project": "house", "name": "my stars", "value": 1])
        XCTAssertEqual(refused.status, 400)
        let nothing = await call("POST", "/v1/numbers", body: ["project": "house", "name": "stars"])
        XCTAssertEqual(nothing.status, 400)
        let removed = await call("DELETE", "/v1/numbers/stars", query: ["project": "house"])
        XCTAssertEqual(removed.json["removed"] as? String, "stars")
        let gone = await call("DELETE", "/v1/numbers/stars", query: ["project": "house"])
        XCTAssertEqual(gone.status, 404)
    }

    func testANumbersLineRunsFromItsLowestValueAtTheBottomToItsHighestAtTheTop() {
        let rect = CGRect(x: 0, y: 0, width: 60, height: 20)
        let rising = NumberLine(values: [10, 20, 30]).path(in: rect).boundingRect
        XCTAssertEqual([rising.minX, rising.maxX, rising.minY, rising.maxY], [0, 60, 0, 20])
        XCTAssertEqual(NumberLine(values: [5, 5]).path(in: rect).boundingRect.midY, 10, "a number that did not move is a level line")
        XCTAssertTrue(NumberLine(values: [5]).path(in: rect).isEmpty, "one value is no line")
    }

    // MARK: - The overview

    func testTheOverviewIsAProjectInOneRead() async throws {
        let session = try registerProject(named: "house", items: ["- [ ] item-1 | Paint the fence | ready"])
        session.orchestrator.addAgent(Agent(name: "Watcher", model: "sonnet", systemPrompt: "", tools: [], denied: [],
                                            permissionMode: "auto"))
        _ = await call("POST", "/v1/todos", body: ["project": "house", "title": "Order paint"])
        await center.raise(Notice(id: "leak", at: now, title: "Water on the floor", text: "", source: "sensors",
                                  project: "house", urgency: .alarm))
        await center.raise(Notice(id: "ok", at: now, title: "Humidity back to normal", text: "", source: "sensors",
                                  project: "house"))
        try await eventually("the backlog to be read") { session.backlogViewModel.backlogFile != nil }

        let overview = await call("GET", "/v1/overview", query: ["project": "house"])

        XCTAssertEqual(overview.status, 200)
        XCTAssertEqual(overview.json["project"] as? String, "house")
        XCTAssertEqual((overview.json["todos"] as? [[String: Any]])?.map { $0["title"] as? String }, ["Order paint"])
        XCTAssertEqual((overview.json["waiting"] as? [[String: Any]])?.compactMap { $0["kind"] as? String }.sorted(),
                       ["alarm", "todo"])
        let agent = try XCTUnwrap((overview.json["onDuty"] as? [[String: Any]])?.first)
        XCTAssertEqual([agent["name"] as? String, agent["standing"] as? String], ["Watcher", "On call"])
        XCTAssertEqual((overview.json["latest"] as? [[String: Any]])?.map { $0["id"] as? String }, ["ok"])
        XCTAssertEqual((overview.json["work"] as? [String: Any])?["ready"] as? Int, 1)
        XCTAssertEqual(overview.json["summary"] as? String, "1 agent · 1 to do · 1 waiting on you")
        let closed = await call("GET", "/v1/overview", query: ["project": "barn"])
        XCTAssertEqual(closed.status, 404)
    }

    func testTheOverviewsAreEveryOpenProjectInTabOrder() async throws {
        let house = try registerProject(named: "house")
        let barn = try registerProject(named: "barn")
        registry.projectOrder = [house.project.id, barn.project.id]
        _ = await call("POST", "/v1/todos", body: ["project": "barn", "title": "Order hay"])

        let overviews = await call("GET", "/v1/overviews")

        XCTAssertEqual(overviews.status, 200)
        let projects = try XCTUnwrap(overviews.json["projects"] as? [[String: Any]])
        XCTAssertEqual(projects.map { $0["project"] as? String }, ["house", "barn"])
        XCTAssertEqual(projects.map { ($0["todos"] as? [[String: Any]])?.count }, [0, 1])
        XCTAssertNotNil(projects.first?["summary"] as? String)
    }

    // MARK: - The morning's push

    private func nagger() -> TodoNagger {
        let nagger = TodoNagger()
        nagger.board = board
        nagger.center = center
        nagger.projects = { [registry] in
            registry!.openProjects.map { ($0.session.project.rootURL.lastPathComponent, $0.session.project.rootURL) }
        }
        return nagger
    }

    func testTheMorningNamesWhatIsDueOncePerProjectAndNotAgainAfterARelaunch() async throws {
        _ = try registerProject(named: "house")
        _ = try registerProject(named: "vault")
        _ = await call("POST", "/v1/todos", body: ["project": "house", "title": "Order paint"])
        _ = await call("POST", "/v1/todos", body: ["project": "house", "title": "Quiet one", "nag": "quiet"])
        _ = await call("POST", "/v1/todos", body: ["project": "house", "title": "Later", "due": "2027-01-15"])
        let morning = try RoutineSchedule.parse(Routine.Trigger(at: "08:00")).get()

        await nagger().look(now: now, schedule: morning).value
        await nagger().look(now: now.addingTimeInterval(600), schedule: morning).value

        XCTAssertEqual(pushed.map(\.title), ["1 to do in house"], "a project with nothing due is not pushed for")
        XCTAssertEqual(pushed.first?.text, "• Order paint")
        XCTAssertEqual(pushed.first?.urgency, .normal)
        XCTAssertEqual(pushed.first?.project, "house")

        now = now.addingTimeInterval(86_400)
        _ = await call("POST", "/v1/todos", body: ["project": "house", "title": "Pay the roofer", "nag": "urgent"])
        await nagger().look(now: now, schedule: morning).value
        XCTAssertEqual(pushed.last?.title, "2 to do in house")
        XCTAssertEqual(pushed.last?.urgency, .timeSensitive, "an urgent one is shown through a Focus")
        XCTAssertEqual(center.waitingCount, 0, "and waits for nobody to acknowledge it: the to-do is what waits")
    }

    func testBeforeTheMorningsTimeNothingIsSent() async throws {
        _ = try registerProject(named: "house")
        _ = await call("POST", "/v1/todos", body: ["project": "house", "title": "Order paint"])
        let evening = try RoutineSchedule.parse(Routine.Trigger(at: "23:00")).get()

        await nagger().look(now: now, schedule: evening).value

        XCTAssertTrue(pushed.isEmpty)
    }

    func testAFileEditedByHandIsReadAgain() async throws {
        let session = try registerProject(named: "house")
        let root = session.project.rootURL
        XCTAssertEqual(board.todos(in: root), [])
        try await eventually("the first reading") { self.board.byRoot.count == 1 }
        let store = TodoStore(projectRoot: root)
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "- [ ] Typed by hand\n".write(to: store.url, atomically: true, encoding: .utf8)

        board.reloadAll()
        XCTAssertEqual(TodoBoard.key(root), TodoBoard.key(root.appending(path: "", directoryHint: .isDirectory)),
                       "a folder is one project whether or not its URL ends in a slash")

        try await eventually("the hand-typed line") { self.board.todos(in: root).map(\.id) == ["typed-by-hand"] }
        XCTAssertEqual(session.waitingReading(pending: [], notices: center, board: board).todos.map(\.title), ["Typed by hand"])
    }

    // MARK: - Helpers

    private func call(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any] = [:],
                      bearer: String? = "control-token-todos") async -> (status: Int, json: [String: Any]) {
        var headers: [String: String] = [:]
        if let bearer { headers["authorization"] = "Bearer \(bearer)" }
        let data = body.isEmpty ? Data() : (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        let response = await server.handle(HTTPServer.Request(method: method, path: path, query: query,
                                                              headers: headers, body: data))
        return (response.status, (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:])
    }

    private func registerProject(named name: String, items: [String] = []) throws -> ProjectSession {
        let root = tempDir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let rootURL = URL(fileURLWithPath: root.path(percentEncoded: false), isDirectory: false)
        let project = KiteloopProject(rootURL: rootURL)
        try project.ensureDirectoryExists()
        if !items.isEmpty {
            try "# \(name) Backlog\n\n## Now\n\n\(items.joined(separator: "\n"))\n"
                .write(to: root.appending(path: "BACKLOG.md"), atomically: true, encoding: .utf8)
        }
        let runtime = MockAgentRuntime()
        let eventBus = EventBus(eventsURL: project.eventsURL)
        let orchestrator = Orchestrator(runtime: runtime, eventBus: eventBus,
                                        subscriptionEngine: SubscriptionEngine(eventBus: eventBus),
                                        memoryManager: MemoryManager(project: project))
        orchestrator.configureNotifications(notificationsURL: project.notificationsURL)
        let session = ProjectSession(
            project: project, projectURL: rootURL, orchestrator: orchestrator,
            sessionStore: SessionStore(projectDir: rootURL),
            knowledgeStore: AgentKnowledgeStore(baseURL: project.knowledgeURL),
            knowledgeIndex: KnowledgeIndex(baseURL: project.knowledgeURL),
            context: ProjectSessionContext(
                runtimeFactory: { runtime },
                agentCatalogStore: AgentCatalogStore(storageURL: tempDir.appendingPathComponent("catalog-\(name).json")),
                packageResolver: nil,
                globalConfigStore: GlobalConfigStore(storageURL: tempDir.appendingPathComponent("global-\(name).json")),
                orgManifestLoader: OrgManifestLoader(),
                repoCloneService: RepoCloneService()))
        registry.register(session: session, autopilot: BacklogAutopilot())
        return session
    }
}
