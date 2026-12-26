import XCTest
@testable import KiteloopMobile

/// The Routines screens read `GET /v1/routines` and its ledger, and arm a
/// routine by sending it back whole — so the decoding, the wording and the
/// body that goes back are pinned here.
final class RoutineModelsTests: XCTestCase {

    private let listing = """
    {"routines": [
      {"id": "morning-brief", "name": "Morning brief", "project": "vault", "agent": "Chief of staff",
       "prompt": "Write today's brief.", "trigger": {"at": "07:00", "days": ["mon", "tue"]},
       "precheck": "test -s notes/inbox.md", "budget": {"ceilingUSD": 5, "period": "day"},
       "armed": true, "conversation": "fresh", "when": "Mon and Tue at 07:00", "next": "2026-11-16T07:00:00Z",
       "lastRun": {"id": "r1", "routine": "morning-brief", "at": "2026-11-13T07:00:00Z", "outcome": "started",
                   "finishedAt": "2026-11-13T07:02:10Z", "reply": "Three things today.", "costUSD": 0.41}},
      {"id": "on-error", "project": "vault", "agent": "Fixer", "prompt": "Look at it.",
       "trigger": {"on": "error"}, "armed": true, "when": "", "next": null, "lastRun": null},
      {"id": "inbox", "project": "vault", "agent": "Clerk", "prompt": "File these.",
       "trigger": {"watch": "notes/inbox"}, "armed": false, "when": "", "next": null, "lastRun": null}
    ]}
    """

    private func routines() throws -> [RoutineInfo] {
        try XCTUnwrap(JSONDecoder().decode(RoutinesReply.self, from: Data(listing.utf8)).routines)
    }

    func testAScheduledRoutineSaysItsScheduleItsNextRunAndItsBudget() throws {
        let brief = try routines()[0]

        XCTAssertEqual(brief.title, "Morning brief")
        XCTAssertEqual(brief.triggerLine, "Mon and Tue at 07:00")
        XCTAssertEqual(brief.nextLine(time: { _ in "tomorrow" }), "Next tomorrow")
        XCTAssertEqual(brief.budgetLine, "$5.00 per day")
        XCTAssertEqual(brief.lastRun?.headline, "Ran")
        XCTAssertEqual(brief.lastRun?.detail, "Three things today.")
    }

    func testARoutineWithNoClockNamesWhatFiresItAndIsTitledByItsId() throws {
        let all = try routines()

        XCTAssertEqual(all[1].title, "on-error")
        XCTAssertEqual(all[1].triggerLine, "When the project raises error")
        XCTAssertEqual(all[1].nextLine(), "Armed", "an event has no next time to name")
        XCTAssertNil(all[1].budgetLine)
        XCTAssertEqual(all[2].triggerLine, "When notes/inbox changes")
    }

    func testARoutineThatIsNotArmedNamesNoNextRunWhateverItsScheduleGives() throws {
        var brief = try routines()[0]
        brief.armed = false

        XCTAssertEqual(brief.nextLine(time: { _ in "tomorrow" }), "Not armed")
        XCTAssertEqual(try routines()[2].nextLine(), "Not armed")
    }

    func testAnArmedScheduleTheMacGaveNoNextTimeForSaysSo() throws {
        var brief = try routines()[0]
        brief.next = nil

        XCTAssertEqual(brief.nextLine(), "Armed — nothing scheduled")
    }

    /// A check left out of the PUT is removed on the Mac, so the body carries
    /// every field the listing had and only `armed` differs.
    func testArmingSendsTheRoutineBackWholeWithOnlyArmedChanged() throws {
        let listed = try XCTUnwrap(RoutinesViewModel.listedRoutine("morning-brief", in: Data(listing.utf8)))

        let body = RoutineInfo.armingBody(listed: listed, armed: false)

        XCTAssertEqual(body["armed"] as? Bool, false)
        XCTAssertEqual(body["precheck"] as? String, "test -s notes/inbox.md")
        XCTAssertEqual(body["conversation"] as? String, "fresh")
        XCTAssertEqual(body["trigger"] as? NSDictionary, ["at": "07:00", "days": ["mon", "tue"]] as NSDictionary)
        XCTAssertEqual(body["budget"] as? NSDictionary, ["ceilingUSD": 5, "period": "day"] as NSDictionary)
        XCTAssertEqual(Set(body.keys), ["id", "name", "project", "agent", "prompt", "trigger", "precheck",
                                        "budget", "armed", "conversation"],
                       "what the listing adds beside the routine is not sent back")
    }

