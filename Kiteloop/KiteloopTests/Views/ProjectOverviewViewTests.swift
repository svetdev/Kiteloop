import SwiftUI
import XCTest
@testable import Kiteloop
import KiteloopCore

/// The Overview page's reading of a project, and where its rows lead.
@MainActor
final class ProjectOverviewViewTests: XCTestCase {

    private let team: [ProjectOverview.Member] = [
        .init(id: "a1", name: "Claude", state: .idle), .init(id: "a2", name: "Coach", state: .idle)
    ]

    private func notice(agent: String? = nil, routine: String? = nil) -> Notice {
        Notice(at: Date(), title: "t", text: "", source: "s", agent: agent, routine: routine)
    }

    func testAProjectOpensToItsOverview() {
        XCTAssertEqual(ProjectSession.overviewScreenID, "__overview__")
    }

    func testAnAgentIsStoppedBeforeItIsWorkingAndIdleOtherwise() {
        XCTAssertEqual(ProjectSession.member(id: "a", name: "A", isStopped: true, isWorking: true).state, .stopped)
        XCTAssertEqual(ProjectSession.member(id: "a", name: "A", isStopped: false, isWorking: true).state, .working)
        XCTAssertEqual(ProjectSession.member(id: "a", name: "A", isStopped: false, isWorking: false).state, .idle)
    }

    func testANoticeLeadsToItsAgentsChatElseToRoutinesElseNowhere() {
        XCTAssertEqual(ProjectOverviewView.destination(for: notice(agent: "coach", routine: "gi"), members: team), .agent("a2"))
        XCTAssertEqual(ProjectOverviewView.destination(for: notice(agent: "a1"), members: team), .agent("a1"))
        XCTAssertEqual(ProjectOverviewView.destination(for: notice(agent: "Gone", routine: "gi"), members: team), .routines)
        XCTAssertNil(ProjectOverviewView.destination(for: notice(), members: team), "a script's notice has no page of its own")
    }

    func testTheBacklogsOpenWorkIsCountedByWhereItStands() throws {
        let text = """
        ---
        project: demo
        ---
        ## Now
        - [ ] a | one | ready
        - [ ] b | two | ready
        - [ ] c | three | active
        - [ ] d | four | in-review
        - [ ] e | five | awaiting-approval
        - [ ] f | six | blocked
        - [x] g | seven | done
        - [ ] h | eight | draft
        """
        let file = BacklogParser.parse(text)

        let work = try XCTUnwrap(ProjectSession.work(in: file, running: true))

        XCTAssertEqual(work, ProjectOverview.Work(ready: 2, inProgress: 2, atApproval: 1, blocked: 1, running: true))
        XCTAssertNil(ProjectSession.work(in: nil, running: false), "a project with no backlog has no work section")
    }

    func testRaisingAndAcknowledgingMoveTheCentersRevisionSoThePageReadsAgain() async throws {
        let center = NoticeCenter()
        center.log = NoticeLog(url: try makeTemporaryDirectory(prefix: "overview").appending(path: "notices.jsonl"))
        center.push = { _, _ in "no phone" }
        center.banner = { _ in }
        let before = center.revision

        let raised = await center.raise(Notice(at: Date(), title: "Leak", text: "", source: "house", urgency: .alarm))
        let afterRaise = center.revision
        _ = center.acknowledge(raised.id)

        XCTAssertGreaterThan(afterRaise, before)
        XCTAssertGreaterThan(center.revision, afterRaise)
    }

    // MARK: - The page drawn

    private func center(holding notices: [Notice]) throws -> NoticeCenter {
        let center = NoticeCenter()
        center.log = NoticeLog(url: try makeTemporaryDirectory(prefix: "overview").appending(path: "notices.jsonl"))
        center.push = { _, _ in "no phone" }
        center.banner = { _ in }
        notices.forEach(center.log.append)
        return center
    }

