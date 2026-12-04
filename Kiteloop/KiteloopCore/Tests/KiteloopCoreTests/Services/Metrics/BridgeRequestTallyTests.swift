@testable import KiteloopCore
import XCTest

/// `BridgeRequestTally` — each run's Copilot bridge turns, by the model that
/// answered, for the run's record.
final class BridgeRequestTallyTests: XCTestCase {

    func testARunsTurnsAreHandedOverOnceInOrder() {
        var tally = BridgeRequestTally()
        tally.note(executionID: "e1", model: "gpt-4.1")
        tally.note(executionID: "e2", model: "gpt-4o")
        tally.note(executionID: "e1", model: "claude-sonnet")

        XCTAssertEqual(tally.take(executionID: "e1"), ["gpt-4.1", "claude-sonnet"])
        XCTAssertEqual(tally.take(executionID: "e1"), [], "taken, not copied")
        XCTAssertEqual(tally.take(executionID: "e2"), ["gpt-4o"])
    }

    func testNoExecutionHasNoTurns() {
        var tally = BridgeRequestTally()
        tally.note(executionID: "e1", model: "gpt-4.1")
        XCTAssertEqual(tally.take(executionID: nil), [])
        XCTAssertEqual(tally.take(executionID: "unknown"), [])
    }
}
