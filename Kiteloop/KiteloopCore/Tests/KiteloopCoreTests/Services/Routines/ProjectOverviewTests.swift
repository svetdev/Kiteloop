import XCTest
@testable import KiteloopCore

/// The project's Overview page as a value: who is on duty for what, what
/// waits, and the last thing each source said.
final class ProjectOverviewTests: XCTestCase {

    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private func routine(_ id: String, agent: String, armed: Bool = true) -> Routine {
        Routine(id: id, name: id, project: "vault", agent: agent, prompt: "p",
                trigger: Routine.Trigger(at: "08:00"), armed: armed)
    }

    private func run(_ routine: String, _ outcome: RoutineRun.Outcome, at offset: TimeInterval = 0) -> RoutineRun {
        RoutineRun(id: "\(routine)-\(offset)", routine: routine, scheduledFor: nil, at: day.addingTimeInterval(offset), outcome: outcome)
    }

    private func notice(_ id: String, at offset: TimeInterval, routine: String? = nil, source: String = "house",
                        project: String? = nil, urgency: Notice.Urgency = .normal, acknowledged: Bool = false) -> Notice {
        var notice = Notice(id: id, at: day.addingTimeInterval(offset), title: id, text: "", source: source,
                            project: project, routine: routine, urgency: urgency)
        if acknowledged { notice.acknowledgedAt = day }
        return notice
    }

    private func reading(members: [ProjectOverview.Member], routines: [Routine] = [], runs: [RoutineRun] = [],
                         work: ProjectOverview.Work? = nil, next: [String: TimeInterval] = [:]) -> ProjectOverview.Reading {
        let day = day
        return ProjectOverview.Reading(members: members, routines: routines, runs: runs,
                                       projectNames: ["vault", "/Users/me/vault"], work: work,
                                       next: { next[$0.id].map(day.addingTimeInterval) })
    }

    private let team: [ProjectOverview.Member] = [
        .init(id: "a1", name: "Claude", state: .idle),
        .init(id: "a2", name: "Coach", state: .idle),
        .init(id: "a3", name: "Reviewer", state: .working)
    ]

    func testAgentsWithRoutinesComeFirstSoonestFirstAndTheRestAreOnCall() {
        let overview = ProjectOverview.capture(
            reading(members: team,
                    routines: [routine("gi", agent: "coach"), routine("nogi", agent: "a2"), routine("prs", agent: "Reviewer")],
                    next: ["gi": 7200, "nogi": 90000, "prs": 600]),
            notices: [])

        XCTAssertEqual(overview.cards.map(\.name), ["Reviewer", "Coach", "Claude"])
        XCTAssertEqual(overview.cards.map(\.standing), ["Working now", "2 routines", "On call"])
        XCTAssertEqual(overview.cards[1].duties.map(\.id), ["gi", "nogi"], "an agent is named by name or id, in any case")
        XCTAssertEqual(overview.cards[1].next, day.addingTimeInterval(7200))
        XCTAssertTrue(overview.cards[2].isOnCall)
        XCTAssertEqual(overview.summary(waiting: 0), "3 agents · 3 of 3 routines armed · nothing waiting on you")
    }

    func testARoutineOffDoesNotDecideWhenItsAgentIsNextDue() {
        let overview = ProjectOverview.capture(
            reading(members: team, routines: [routine("off", agent: "Coach", armed: false), routine("on", agent: "Coach")],
                    next: ["off": 60, "on": 3600]),
            notices: [])

        XCTAssertEqual(overview.cards.first?.next, day.addingTimeInterval(3600))
        XCTAssertEqual(overview.summary(waiting: 2), "3 agents · 1 of 2 routines armed · 2 waiting on you")
    }

    func testARoutineForAnAgentTheTeamLacksIsShownAndNeedsALook() {
        let overview = ProjectOverview.capture(
            reading(members: team, routines: [routine("orphan", agent: "Ghost"), routine("gi", agent: "Coach")]),
            notices: [])

        XCTAssertEqual(overview.cards.map(\.name), ["Coach", "Ghost", "Claude", "Reviewer"])
        let ghost = overview.cards[1]
        XCTAssertEqual(ghost.id, "absent:Ghost")
        XCTAssertEqual(ghost.standing, "Not in this team")
        XCTAssertTrue(ghost.needsALook)
        XCTAssertFalse(overview.cards[0].needsALook)
    }

    func testADutyNeedsALookWhenItsLastRunFailedWasRefusedOrWaits() {
        let overview = ProjectOverview.capture(
            reading(members: team,
                    routines: [routine("gi", agent: "Coach"), routine("prs", agent: "Reviewer"), routine("x", agent: "Claude")],
                    runs: [run("gi", .failed), run("gi", .started, at: 60), run("prs", .started), run("prs", .refused, at: 60),
                           run("x", .skipped)]),
            notices: [])
        let duties = Dictionary(uniqueKeysWithValues: overview.cards.flatMap(\.duties).map { ($0.id, $0) })

        XCTAssertEqual(duties["gi"]?.last?.outcome, .started, "the last run is the one that counts")
        XCTAssertEqual(duties["gi"]?.needsALook, false)
        XCTAssertEqual(duties["prs"]?.needsALook, true)
        XCTAssertEqual(duties["x"]?.needsALook, false, "a check that found nothing is the routine working")
        XCTAssertEqual(overview.cards.first { $0.name == "Reviewer" }?.needsALook, true)
    }