    private func host(_ view: ProjectOverviewView) -> (NSHostingView<ProjectOverviewView>, NSWindow) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 1400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        return (host, window)
    }

    func testThePageDrawsEverySectionAProjectHasAndItsCardsLeadSomewhere() async throws {
        let now = Date()
        let gi = Routine(id: "gi", name: "Gi focus", project: "vault", agent: "Coach", prompt: "p",
                         trigger: .init(at: "08:28"), armed: true)
        let orphan = Routine(id: "orphan", name: "Orphan", project: "vault", agent: "Ghost", prompt: "p",
                             trigger: .init(every: 30))
        let reading = ProjectOverview.Reading(
            members: team + [.init(id: "a3", name: "Reviewer", state: .working), .init(id: "a4", name: "Idle", state: .stopped)],
            routines: [gi, orphan],
            runs: [RoutineRun(routine: "gi", scheduledFor: nil, at: now, outcome: .started, finishedAt: now, reply: "three points")],
            projectNames: ["vault"],
            work: ProjectOverview.Work(ready: 2, atApproval: 1, running: true),
            todos: [Todo(id: "paint", title: "Order paint", note: "white", due: "2026-12-01", addedBy: "Coach", added: "2026-11-20"),
                    Todo(id: "later", title: "Later", due: "2099-01-01", added: "2026-11-20")],
            today: "2026-12-24",
            next: { _ in now.addingTimeInterval(3600) })
        let center = try center(holding: [
            Notice(at: now, title: "Water on the floor", text: "Sensor 3", source: "house", project: "vault", urgency: .alarm),
            Notice(at: now, title: "Gi focus", text: "three points", source: "routine", project: "vault", agent: "Coach", routine: "gi"),
            Notice(at: now, title: "Build green", text: "", source: "ci", project: "vault")
        ])
        let waiting = WaitingOnYou.capture(projects: [
            .init(id: "/p/vault", name: "vault", path: "/p/vault", gatedItems: [.init(id: "item-1", title: "Ship it")],
                  askingAgents: [.init(id: "a1", name: "Claude")], staleItems: [], pending: [],
                  alarms: [.init(id: "leak", title: "Water on the floor", detail: "Sensor 3", since: now, source: "house")],
                  todos: [.init(id: "paint", title: "Order paint")])
        ]).rows
        var opened: [ProjectOverviewView.Destination] = []

        let (host, window) = host(ProjectOverviewView(projectName: "vault", reading: reading, waiting: waiting,
                                                      center: center, board: TodoBoard(),
                                                      projectRoot: try makeTemporaryDirectory(prefix: "overview-root"),
                                                      open: { opened.append($0) }))
        defer { window.orderOut(nil) }

        try await eventually("the page is laid out") { host.fittingSize.height > 0 }
        XCTAssertEqual(waiting.count, 4)
        let overview = ProjectOverview.capture(reading, notices: center.log.all())
        XCTAssertEqual(overview.alarms.map(\.title), ["Water on the floor"])
        XCTAssertEqual(overview.recent.map(\.title).sorted(), ["Build green", "Gi focus"])
        XCTAssertEqual(overview.cards.map(\.name), ["Coach", "Ghost", "Claude", "Reviewer", "Idle"])
        XCTAssertEqual(waiting.map { ProjectOverviewView.symbol(for: $0.gate) }.sorted(),
                       ["bell.badge.fill", "checkmark.seal", "circle", "questionmark.bubble"])
        XCTAssertEqual(overview.todos.map(\.id), ["paint", "later"])
        XCTAssertEqual(overview.todos.map(\.isDue), [true, false])
        XCTAssertEqual(opened, [], "nothing is opened until a card is clicked")
    }

    func testAProjectWithOnlyItsTeamDrawsTheTeamOnCall() async throws {
        let reading = ProjectOverview.Reading(members: team, routines: [], runs: [], projectNames: ["vault"],
                                              work: nil, next: { _ in nil })

        let (host, window) = host(ProjectOverviewView(projectName: "vault", reading: reading, waiting: [],
                                                      center: try center(holding: []), board: TodoBoard(),
                                                      projectRoot: try makeTemporaryDirectory(prefix: "overview-root"),
                                                      open: { _ in }))
        defer { window.orderOut(nil) }

        try await eventually("the page is laid out") { host.fittingSize.height > 0 }
        XCTAssertTrue(ProjectOverview.capture(reading, notices: []).cards.allSatisfy(\.isOnCall))
    }
}
