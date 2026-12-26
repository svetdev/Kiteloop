import XCTest
@testable import KiteloopMobile

/// The routine screens added after the first: follow-ups, the choice of when
/// to be told, a rehearsal, the richer run rows and the digest page.
final class RoutineExtrasTests: XCTestCase {

    private let listing = """
    {"routines": [
      {"id": "pr-watch", "name": "PR watch", "project": "kiteloop", "agent": "Reviewer", "prompt": "Look at the PRs.",
       "trigger": {"every": "30m"}, "precheck": "gh pr list", "armed": true, "notify": "digest",
       "when": "Every 30 minutes", "next": "2026-11-16T07:00:00Z", "lastRun": null,
       "followUps": [{"id": "f1", "routine": "pr-watch", "note": "Check staging stayed green.",
                      "setAt": "2026-11-16T06:00:00Z", "due": "2026-11-16T06:25:00Z"}]},
      {"id": "brief", "project": "kiteloop", "agent": "Chief", "prompt": "Brief me.", "armed": false,
       "when": "At 07:00", "next": null, "lastRun": null}
    ]}
    """

    private func routines() throws -> [RoutineInfo] {
        try XCTUnwrap(JSONDecoder().decode(RoutinesReply.self, from: Data(listing.utf8)).routines)
    }

    private func runs(_ json: String) throws -> [RoutineRun] {
        try XCTUnwrap(JSONDecoder().decode(RoutineRunsReply.self, from: Data(json.utf8)).runs)
    }

    // MARK: - Tell me

    func testARoutineThatDoesNotSayIsToldOfEachRun() throws {
        let all = try routines()

        XCTAssertEqual(all[0].notifyChoice, .digest)
        XCTAssertEqual(all[1].notifyChoice, .each)
        XCTAssertEqual(RoutineNotify.allCases.map(\.label),
                       ["After every run", "Only when there is something to report", "In the daily digest"])
        for choice in RoutineNotify.allCases { XCTAssertFalse(choice.explanation.isEmpty, choice.rawValue) }
    }

    func testChangingWhenToBeToldSendsTheRoutineBackWholeWithThatAlone() throws {
        let listed = try XCTUnwrap(RoutinesViewModel.listedRoutine("pr-watch", in: Data(listing.utf8)))

        let body = RoutineInfo.replacement(listed: listed, setting: "notify", to: RoutineNotify.quiet.rawValue)

        XCTAssertEqual(body["notify"] as? String, "quiet")
        XCTAssertEqual(body["precheck"] as? String, "gh pr list", "a check left out would be removed")
        XCTAssertEqual(body["armed"] as? Bool, true)
        XCTAssertEqual(Set(body.keys), ["id", "name", "project", "agent", "prompt", "trigger", "precheck", "armed", "notify"],
                       "what the listing adds beside the routine stays out")
    }

    // MARK: - Follow-ups

    func testAFollowUpSaysWhatAndWhen() throws {
        let followUp = try XCTUnwrap(try routines()[0].followUps?.first)

        XCTAssertEqual(followUp.note, "Check staging stayed green.")
        XCTAssertEqual(followUp.dueLine(time: { _ in "today at 6:25" }), "Due today at 6:25")
        XCTAssertEqual(RoutineFollowUp(id: "x").dueLine(), "Due when its time comes")
        XCTAssertNil(try routines()[1].followUps)
    }

    // MARK: - A rehearsal

    func testARehearsalIsReadFromTheMacsAnswer() throws {
        let rehearsal = try XCTUnwrap(RoutineRehearsal.read([
            "wouldSend": true, "armed": true, "agentBusy": false, "verdict": "Would send",
            "check": "gh pr list", "checkOutput": "#42", "text": "Look at the PRs.\n\n#42"]))

        XCTAssertEqual(rehearsal.headline, "Would send")
        XCTAssertEqual(rehearsal.checkOutput, "#42")
        XCTAssertEqual(rehearsal.text, "Look at the PRs.\n\n#42")
    }

    func testARehearsalWithNoSentenceOfItsOwnStillSaysWhichWayItWent() throws {
        XCTAssertEqual(RoutineRehearsal.read(["wouldSend": false, "why": "its project is not open"])?.headline, "Would not send")
        XCTAssertEqual(RoutineRehearsal.read(["wouldSend": true])?.headline, "Would send")
        XCTAssertNil(RoutineRehearsal.read(["error": "No routine with this id"]), "a refusal is not a rehearsal")
    }

    func testACheckThatPrintedNothingSaysSo() {
        XCTAssertEqual(RoutineRehearsalSheet.printed("  #42\n"), "#42")
        XCTAssertEqual(RoutineRehearsalSheet.printed("  \n"), "It printed nothing.")
        XCTAssertEqual(RoutineRehearsalSheet.printed(nil), "It printed nothing.")
    }

    // MARK: - Run rows

