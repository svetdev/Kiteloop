import XCTest
@testable import KiteloopMobile

/// The Home tab and the project page: every project as the Mac's Overview
/// has it, what each agent does next, what counts as waiting, and the hire
/// an agent sheet sends.
final class OverviewTests: XCTestCase {

    private let listing = """
    {"projects": [
      {"project": "vault", "summary": "2 agents · 1 of 2 routines armed · 1 to do · 1 waiting on you",
       "waiting": [
         {"id": "v#todo:t1", "kind": "todo", "project": {"id": "v", "name": "vault"}, "todoId": "t1", "title": "Order paint"},
         {"id": "v#alarm:n1", "kind": "alarm", "project": {"id": "v", "name": "vault"}, "noticeId": "n1", "title": "Water on the floor"},
         {"id": "v#approval:i1", "kind": "approval", "project": {"id": "v", "name": "vault"}, "itemId": "i1", "title": "At its gate"},
         {"id": "v#stale:i2", "kind": "stale", "project": {"id": "v", "name": "vault"}, "itemId": "i2", "title": "Gone quiet"}
       ],
       "todos": [{"id": "t1", "title": "Order paint", "nag": "daily", "added": "2026-12-20", "open": true, "due": true,
                  "detail": "overdue since 2026-12-22"},
                 {"id": "t2", "title": "Renew passport", "open": true, "due": false, "detail": "due 2027-03-01"}],
       "onDuty": [
         {"id": "a1", "name": "Bookkeeper", "state": "idle", "standing": "2 routines", "onCall": false, "needsALook": false,
          "duties": [
            {"routine": "review", "name": "Weekly review", "trigger": "Sun at 18:00", "armed": true,
             "next": "2026-12-28T04:00:00Z", "lastOutcome": null, "lastAt": null, "needsALook": false},
            {"routine": "checkin", "name": "Check-in", "trigger": "Every 300 min", "armed": true,
             "next": "2026-12-27T22:30:00Z", "lastOutcome": "started", "lastAt": "2026-12-27T03:30:00Z", "needsALook": false},
            {"routine": "off", "name": "Disarmed", "trigger": null, "armed": false,
             "next": "2026-12-27T01:00:00Z", "lastOutcome": null, "lastAt": null, "needsALook": false}]},
         {"id": "a2", "name": "Coach", "state": "working", "standing": "Working now", "onCall": true, "needsALook": false, "duties": []},
         {"id": "absent:Ghost", "name": "Ghost", "state": null, "standing": "Not in this team", "onCall": false,
          "needsALook": true, "duties": []}
       ],
       "latest": [{"id": "n9", "at": "2026-12-27T03:30:08Z", "title": "Check-in", "text": "What has happened since?",
                   "source": "routine", "project": "vault", "agent": "a1", "routine": "checkin", "run": "r1"}],
       "work": null},
      {"project": "kiteloop", "summary": "1 agent · nothing waiting on you", "waiting": [], "todos": [],
       "onDuty": [{"id": "b1", "name": "Builder", "state": "stopped", "standing": "Stopped", "onCall": true,
                   "needsALook": false, "duties": []}],
       "latest": [], "work": {"ready": 3, "inProgress": 0, "atApproval": 1, "blocked": 0, "running": false}}
    ]}
    """

    private func projects() throws -> [ProjectOverviewInfo] {
        try XCTUnwrap(JSONDecoder().decode(OverviewsReply.self, from: Data(listing.utf8)).projects)
    }

    private let clock: (Date) -> String = { "at \(Int($0.timeIntervalSince1970))" }

    func testEveryProjectIsReadInTheMacsOrderWithItsAgentsAndWork() throws {
        let all = try projects()

        XCTAssertEqual(all.map(\.project), ["vault", "kiteloop"])
        XCTAssertEqual(all[0].onDuty?.map(\.name), ["Bookkeeper", "Coach", "Ghost"])
        XCTAssertNil(all[0].work)
        XCTAssertEqual(all[1].work?.ready, 3)
        XCTAssertEqual(all[0].latest?.first?.routine, "checkin")
        XCTAssertEqual(all[0].todos?.map(\.isDue), [true, false])
    }

    func testAnAgentSaysWhatItDoesNextAndAWorkingOneSaysSo() throws {
        let agents = try XCTUnwrap(projects()[0].onDuty)
        let checkin = try XCTUnwrap(RoutineStamp.date("2026-12-27T22:30:00Z"))

        // The armed routine that falls first, not the first listed and not a disarmed one that would fall sooner.
        XCTAssertEqual(agents[0].nextDuty?.name, "Check-in")
        XCTAssertEqual(agents[0].line(time: clock), "Check-in · \(clock(checkin))")
        XCTAssertEqual(agents[1].line(time: clock), "Working now")
        XCTAssertEqual(agents[2].line(time: clock), "Not in this team")
        XCTAssertEqual(try projects()[1].onDuty?.first?.line(time: clock), "Stopped")
        XCTAssertEqual(agents.map(\.isOnTeam), [true, true, false])
    }

