import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents
@testable import KiteloopAutopilot

/// What the unattended chip shows for an agent autopilot is driving.
final class UnattendedIndicatorModelTests: XCTestCase {

    func testAnAttendedAgentGetsNoIndicator() {
        XCTAssertNil(UnattendedIndicatorModel.of(agentName: "Builder", isUnattended: false, state: .working))
    }

    func testAWorkingAgentReadsAsUnattendedWithAFilledBolt() throws {
        let model = try XCTUnwrap(UnattendedIndicatorModel.of(agentName: "Builder", isUnattended: true, state: .working))
        XCTAssertEqual(model.label, "Unattended")
        XCTAssertTrue(model.isActive)
        XCTAssertEqual(model.symbol, "bolt.fill")
        XCTAssertTrue(model.help.hasPrefix("Builder is running unattended"))
    }

    func testAnAgentWaitingItsTurnReadsAsStandingBy() throws {
        let model = try XCTUnwrap(UnattendedIndicatorModel.of(agentName: "Reviewer", isUnattended: true, state: .idle))
        XCTAssertEqual(model.label, "Unattended · standing by")
        XCTAssertFalse(model.isActive)
        XCTAssertEqual(model.symbol, "bolt")
        XCTAssertTrue(model.help.hasPrefix("Reviewer is under autopilot control"))
    }
}
