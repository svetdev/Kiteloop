import XCTest
@testable import KiteloopCore
@testable import KiteloopAutopilot

/// The words a run is described in: what the autopilot is doing, how a start
/// was decided, how an item ended, and what the history keeps of it.
final class AutopilotRunVocabularyTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Status and the run in flight

    func testEachStatusHasItsOneWord() {
        XCTAssertEqual(AutopilotStatus.idle.label, "idle")
        XCTAssertEqual(AutopilotStatus.running(itemIndex: 0, total: 2).label, "running")
        XCTAssertEqual(AutopilotStatus.reviewing(itemIndex: 0, total: 2, attempt: 1).label, "reviewing")
        XCTAssertEqual(AutopilotStatus.paused.label, "paused")
    }

    func testARunInFlightNamesWhatItIsRunning() {
        XCTAssertEqual(InFlightRun(itemID: "a-1", itemTitle: "Fix the parser").summary, "running a-1 (Fix the parser)")
        XCTAssertEqual(InFlightRun(itemID: "a-1").summary, "running a-1")
        XCTAssertEqual(InFlightRun().summary, "running an item")
        XCTAssertEqual(InFlightRun(itemID: "a-1", executionID: "x-9", startedAt: start).summary, "running a-1 as run x-9")
    }

    func testOnlyTheRunningPhaseIsARunInFlight() {
        let running = AutopilotRunState(phase: .running, inFlight: InFlightRun(itemID: "a-1"), statusLabel: "running", heldItems: 1)
        let held = AutopilotRunState(phase: .held, statusLabel: "paused", heldItems: 2, detail: "paused by you")

        XCTAssertTrue(running.isRunning)
        XCTAssertFalse(held.isRunning)
        XCTAssertEqual(held.detail, "paused by you")
        XCTAssertNotEqual(running, held)
    }

    // MARK: - A start

    func testAStartWithNoRefusalWasAccepted() {
        let accepted = StartOutcome(attempt: 3, refusal: nil, detail: "started a-1")
        let refused = StartOutcome(attempt: 4, refusal: .runInFlight, detail: "running a-1")

        XCTAssertTrue(accepted.isAccepted)
        XCTAssertFalse(refused.isAccepted)
        XCTAssertEqual(refused.refusal?.rawValue, "run-in-flight")
        XCTAssertEqual(StartDecision.refused(refused), .refused(refused))
        XCTAssertNotEqual(StartDecision.started(executionID: "x-9"), .refused(refused))
    }

    func testALogEntryKeepsItsTimeAndWords() {
        let entry = AutopilotLogEntry(timestamp: start, message: "Starting a-1")

        XCTAssertEqual(entry.timestamp, start)
        XCTAssertEqual(entry.message, "Starting a-1")
        XCTAssertNotEqual(entry.id, AutopilotLogEntry(timestamp: start, message: "Starting a-1").id)
    }

    // MARK: - How an item ended

    func testAVerifiedClaimLeavesItsItemDone() {
        var claim = AutopilotItemResult(id: "a-1", title: "Fix", outcome: .alreadyImplemented, duration: 12)
        XCTAssertFalse(isDone(claim.settledOutcome), "a claim nobody verified waits at the gate")

        claim.approval = .automatic
        XCTAssertTrue(isDone(claim.settledOutcome))

        let blocked = AutopilotItemResult(id: "a-2", title: "Fix", outcome: .blocked("no work"), duration: 3,
                                          executionID: "x-1", approval: .automatic)
        XCTAssertFalse(isDone(blocked.settledOutcome), "an approval does not turn any other ending into done")
        XCTAssertEqual(blocked.executionID, "x-1")
    }

    private func isDone(_ outcome: AutopilotItemResult.Outcome) -> Bool {
        if case .done = outcome { return true }
        return false
    }

    // MARK: - The judge that did not answer

    func testOnlyAJudgeThatWasAskedCanHaveFailed() {
        XCTAssertEqual(JudgeUnavailability.allCases.filter(\.isFailure),
                       [.notConfigured, .noReply, .unparseable, .incomplete])
        for reason in JudgeUnavailability.allCases {
            XCTAssertFalse(reason.explanation.isEmpty, reason.rawValue)
        }
        XCTAssertEqual(JudgeUnavailability.noReply.explanation, "the judge produced no output")
    }

    func testARunWithNothingScoredSaysWhyWhenTheJudgeFailed() {
        func record(_ reasons: [String?], scores: [Double?]) -> AutopilotRunRecord {
            let items = zip(reasons, scores).enumerated().map { index, pair in
                AutopilotRunRecord.ItemRecord(id: "i-\(index)", title: "Task", outcome: "done", duration: 1,
                                              executionID: nil, qualityScore: pair.1, judgeUnavailableReason: pair.0)
            }
            return AutopilotRunRecord(id: "r-1", startedAt: start, items: items,
                                      workerAgentName: "Worker", reviewerAgentName: "Reviewer")
        }

        XCTAssertEqual(record(["cancelled", "no-reply"], scores: [nil, nil]).judgeUnavailable, .noReply,
                       "a cancelled item is not a judge failure")
        XCTAssertNil(record(["no-reply", nil], scores: [nil, 0.9]).judgeUnavailable, "one score is a badge")
        XCTAssertNil(record(["a reason from a newer build"], scores: [nil]).judgeUnavailable)
    }

    // MARK: - What a history row shows

    func testASpanRunsUntilItCompletes() {
        var span = ExecutionSpan(nodeID: "worker", agentName: "Worker", startedAt: start)
        XCTAssertTrue(span.isRunning)

        span.completedAt = start.addingTimeInterval(90)
        span.outcome = .success

        XCTAssertFalse(span.isRunning)
        XCTAssertEqual(span.duration, 90)
    }

    func testABranchLinkCarriesItsWorktreeOnlyWhileThereIsOne() {
        let kept = BranchLink(branch: "kiteloop/a-1", shortName: "a-1", worktreePath: URL(filePath: "/tmp/a-1"))

        XCTAssertEqual(kept, BranchLink(branch: "kiteloop/a-1", shortName: "a-1", worktreePath: URL(filePath: "/tmp/a-1")))
        XCTAssertNotEqual(kept, BranchLink(branch: "kiteloop/a-1", shortName: "a-1", worktreePath: nil))
    }

    // MARK: - How far a project may go alone

    func testOnlyBothOldSwitchesOnSpelledLand() {
        XCTAssertEqual(ApprovalGate.fromLegacy(approveReviewPassedRuns: true, autoMergeOnApproval: true), .land)
        XCTAssertEqual(ApprovalGate.fromLegacy(approveReviewPassedRuns: true, autoMergeOnApproval: false), .propose)
        XCTAssertEqual(ApprovalGate.fromLegacy(approveReviewPassedRuns: false, autoMergeOnApproval: true), .propose)
    }

    func testEachAutonomyLevelHasAName() {
        XCTAssertEqual(AutopilotAutonomy.allCases.map(\.displayName), ["Off", "Propose", "Land"])
    }
}
