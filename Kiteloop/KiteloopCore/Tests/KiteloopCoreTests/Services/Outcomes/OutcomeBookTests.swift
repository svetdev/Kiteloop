import XCTest
@testable import KiteloopCore
@testable import KiteloopOutcomes

/// Every change an outcome can take — its shape, its evidence, a proposal and
/// its answer — and the history line each one leaves.
final class OutcomeBookTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var book = OutcomeBook()

    override func setUp() {
        book = OutcomeBook()
    }

    @discardableResult
    private func create(_ fields: [String: Any]) throws -> Outcome {
        try book.create(OutcomeFields(fields), by: "control", at: now)
    }

    private func assertRefused(_ status: Int, _ message: String? = nil, _ body: () throws -> Void,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            let refusal = error as? OutcomeError
            XCTAssertEqual(refusal?.status, status, "\(error)", file: file, line: line)
            if let message { XCTAssertEqual(refusal?.message, message, file: file, line: line) }
        }
    }

    private var hypothesis: [String: Any] {
        ["kind": "hypothesis", "title": "Preloading cuts startup", "claim": "Preloading the manifest cuts startup",
         "positiveWhen": "p50 startup drops 20% over a week"]
    }

    // MARK: - Creating

    func testCreatingSlugsTheIdAndRecordsIt() throws {
        let outcome = try create(hypothesis)
        XCTAssertEqual(outcome.id, "preloading-cuts-startup")
        XCTAssertEqual(OutcomeStatus.status(of: outcome), "open")
        XCTAssertEqual(book.history.map(\.event), [.created])
    }

    func testEachKindNeedsItsOwnFields() throws {
        assertRefused(400, "A hypothesis must have \"positiveWhen\"") {
            try create(["kind": "hypothesis", "title": "T", "claim": "C"])
        }
        assertRefused(400, "A metric must have \"unit\"") {
            try create(["kind": "metric", "title": "T", "target": 1, "direction": "down"])
        }
        assertRefused(400) { try create(["kind": "test-case", "title": "T", "scenario": "S", "unit": "ms"]) }
        assertRefused(400) { try create(["kind": "metric", "title": "T", "unit": "ms", "target": "1", "direction": "down"]) }
        assertRefused(400) { try create(["kind": "goal", "title": "T"]) }
        XCTAssertTrue(book.outcomes.isEmpty)
    }

    func testAStatusOnCreationIsRefused() {
        assertRefused(409) { try create(hypothesis.merging(["status": "supported"]) { _, new in new }) }
        assertRefused(400) {
            try create(["kind": "test-case", "title": "T", "scenario": "S", "status": "passing"])
        }
    }

    func testADuplicateIdIsRefused() throws {
        try create(hypothesis)
        assertRefused(409, "An outcome 'preloading-cuts-startup' already exists") { try create(hypothesis) }
    }

    func testBlockedByMustNameAnOutcome() throws {
        try create(hypothesis)
        assertRefused(400) {
            try create(["kind": "deliverable", "title": "Ship it", "definitionOfDone": "Live", "blockedBy": ["nope"]])
        }
        let shipped = try create(["kind": "deliverable", "title": "Ship it", "definitionOfDone": "Live",
                                  "blockedBy": ["preloading-cuts-startup"], "due": "2027-03-01",
                                  "steps": [["title": "Player", "states": ["ios": "done", "android": "doing"]]]])
        XCTAssertEqual(shipped.steps?.first?.states?["android"], .doing)
        assertRefused(400) {
            try create(["kind": "deliverable", "title": "Other", "definitionOfDone": "Live", "due": "next week"])
        }
    }

    // MARK: - Editing

    func testAJudgedStatusIsRefusedOnEditNamingTheProposalsRoute() throws {
        let outcome = try create(hypothesis)
        assertRefused(409, "A hypothesis's status changes only through an approved proposal: POST /v1/outcomes/proposals") {
            _ = try book.update(outcome.id, OutcomeFields(["status": "supported"]), by: "control", at: now)
        }
    }

    func testPositiveWhenLocksOnceTheHypothesisLeavesOpen() throws {
        let outcome = try create(hypothesis)
        _ = try book.update(outcome.id, OutcomeFields(["positiveWhen": "p50 drops 30%"]), by: "control", at: now)
        let proposal = try book.fileProposal(OutcomeFields(["outcome": outcome.id, "status": "measuring", "reason": "Started"]),
                                             by: "agent", at: now)
        _ = try book.answer(proposal.id, approve: true, by: "control", at: now)

        assertRefused(409, "\"positiveWhen\" is locked: the hypothesis left open (it is measuring)") {
            _ = try book.update(outcome.id, OutcomeFields(["positiveWhen": "p50 drops 5%"]), by: "control", at: now)
        }
        let (unchanged, _) = try book.update(outcome.id, OutcomeFields(["title": "Renamed"]), by: "control", at: now)
        XCTAssertEqual(unchanged.positiveWhen, "p50 drops 30%")
    }

    func testPositiveWhenIsLockedWhileAProposalOnItIsPending() throws {
        let outcome = try create(hypothesis)
        _ = try book.fileProposal(OutcomeFields(["outcome": outcome.id, "status": "measuring", "reason": "r"]), by: "a", at: now)
        assertRefused(409, "\"positiveWhen\" is locked while a proposal on '\(outcome.id)' is pending") {
            _ = try book.update(outcome.id, OutcomeFields(["positiveWhen": "Something easier"]), by: "control", at: now)
        }
        XCTAssertNoThrow(try book.update(outcome.id, OutcomeFields(["title": "Still editable"]), by: "control", at: now))
    }

    func testABlockedByCycleIsRefused() throws {
        let first = try create(["kind": "deliverable", "title": "First", "definitionOfDone": "Live"])
        let second = try create(["kind": "deliverable", "title": "Second", "definitionOfDone": "Live", "blockedBy": [first.id]])
        let third = try create(["kind": "deliverable", "title": "Third", "definitionOfDone": "Live", "blockedBy": [second.id]])
        assertRefused(409) {
            _ = try book.update(first.id, OutcomeFields(["blockedBy": [third.id]]), by: "control", at: now)
        }
        XCTAssertEqual(try book.outcome(first.id).blockedBy, [])
    }

    func testAnEditRecordsTheFieldsItNamed() throws {
        let outcome = try create(hypothesis)
        let (_, named) = try book.update(outcome.id, OutcomeFields(["project": "video-player", "outcome": outcome.id,
                                                                    "title": "New", "servedBy": ["item-1"]]),
                                         by: "control", at: now)
        XCTAssertEqual(named, ["servedBy", "title"])
        XCTAssertEqual(book.history.last?.fields, ["servedBy", "title"])
        assertRefused(400) { _ = try book.update(outcome.id, OutcomeFields(["project": "x"]), by: "control", at: now) }
        assertRefused(404) { _ = try book.update("nope", OutcomeFields(["title": "x"]), by: "control", at: now) }
    }

    // MARK: - Deleting

    func testDeletingDropsPendingProposalsAndIsRefusedWhileSomethingIsBlockedByIt() throws {
        let first = try create(hypothesis)
        _ = try book.fileProposal(OutcomeFields(["outcome": first.id, "status": "measuring", "reason": "r"]), by: "a", at: now)
        let second = try create(["kind": "deliverable", "title": "Ship", "definitionOfDone": "Live", "blockedBy": [first.id]])

        assertRefused(409) { try book.delete(first.id, by: "control", at: now) }
        try book.delete(second.id, by: "control", at: now)
        try book.delete(first.id, by: "control", at: now)
        XCTAssertTrue(book.outcomes.isEmpty)
        XCTAssertTrue(book.proposals.isEmpty)
        assertRefused(404) { try book.delete(first.id, by: "control", at: now) }
    }

    // MARK: - Evidence

    func testTestCaseEvidenceNamesACellAndMovesTheStatus() throws {
        let outcome = try create(["kind": "test-case", "title": "Captions render", "scenario": "Turn captions on",
                                  "axes": ["platform": ["ios", "android"]]])
        let evidence = try book.addEvidence(outcome.id, OutcomeFields([
            "method": "automated", "cell": ["platform": "ios"], "result": "fail", "source": "ci-123", "files": ["log.txt"]
        ]), by: "operator", at: now)

        XCTAssertEqual(evidence.by, "operator")
        XCTAssertEqual(OutcomeStatus.status(of: try book.outcome(outcome.id)), "failing")
        let transition = try XCTUnwrap(book.history.last)
        XCTAssertEqual(transition.event, .statusChanged)
        XCTAssertEqual(transition.from, "notVerified")
        XCTAssertEqual(transition.to, "failing")
    }

    func testEvidenceThatDoesNotFitTheKindIsRefused() throws {
        let testCase = try create(["kind": "test-case", "title": "Captions", "scenario": "S",
                                   "axes": ["platform": ["ios", "android"]]])
        let metric = try create(["kind": "metric", "title": "Crashes", "unit": "count", "target": 0, "direction": "down"])
        let judged = try create(hypothesis)
        let bad: [(String, [String: Any])] = [
            (testCase.id, ["method": "manual", "cell": ["platform": "web"], "result": "pass"]),
            (testCase.id, ["method": "manual", "cell": ["os": "ios"], "result": "pass"]),
            (testCase.id, ["method": "manual", "cell": ["platform": "ios"]]),
            (metric.id, ["method": "manual"]),
            (metric.id, ["method": "manual", "value": 1, "result": "pass"]),
            (judged.id, ["method": "manual", "value": 1]),
            (judged.id, ["method": "telepathy"]),
            (judged.id, ["method": "manual", "colour": "red"])
        ]
        for (id, fields) in bad {
            assertRefused(400) { _ = try book.addEvidence(id, OutcomeFields(fields), by: "control", at: now) }
        }
        let attached = try book.addEvidence(judged.id, OutcomeFields(["method": "agent", "note": "Early numbers"]),
                                            by: "control", at: now)
        XCTAssertEqual(attached.note, "Early numbers")
        XCTAssertEqual(OutcomeStatus.status(of: try book.outcome(judged.id)), "open", "evidence moves no judgement")
    }

    // MARK: - Proposals

    func testAnApprovedProposalMovesTheJudgementAndARejectedOneDoesNot() throws {
        let outcome = try create(hypothesis)
        let rejected = try book.fileProposal(OutcomeFields(["outcome": outcome.id, "status": "refuted", "reason": "No"]),
                                             by: "agent", at: now)
        _ = try book.answer(rejected.id, approve: false, by: "control", at: now)
        XCTAssertEqual(OutcomeStatus.status(of: try book.outcome(outcome.id)), "open")

        let approved = try book.fileProposal(OutcomeFields(["outcome": outcome.id, "status": "supported", "reason": "Week of data",
                                                            "files": ["report.md"], "run": "run-7"]), by: "agent", at: now)
        _ = try book.answer(approved.id, approve: true, by: "control", at: now)
        XCTAssertEqual(OutcomeStatus.status(of: try book.outcome(outcome.id)), "supported")
        XCTAssertTrue(book.proposals.isEmpty)
        XCTAssertEqual(book.history.suffix(2).map(\.event), [.statusChanged, .proposalApproved])
        assertRefused(404) { _ = try book.answer(approved.id, approve: true, by: "control", at: now) }
    }

    func testAProposalIsRefusedWhereNothingCanMove() throws {
        let outcome = try create(hypothesis)
        let metric = try create(["kind": "metric", "title": "Crashes", "unit": "count", "target": 0, "direction": "down"])
        assertRefused(409) { _ = try book.fileProposal(OutcomeFields(["outcome": metric.id, "status": "met", "reason": "r"]), by: "a", at: now) }
        assertRefused(409) { _ = try book.fileProposal(OutcomeFields(["outcome": outcome.id, "status": "open", "reason": "r"]), by: "a", at: now) }
        assertRefused(400) { _ = try book.fileProposal(OutcomeFields(["outcome": outcome.id, "status": "shipped", "reason": "r"]), by: "a", at: now) }
        assertRefused(400) { _ = try book.fileProposal(OutcomeFields(["outcome": outcome.id, "status": "supported"]), by: "a", at: now) }
    }

    func testApprovingAProposalOvertakenByAnotherIsRefusedAndStaysPending() throws {
        let outcome = try create(["kind": "deliverable", "title": "Ship", "definitionOfDone": "Live"])
        let first = try book.fileProposal(OutcomeFields(["outcome": outcome.id, "status": "building", "reason": "r"]), by: "a", at: now)
        let second = try book.fileProposal(OutcomeFields(["outcome": outcome.id, "status": "building", "reason": "r"]), by: "a", at: now)
        _ = try book.answer(first.id, approve: true, by: "control", at: now)
        assertRefused(409) { _ = try book.answer(second.id, approve: true, by: "control", at: now) }
        XCTAssertEqual(book.proposals.map(\.id), [second.id])
    }
}
