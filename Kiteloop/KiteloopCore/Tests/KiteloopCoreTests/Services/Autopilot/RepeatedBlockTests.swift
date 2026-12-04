import XCTest
@testable import KiteloopCore
@testable import KiteloopAutopilot

final class RepeatedBlockTests: XCTestCase {

    func testTheSameBlockTwiceParksTheItem() {
        let outcomes = ["blocked:verify failed after 12s", "blocked:Verify failed after 40s"]
        XCTAssertEqual(RepeatedBlock.parkReason(noWorkOutcomes: outcomes),
                       "blocked 2 times in a row for the same reason: Verify failed after 40s")
    }

    func testOneBlockOrTwoDifferentOnesDoNot() {
        XCTAssertNil(RepeatedBlock.parkReason(noWorkOutcomes: ["blocked:no tests found"]))
        XCTAssertNil(RepeatedBlock.parkReason(noWorkOutcomes: ["blocked:no tests found", "blocked:merge refused"]))
        XCTAssertNil(RepeatedBlock.parkReason(noWorkOutcomes: ["blocked:no tests found", "cancelled"]))
        XCTAssertNil(RepeatedBlock.parkReason(noWorkOutcomes: []))
    }

    func testTheCeilingsOwnEmptyRunReasonAndStallsAreLeftToTheCeiling() {
        let empty = "blocked:run produced no work — no commits and an unchanged worktree"
        XCTAssertNil(RepeatedBlock.parkReason(noWorkOutcomes: [empty, empty]))
        XCTAssertNil(RepeatedBlock.parkReason(noWorkOutcomes: ["blocked:stalled: no progress", "blocked:stalled: no progress"]))
        XCTAssertNotNil(RepeatedBlock.parkReason(noWorkOutcomes: [empty + " — the worker: this needs an owner decision"]))
    }

    func testAnOwnersDecisionParksAfterOneAttempt() {
        let reason = RepeatedBlock.parkReason(
            noWorkOutcomes: ["blocked:Which threshold to use is an owner decision; not changing the pre-registration"])
        XCTAssertEqual(reason?.hasPrefix("the last attempt says it needs an owner's decision"), true, reason ?? "nil")
    }
}