    /// `"budget": null` clears a budget on the Mac, so a null the listing
    /// carries is left out rather than sent.
    func testArmingLeavesOutANullRatherThanSendingIt() throws {
        let body = RoutineInfo.armingBody(listed: ["id": "x", "budget": NSNull(), "next": NSNull(), "armed": false,
                                                   "followUps": [["id": "f1"]]], armed: true)

        XCTAssertEqual(Set(body.keys), ["id", "armed"])
        XCTAssertEqual(body["armed"] as? Bool, true)
    }

    func testARoutineTheMacNoLongerListsIsNotFound() {
        XCTAssertNil(RoutinesViewModel.listedRoutine("gone", in: Data(listing.utf8)))
        XCTAssertNil(RoutinesViewModel.listedRoutine("morning-brief", in: Data("not json".utf8)))
    }

    func testARunSaysHowItWentAndWhy() throws {
        let json = """
        {"runs": [
          {"id": "a", "routine": "pr-watch", "at": "2026-11-13T09:30:00Z", "outcome": "skipped", "reason": "its check found nothing"},
          {"id": "b", "routine": "pr-watch", "at": "2026-11-13T09:00:00Z", "outcome": "started"},
          {"id": "c", "routine": "pr-watch", "at": "2026-11-13T08:30:00Z", "outcome": "refused",
           "reason": "routine budget $5.00 per day exhausted ($5.20 spent today)", "hook": "deploys"},
          {"id": "d", "routine": "pr-watch", "at": "2026-11-13T08:00:00Z", "outcome": "started",
           "finishedAt": "2026-11-13T08:01:00Z", "reply": "Two drafts.", "costUSD": 0.2, "event": "error"},
          {"id": "e", "routine": "pr-watch", "at": "2026-11-13T07:30:00.250Z", "outcome": "later-kind"},
          {"id": "f", "routine": "pr-watch", "at": "2026-11-13T07:00:00Z", "outcome": "started",
           "finishedAt": "2026-11-13T07:01:00Z", "reply": "Staging stayed green.", "followUp": "Check staging."}
        ]}
        """
        let runs = try XCTUnwrap(JSONDecoder().decode(RoutineRunsReply.self, from: Data(json.utf8)).runs)

        XCTAssertEqual(runs.map(\.headline), ["Skipped", "Running", "Refused", "Ran", "later-kind", "Ran"])
        XCTAssertEqual(runs[5].timeLine(time: { _ in "07:00" }), "07:00 · a follow-up its agent set")
        XCTAssertEqual(runs[0].detail, "its check found nothing")
        XCTAssertTrue(runs[1].isRunning)
        XCTAssertNil(runs[1].detail)
        XCTAssertEqual(runs[2].timeLine(time: { _ in "08:30" }), "08:30 · webhook deploys")
        XCTAssertEqual(runs[3].timeLine(time: { _ in "08:00" }), "08:00 · $0.20 · event error")
        XCTAssertEqual(runs[4].timeLine(time: { _ in "07:30" }), "07:30", "a stamp with fractional seconds is still read")
    }

    // MARK: - One run, opened from its notification

    private func run(_ json: String) throws -> RoutineRun {
        try JSONDecoder().decode(RoutineRun.self, from: Data(json.utf8))
    }

    func testARunsReplyIsReadAParagraphALine() throws {
        let said = try run(#"{"id":"r1","outcome":"started","finishedAt":"x","reply":"Focus: frames","fullReply":"Focus: frames\n1. Forearm on the neck.\n\n 2. Shrimp."}"#)

        XCTAssertEqual(said.paragraphs, ["Focus: frames", "1. Forearm on the neck.", "2. Shrimp."])
    }

    func testAOneLineReplyAndARunThatSaidNothingBothRead() throws {
        XCTAssertEqual(try run(#"{"id":"r1","outcome":"started","reply":"All quiet."}"#).paragraphs, ["All quiet."])

        let failed = try run(#"{"id":"r2","outcome":"failed","reason":"the turn ended with nothing said: Not logged in","told":"sent to 1 phone(s)"}"#)
        XCTAssertEqual(failed.headline, "Failed")
        XCTAssertEqual(failed.paragraphs, ["the turn ended with nothing said: Not logged in"])
        XCTAssertEqual(failed.detail, "the turn ended with nothing said: Not logged in")
        XCTAssertEqual(failed.told, "sent to 1 phone(s)")
    }
}