    func testNoticesAreTheProjectsOwnOnePerSourceAndWaitingAlarmsStandApart() {
        let notices = [
            notice("old-gi", at: 0, routine: "gi", source: "routine"),
            notice("new-gi", at: 600, routine: "gi", source: "routine"),
            notice("house-1", at: 100, project: "vault"),
            notice("house-2", at: 300, project: "/Users/me/vault"),
            notice("elsewhere", at: 900, project: "travel"),
            notice("other-routine", at: 950, routine: "not-mine", source: "routine"),
            notice("leak", at: 400, source: "sensors", project: "vault", urgency: .alarm),
            notice("leak-seen", at: 200, source: "sensors", project: "vault", urgency: .alarm, acknowledged: true)
        ]

        let overview = ProjectOverview.capture(reading(members: team, routines: [routine("gi", agent: "Coach")]),
                                               notices: notices)

        XCTAssertEqual(overview.alarms.map(\.id), ["leak"])
        XCTAssertEqual(overview.recent.map(\.id), ["new-gi", "house-2", "leak-seen"])
        XCTAssertEqual(overview.summary(waiting: 1), "3 agents · 1 of 1 routines armed · 1 waiting on you")
    }

    func testWorkIsLeftOutWhenTheBacklogHasNothingOpen() {
        let none = ProjectOverview.capture(reading(members: team, work: ProjectOverview.Work()), notices: [])
        let some = ProjectOverview.capture(
            reading(members: team, work: ProjectOverview.Work(ready: 3, atApproval: 1, running: true)), notices: [])
        let onlyRunning = ProjectOverview.capture(reading(members: team, work: ProjectOverview.Work(running: true)), notices: [])

        XCTAssertNil(none.work)
        XCTAssertEqual(some.work?.counts.map(\.label), ["ready", "at approval"])
        XCTAssertEqual(some.work?.counts.map(\.count), [3, 1])
        XCTAssertNotNil(onlyRunning.work)
        XCTAssertEqual(none.summary(waiting: 0), "3 agents · nothing waiting on you")
    }

    func testOpenToDosAreListedTheDueFirstAndTheDoneLeftOut() {
        var reading = reading(members: team)
        reading.today = "2026-12-24"
        reading.calendar = Calendar(identifier: .gregorian)
        reading.todos = [
            Todo(id: "later", title: "Later", due: "2027-01-15", added: "2026-12-01"),
            Todo(id: "paint", title: "Order paint", due: "2026-12-20", added: "2026-12-01"),
            Todo(id: "plumber", title: "Call the plumber", added: "2026-12-22"),
            Todo(id: "gate", title: "Fix the gate", added: "2026-12-01", done: "2026-12-10")
        ]

        let overview = ProjectOverview.capture(reading, notices: [])

        XCTAssertEqual(overview.todos.map(\.id), ["paint", "plumber", "later"])
        XCTAssertEqual(overview.todos.map(\.isDue), [true, true, false])
        XCTAssertEqual(overview.todos.map(\.detail), ["overdue since 2026-12-20", "", "due 2027-01-15"])
        XCTAssertEqual(overview.summary(waiting: 0), "3 agents · 3 to do · nothing waiting on you")
    }

    func testTheOverviewIsWrittenOutForTheAPI() throws {
        var reading = reading(members: team, routines: [routine("gi", agent: "Coach"), routine("orphan", agent: "Ghost")],
                              runs: [run("gi", .failed)], work: ProjectOverview.Work(ready: 2, running: true),
                              next: ["gi": 3600])
        reading.today = "2026-12-24"
        reading.todos = [Todo(id: "paint", title: "Order paint", added: "2026-12-01")]
        let overview = ProjectOverview.capture(reading, notices: [notice("said", at: 0, routine: "gi", source: "routine")])

        let json = overview.json(project: "vault", waiting: [["kind": "todo"], ["kind": "alarm"]], today: "2026-12-24",
                                 calendar: Calendar(identifier: .gregorian))

        XCTAssertEqual(json["project"] as? String, "vault")
        XCTAssertEqual(json["summary"] as? String, "4 agents · 2 of 2 routines armed · 1 to do · 1 waiting on you")
        XCTAssertEqual((json["waiting"] as? [[String: Any]])?.count, 2, "the to-do's row is listed, and counted once in the line")
        let todo = try XCTUnwrap((json["todos"] as? [[String: Any]])?.first)
        XCTAssertEqual([todo["id"] as? String, todo["detail"] as? String], ["paint", ""])
        XCTAssertEqual([todo["open"] as? Bool, todo["due"] as? Bool], [true, true])
        let agents = try XCTUnwrap(json["onDuty"] as? [[String: Any]])
        XCTAssertEqual(agents.map { $0["name"] as? String }, ["Coach", "Ghost", "Claude", "Reviewer"])
        XCTAssertTrue(agents[1]["state"] is NSNull)
        XCTAssertEqual(agents[2]["onCall"] as? Bool, true)
        let duty = try XCTUnwrap((agents[0]["duties"] as? [[String: Any]])?.first)
        XCTAssertEqual(duty["trigger"] as? String, "Daily at 08:00")
        XCTAssertEqual(duty["lastOutcome"] as? String, "failed")
        XCTAssertEqual(duty["needsALook"] as? Bool, true)
        XCTAssertNotNil(duty["next"] as? String)
        XCTAssertEqual((json["latest"] as? [[String: Any]])?.first?["id"] as? String, "said")
        XCTAssertEqual((json["work"] as? [String: Any])?["ready"] as? Int, 2)
        XCTAssertTrue(ProjectOverview.capture(self.reading(members: team), notices: [])
            .json(project: "v", waiting: [], today: "2026-12-24", calendar: .current)["work"] is NSNull)
    }
}
