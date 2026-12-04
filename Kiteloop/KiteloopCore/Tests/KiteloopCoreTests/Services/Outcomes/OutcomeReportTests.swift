import XCTest
@testable import KiteloopCore
@testable import KiteloopOutcomes

/// What the control API reports for each outcome: status, the kind's own
/// fields, the backlog roll-up and the pending proposals.
final class OutcomeReportTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testTheRollupCountsServingItemsByStatusAndNamesMissingOnes() {
        let rollup = OutcomeReport.rollup(["item-1", "item-2", "item-3", "gone"],
                                          statuses: ["item-1": "done", "item-2": "done", "item-3": "ready"])
        XCTAssertEqual(rollup["total"] as? Int, 4)
        XCTAssertEqual(rollup["counts"] as? [String: Int], ["done": 2, "ready": 1])
        XCTAssertEqual(rollup["missing"] as? [String], ["gone"])
    }

    func testATestCaseCarriesItsCellsAndAMetricItsLatestReading() throws {
        var book = OutcomeBook()
        let testCase = try book.create(OutcomeFields(["kind": "test-case", "title": "Seek works", "scenario": "Seek to 1:00",
                                                      "axes": ["platform": ["ios", "android"]], "servedBy": ["item-1"]]),
                                       by: "control", at: now)
        _ = try book.addEvidence(testCase.id, OutcomeFields(["method": "manual", "cell": ["platform": "ios"], "result": "pass"]),
                                 by: "control", at: now)
        let metric = try book.create(OutcomeFields(["kind": "metric", "title": "Rebuffers", "unit": "count", "target": 0,
                                                    "direction": "down", "guard": true]), by: "control", at: now)
        _ = try book.addEvidence(metric.id, OutcomeFields(["method": "automated", "value": 0]), by: "ci", at: now)
        _ = try book.create(OutcomeFields(["kind": "hypothesis", "title": "H", "claim": "C", "positiveWhen": "P"]),
                            by: "control", at: now)
        _ = try book.fileProposal(OutcomeFields(["outcome": "h", "status": "measuring", "reason": "r"]), by: "a", at: now)

        let report = OutcomeReport.json(book, backlogStatuses: ["item-1": "active"])

        let cells = try XCTUnwrap(report[0]["cells"] as? [[String: Any]])
        XCTAssertEqual(report[0]["status"] as? String, "partial")
        XCTAssertEqual(cells.map { $0["status"] as? String }, ["passing", "notVerified"])
        XCTAssertEqual((report[0]["backlog"] as? [String: Any])?["counts"] as? [String: Int], ["active": 1])
        XCTAssertEqual(report[1]["status"] as? String, "onTrack")
        XCTAssertEqual((report[1]["latest"] as? [String: Any])?["value"] as? Double, 0)
        XCTAssertEqual(report[2]["pendingProposals"] as? Int, 1)
        XCTAssertEqual(report[2]["locked"] as? Bool, false)
        XCTAssertEqual(report[2]["blocked"] as? Bool, false)
        XCTAssertEqual(report[2]["blockedOn"] as? [String], [])
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: report))
    }
}
