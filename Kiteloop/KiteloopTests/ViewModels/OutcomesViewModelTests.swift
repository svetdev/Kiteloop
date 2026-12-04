import XCTest
import KiteloopCore
import KiteloopTestSupport
@testable import Kiteloop

/// The Outcomes page's model over a real project directory: it reads what
/// `OutcomeStore` wrote, counts statuses, rolls up the backlog, and answers
/// a proposal through `OutcomeBook.answer`, as the gated routes do.
@MainActor
final class OutcomesViewModelTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = try makeTemporaryDirectory(prefix: "outcomes-view-model")
    }

    private func seed() throws -> OutcomeStore {
        let store = OutcomeStore(projectRoot: root)
        _ = try store.update { book in
            _ = try book.create(OutcomeFields(["kind": "deliverable", "title": "Offline playback", "definitionOfDone": "Plays offline",
                                               "servedBy": ["item-1", "item-2", "gone"]]), by: "control", at: Date())
            return try book.fileProposal(OutcomeFields(["outcome": "offline-playback", "status": "building", "reason": "Started"]),
                                         by: "Builder", at: Date())
        }
        return store
    }

    func testItReadsTheStoreAndAnswersAProposal() async throws {
        let store = try seed()
        let model = OutcomesViewModel(project: KiteloopProject(rootURL: root), store: store, backlog: nil)

        model.reload()
        try await eventually { model.proposals.count == 1 }
        XCTAssertEqual(model.statusCounts.map(\.status), ["planned"])

        model.answer(try XCTUnwrap(model.proposals.first), approve: true)
        try await eventually { model.proposals.isEmpty && model.statusCounts.first?.status == "building" }
        XCTAssertEqual(store.history().first { $0.event == .proposalApproved }?.by, OutcomesViewModel.personName)
    }

    func testTheRollupCountsItemsByWhereTheyStand() {
        let rollup = OutcomeRollup(servedBy: ["a", "b", "c", "d", "gone"],
                                   statuses: ["a": "done", "b": "active", "c": "blocked", "d": "ready"])
        XCTAssertEqual([rollup.done, rollup.active, rollup.blocked, rollup.waiting, rollup.missing], [1, 1, 1, 1, 1])
        XCTAssertEqual(rollup.total, 5)
    }

    func testAStatusReadsAsWordsAndATone() {
        XCTAssertEqual(OutcomeStatusStyle.label("notVerified"), "not verified")
        XCTAssertEqual(OutcomeStatusStyle.tone("failing"), .bad)
        XCTAssertEqual(OutcomeStatusStyle.tone("onTrack"), .good)
        XCTAssertEqual(DeliverableCard.dueLine("2027-03-11", now: ISO8601DateFormatter().date(from: "2027-03-01T12:00:00Z")!),
                       "Due 2027-03-11 · 10 days left")
    }

    /// A proposal's origin names who filed it, then only what it carries.
    func testAProposalsOriginNamesWhatItCarries() {
        var proposal = OutcomeProposal(id: "p1", outcome: "o1", status: "partial", reason: "r", by: "worker", at: Date())
        XCTAssertEqual(OutcomeProposalsList.origin(proposal), "by worker")
        proposal.run = "run-7"
        proposal.item = "task-3"
        proposal.files = ["a.md", "b.json"]
        XCTAssertEqual(OutcomeProposalsList.origin(proposal), "by worker · run run-7 · item task-3 · a.md, b.json")
    }

    /// A history line says what changed — the move, when there is one — and
    /// who did it and why only when recorded.
    func testAHistoryLineSaysTheMoveAndWhoAndWhyWhenKnown() {
        var entry = OutcomeHistoryEntry(at: Date(), outcome: "captions-render", event: .created, by: nil)
        XCTAssertEqual(OutcomeHistoryList.line(entry), "captions-render: created")
        entry.event = .statusChanged
        entry.from = "notVerified"
        entry.to = "partial"
        entry.by = "control"
        entry.reason = "two of three pass"
        XCTAssertEqual(OutcomeHistoryList.line(entry),
                       "captions-render: notVerified → partial (control) — two of three pass")
    }

    func testThePreviewDataBuildsEveryKind() {
        let model = OutcomesPreviewData.model()
        XCTAssertEqual(Set(model.outcomes.map(\.kind)), Set(OutcomeKind.allCases))
        XCTAssertEqual(model.proposals.count, 1)
    }
}