    private let ledger = """
    {"runs": [
      {"id": "a", "routine": "pr-watch", "at": "2026-11-16T09:00:00Z", "outcome": "started",
       "finishedAt": "2026-11-16T09:01:00Z", "reply": "Nothing to report.", "quiet": true},
      {"id": "b", "routine": "pr-watch", "at": "2026-11-16T08:30:00Z", "outcome": "started",
       "finishedAt": "2026-11-16T08:31:00Z", "reply": "Two reviews are waiting.", "held": true},
      {"id": "c", "routine": "pr-watch", "at": "2026-11-15T08:30:00Z", "outcome": "started",
       "finishedAt": "2026-11-15T08:31:00Z", "reply": "CI is failing.", "held": true, "digestedAt": "2026-11-16T08:00:00Z"},
      {"id": "d", "routine": "pr-watch", "at": "2026-11-15T08:00:00Z", "outcome": "started",
       "finishedAt": "2026-11-15T08:01:00Z", "reply": "Deployed twice.", "hook": "deploys", "deliveries": 3},
      {"id": "e", "routine": "elsewhere", "at": "2026-11-15T07:00:00Z", "outcome": "started",
       "finishedAt": "2026-11-15T07:01:00Z", "reply": "Another project's.", "held": true},
      {"id": "f", "routine": "pr-watch", "at": "2026-11-15T06:00:00Z", "outcome": "started", "held": true}
    ]}
    """

    func testAQuietRunSaysItHadNothingToReportAndShowsNoReply() throws {
        let quiet = try runs(ledger)[0]

        XCTAssertEqual(quiet.headline, "Ran — nothing to report")
        XCTAssertNil(quiet.detail)
        XCTAssertNil(quiet.digestLine)
    }

    func testAHeldReplySaysWhereItStandsWithTheDigest() throws {
        let all = try runs(ledger)

        XCTAssertEqual(all[1].digestLine, "Waiting for the digest")
        XCTAssertEqual(all[2].digestLine, "In the digest")
        XCTAssertEqual(all[1].detail, "Two reviews are waiting.")
    }

    func testARunThatAnsweredSeveralWebhookCallsSaysHowMany() throws {
        XCTAssertEqual(try runs(ledger)[3].timeLine(time: { _ in "08:00" }), "08:00 · 3 calls of webhook deploys")
    }

    // MARK: - The digest page

    func testTheDigestPageHoldsThisProjectsHeldRepliesSplitByWhetherTheyWereDelivered() throws {
        let page = RoutineDigestPage(runs: try runs(ledger), routines: try routines())

        XCTAssertEqual(page.waiting.map(\.run.id), ["b"])
        XCTAssertEqual(page.delivered.map(\.run.id), ["c"])
        XCTAssertEqual(page.waiting.first?.routine, "PR watch")
        XCTAssertEqual(page.waiting.first?.run.reply, "Two reviews are waiting.", "in full, not cut to a line")
        XCTAssertFalse(page.isEmpty)
    }

    func testAProjectWithNothingHeldHasAnEmptyDigest() throws {
        XCTAssertTrue(RoutineDigestPage(runs: [], routines: try routines()).isEmpty)
        XCTAssertTrue(RoutineDigestPage().isEmpty)
        XCTAssertTrue(RoutineDigestPage(runs: try runs(ledger), routines: []).isEmpty, "no routine of this project's")
    }

    func testTheDigestRowCountsWhatWaits() throws {
        let page = RoutineDigestPage(runs: try runs(ledger), routines: try routines())
        var two = page
        two.waiting += page.waiting
        var none = page
        none.waiting = []

        XCTAssertEqual(RoutinesView.digestLine(page), "Digest — 1 reply waiting")
        XCTAssertEqual(RoutinesView.digestLine(two), "Digest — 2 replies waiting")
        XCTAssertEqual(RoutinesView.digestLine(none), "Digest — delivered")
    }

    // MARK: - A run opened from its notification

    func testARunAskedForBeforeTheMacAnswersIsAskedForAgain() async throws {
        let route = try XCTUnwrap(PushRoute(userInfo: ["kind": "routine", "project": "vault", "agent": "c1",
                                                       "routine": "cue", "run": "r-1"]))
        // Nothing listens on port 1, as when the phone has not reached the Mac yet.
        let found = await RoutineRunSheet.find(route, client: ControlClient(baseURL: "http://127.0.0.1:1", token: "t"))

        XCTAssertNil(found.run)
        XCTAssertTrue(found.unreachable, "the sheet keeps asking instead of settling on a failure")
    }

    func testOnlyAMacThatDidNotAnswerIsAskedAgain() {
        XCTAssertTrue(RoutineRunSheet.isUnreachable(URLError(.cannotConnectToHost)))
        XCTAssertTrue(RoutineRunSheet.isUnreachable(ControlClient.ClientError.http(502, "")), "the forwarder, with the app not up yet")
        XCTAssertFalse(RoutineRunSheet.isUnreachable(ControlClient.ClientError.http(404, "")))
        XCTAssertFalse(RoutineRunSheet.isUnreachable(ControlClient.ClientError.http(401, "")))
    }
}