    func testAProjectsLineCountsItsTeamAndNamesWhatFallsNext() throws {
        let all = try projects()
        let checkin = try XCTUnwrap(RoutineStamp.date("2026-12-27T22:30:00Z"))

        XCTAssertEqual(all[0].line(time: clock), "2 agents · 1 working · next \(clock(checkin))")
        XCTAssertEqual(all[1].line(time: clock), "1 agent")
        XCTAssertTrue(all[0].hasWorkingAgent)
        XCTAssertFalse(all[1].hasWorkingAgent)
    }

    func testAFoldedProjectNamesWhoIsWorkingAndRemembersThatItIsFolded() throws {
        let vault = try projects()[0]
        XCTAssertTrue(vault.line(folded: true) { _ in "soon" }.contains("Coach working"))
        XCTAssertTrue(vault.line { _ in "soon" }.contains("1 working"))
        XCTAssertFalse(vault.hasAgentNeedingALook)

        var stored = ""
        XCTAssertFalse(HomeFolds.isFolded("vault", in: stored))
        stored = HomeFolds.toggling("vault", in: stored)
        stored = HomeFolds.toggling("site", in: stored)
        XCTAssertTrue(HomeFolds.isFolded("vault", in: stored))
        stored = HomeFolds.toggling("vault", in: stored)
        XCTAssertFalse(HomeFolds.isFolded("vault", in: stored))
        XCTAssertTrue(HomeFolds.isFolded("site", in: stored))
    }

    func testAProjectsNumbersAreReadAndSaidInOneLine() throws {
        let reply = """
        {"project": "cleat", "numbers": [
          {"name": "stars", "label": "Stars", "value": 41, "at": "2027-01-01T20:00:00Z", "change": 3, "goal": 100,
           "reachedGoal": false, "belowFloor": false, "points": [{"day": "2026-12-31", "value": 40}, {"day": "2027-01-01", "value": 41}]},
          {"name": "visits", "label": "visits", "value": 120.5, "at": "2027-01-01T20:00:00Z", "change": null,
           "reachedGoal": false, "belowFloor": false, "points": []}]}
        """
        let project = try JSONDecoder().decode(ProjectOverviewInfo.self, from: Data(reply.utf8))
        XCTAssertEqual(project.numbersLine, "Stars 41 (+3) · visits 120.5")
        XCTAssertEqual(project.numbers?[0].detail, "+3 this week · goal 100")
        XCTAssertEqual(project.numbers?[1].detail, "")
        XCTAssertNil(try projects()[0].numbersLine, "a Mac that sends no numbers shows none")
    }

    func testWhatWaitsLeavesOutWhatHasGoneQuietAndThePageListsATodoAndAGateOnce() throws {
        let vault = try projects()[0]

        XCTAssertEqual(vault.asking.map(\.waitingKind), [.todo, .alarm, .approval], "a quiet item holds nothing up")
        XCTAssertEqual(vault.cards.map(\.waitingKind), [.alarm],
                       "a to-do has its own section and an item at its gate its own row")
    }

    // MARK: - The Home Screen widget

    func testTheWidgetIsHandedEachProjectsCountsAndPutsWhatWaitsFirst() throws {
        let checkin = try XCTUnwrap(RoutineStamp.date("2026-12-27T22:30:00Z"))
        var snapshot = HomeSnapshot(projects: try projects(), at: Date(timeIntervalSince1970: 1_800_000_000))

        XCTAssertEqual(snapshot.projects.map(\.name), ["vault", "kiteloop"])
        XCTAssertEqual(snapshot.projects[0], .init(name: "vault", waiting: 3, agents: 2, working: 1,
                                                   nextName: "Check-in", next: checkin))
        XCTAssertEqual([snapshot.waiting, snapshot.working], [3, 1])

        snapshot.projects.insert(.init(name: "quiet", waiting: 0, agents: 1, working: 0), at: 0)
        snapshot.projects.append(.init(name: "busy", waiting: 0, agents: 1, working: 1))
        XCTAssertEqual(snapshot.ranked.map(\.name), ["vault", "busy", "quiet", "kiteloop"])
    }

    func testTheWidgetReadsBackWhatTheAppSaved() throws {
        let suite = "overview-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(HomeSnapshot.load(from: defaults))

        let snapshot = HomeSnapshot(projects: try projects(), at: Date(timeIntervalSince1970: 1_800_000_000))
        snapshot.save(to: defaults)

        XCTAssertEqual(HomeSnapshot.load(from: defaults), snapshot)
    }

    func testAProjectsOwnReadingReplacesItsRowAndAnUnknownOrUnchangedOneChangesNothing() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = HomeSnapshot(projects: [.init(name: "vault", waiting: 2, agents: 3, working: 0)], at: t0)
        let answered = HomeSnapshot.Project(name: "vault", waiting: 0, agents: 3, working: 0)

