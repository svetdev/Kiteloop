import XCTest
import KiteloopTestSupport
@testable import KiteloopCore
@testable import KiteloopOutcomes

/// `set_outcome` and `list_outcomes` as an agent calls them, the block a run's
/// reviewer reads, and what the run's ending does to the proposals it filed.
final class OutcomeRunToolsTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var store: OutcomeStore!

    override func setUpWithError() throws {
        store = OutcomeStore(projectRoot: try makeTemporaryDirectory(prefix: "outcome-run-tools"))
        _ = try store.update { book in
            try book.create(OutcomeFields(["kind": "deliverable", "title": "Offline playback", "definitionOfDone": "Downloads play offline"]),
                            by: "control", at: now)
        }
    }

    private func propose(_ status: String, run: String? = "exec-1") -> String {
        OutcomeAgentTools.setOutcome(input: #"{"outcome":"offline-playback","status":"\#(status)","reason":"Player builds","files":["notes.md"]}"#,
                                     store: store, run: run, item: "offline-cache", by: "Builder", at: now)
    }

    // MARK: - The ending

    func testWhatEachEndingDoes() {
        XCTAssertEqual(OutcomeRunSettlement.of(itemOutcome: "done", landsReviewPassedWork: true), .approve)
        XCTAssertEqual(OutcomeRunSettlement.of(itemOutcome: "done", landsReviewPassedWork: false), .leave)
        XCTAssertEqual(OutcomeRunSettlement.of(itemOutcome: "awaiting-approval", landsReviewPassedWork: true), .leave)
        XCTAssertEqual(OutcomeRunSettlement.of(itemOutcome: "cancelled", landsReviewPassedWork: true), .reject("the run was cancelled"))
        XCTAssertEqual(OutcomeRunSettlement.of(itemOutcome: "blocked:verify failed", landsReviewPassedWork: true),
                       .reject("the run was blocked: verify failed"))
    }

    // MARK: - set_outcome

    func testSetOutcomeFilesAProposalTaggedWithTheRunAndItem() throws {
        let answer = propose("building")

        XCTAssertTrue(answer.hasPrefix("Proposal op-"), answer)
        let proposal = try XCTUnwrap(try store.load().proposals.first)
        XCTAssertEqual(proposal.run, "exec-1")
        XCTAssertEqual(proposal.item, "offline-cache")
        XCTAssertEqual(proposal.by, "Builder")
        XCTAssertEqual(proposal.files, ["notes.md"])
    }

    func testSetOutcomeSaysWhatWasRefused() {
        XCTAssertEqual(propose("planned"), "Error: 'offline-playback' is already planned")
        XCTAssertEqual(OutcomeAgentTools.setOutcome(input: "not json", store: store, run: nil, item: nil, by: "B"),
                       "Error: invalid set_outcome input")
    }

    func testListOutcomesNamesWhatMayBeProposed() {
        let text = OutcomeAgentTools.listOutcomes(store: store)
        XCTAssertTrue(text.contains("offline-playback [deliverable] planned"), text)
        XCTAssertTrue(text.contains("may propose: planned, building, atRisk, shipped"), text)
    }

    // MARK: - Review and settlement

    func testTheReviewerSeesOnlyThisRunsProposals() throws {
        _ = propose("building")
        _ = propose("atRisk", run: "exec-2")

        let block = try XCTUnwrap(OutcomeAgentTools.reviewBlock(try store.load(), run: "exec-1"))
        XCTAssertTrue(block.contains("## Outcome proposals in this run"))
        XCTAssertTrue(block.contains("`offline-playback`: planned → building — Player builds (evidence: notes.md)"), block)
        XCTAssertFalse(block.contains("atRisk"))
        XCTAssertNil(OutcomeAgentTools.reviewBlock(try store.load(), run: "exec-3"))
    }

    func testALandedRunApprovesItsProposalsAndRecordsTheGate() throws {
        _ = propose("building")
        _ = propose("atRisk", run: "exec-2")

        let settled = try store.update { $0.settle(run: "exec-1", .approve, at: now) }

        XCTAssertEqual(settled.count, 1)
        let book = try store.load()
        XCTAssertEqual(OutcomeStatus.status(of: try book.outcome("offline-playback")), "building")
        XCTAssertEqual(book.proposals.map(\.run), ["exec-2"], "another run's proposal is left alone")
        let approved = try XCTUnwrap(store.history().first { $0.event == .proposalApproved })
        XCTAssertEqual(approved.by, OutcomeRunSettlement.reviewGate)
        XCTAssertEqual(approved.run, "exec-1")
    }

    func testABlockedRunRejectsItsProposalsWithTheReason() throws {
        _ = propose("shipped")

        _ = try store.update { $0.settle(run: "exec-1", .reject("the run was blocked: verify failed"), at: now) }

        let book = try store.load()
        XCTAssertTrue(book.proposals.isEmpty)
        XCTAssertEqual(OutcomeStatus.status(of: try book.outcome("offline-playback")), "planned")
        XCTAssertEqual(store.history().first?.reason, "the run was blocked: verify failed")
    }

    func testAnApprovalOvertakenWithinTheRunIsRejectedNotLost() throws {
        _ = propose("building")
        _ = propose("building")

        _ = try store.update { $0.settle(run: "exec-1", .approve, at: now) }

        let events = store.history().filter { $0.event == .proposalApproved || $0.event == .proposalRejected }.map(\.event)
        XCTAssertEqual(events, [.proposalRejected, .proposalApproved], "newest first")
        XCTAssertTrue(try store.load().proposals.isEmpty)
    }
}