        let next = try XCTUnwrap(snapshot.replacing(answered, at: t0.addingTimeInterval(60)))
        XCTAssertEqual(next.waiting, 0)
        XCTAssertEqual(next.at, t0.addingTimeInterval(60))
        XCTAssertNil(snapshot.replacing(snapshot.projects[0], at: t0), "nothing changed")
        XCTAssertNil(snapshot.replacing(.init(name: "other", waiting: 1, agents: 1, working: 0), at: t0))
    }

    func testAForgottenMacsReadingIsGone() throws {
        let suite = "overview-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        HomeSnapshot(projects: [HomeSnapshot.Project](), at: Date()).save(to: defaults)
        HomeSnapshot.clear(from: defaults)
        XCTAssertNil(HomeSnapshot.load(from: defaults))
    }

    func testAMonthlyRoutinesScheduleIsShownAndLeftAsTheMacHasIt() {
        let listed: [String: Any] = ["id": "m", "name": "Month end", "agent": "bk", "prompt": "p",
                                     "trigger": ["at": "09:00", "monthly": ["last"]]]
        let edit = RoutineEdit(listed: listed)
        XCTAssertFalse(edit.editsSchedule, "days of the month are not days of the week")
        let trigger = edit.body(listed: listed, project: "vault")["trigger"] as? [String: Any]
        XCTAssertNil(trigger?["days"], "the Mac refuses days beside monthly")
        XCTAssertEqual(trigger?["monthly"] as? [String], ["last"])
        XCTAssertEqual(trigger?["at"] as? String, "09:00")
    }

    // MARK: - Hiring

    func testAHireSendsItsNameAndOnlyWhatWasFilledIn() {
        var hire = AgentHire()
        XCTAssertNil(hire.body(project: "vault"), "no name, no hire")

        hire.name = "  Steward "
        XCTAssertEqual(hire.body(project: "vault") as? [String: String], ["project": "vault", "name": "Steward"])

        hire.model = "fable"
        hire.prompt = " Keep the to-dos moving.\n"
        XCTAssertEqual(hire.body(project: "vault") as? [String: String],
                       ["project": "vault", "name": "Steward", "model": "fable", "systemPrompt": "Keep the to-dos moving."])
        XCTAssertEqual(AgentHire.models.first?.id, "", "the project's model is the first choice")
    }

    // MARK: - A routine's check

    func testARoutinesCheckIsReadFromTheListingAndSentBackWithWhatTheFormHolds() {
        let listed: [String: Any] = [
            "id": "air", "name": "House air", "project": "vault", "agent": "House", "prompt": "Look.", "armed": true,
            "trigger": ["every": 10], "precheck": "python3 check.py", "send": "check", "quietFor": 120,
            "conversation": "fresh", "whenChanged": true,
        ]
        var edit = RoutineEdit(listed: listed)

        XCTAssertEqual([edit.precheck, "\(edit.sendsCheck)", "\(edit.quietFor)", "\(edit.fresh)"],
                       ["python3 check.py", "true", "120", "true"])
        var body = edit.body(listed: listed, project: "vault")
        XCTAssertEqual(body["send"] as? String, "check")
        XCTAssertEqual(body["quietFor"] as? Int, 120)
        XCTAssertEqual(body["conversation"] as? String, "fresh")
        XCTAssertEqual(body["whenChanged"] as? Bool, true, "what the form has no field for stays")

        edit.sendsCheck = false
        edit.quietFor = 0
        edit.fresh = false
        body = edit.body(listed: listed, project: "vault")
        XCTAssertEqual(body["send"] as? String, "agent", "said outright: left out, the Mac would keep \"check\"")
        XCTAssertTrue(body["quietFor"] is NSNull)
        XCTAssertEqual(body["conversation"] as? String, "continues")
    }

    func testARoutineWithNoCheckSendsNoneAndCannotSendWhatItPrints() {
        var edit = RoutineEdit(agent: "Coach")
        edit.name = "Brief"
        edit.prompt = "Brief me."
        XCTAssertTrue(edit.problems.isEmpty)
        XCTAssertNil(edit.body(listed: nil, project: "vault")["precheck"])

        edit.precheck = "   "
        edit.sendsCheck = true
        XCTAssertEqual(edit.problems, ["Sending what the check prints needs a check command."])
        XCTAssertEqual(edit.body(listed: nil, project: "vault")["send"] as? String, "agent")
    }

    func testClearingTheCheckOfARoutineThatSendsOnlyWhatChangedStopsAskingForThat() {
        let listed: [String: Any] = [
            "id": "prs", "name": "PR watch", "project": "vault", "agent": "Coach", "prompt": "Look.", "armed": true,
            "trigger": ["every": 15], "precheck": "gh pr list", "whenChanged": true,
        ]
        var edit = RoutineEdit(listed: listed)
        edit.precheck = ""

        let body = edit.body(listed: listed, project: "vault")

        XCTAssertNil(body["precheck"])
        XCTAssertEqual(body["whenChanged"] as? Bool, false, "the Mac refuses it with no check to compare")
    }
}
