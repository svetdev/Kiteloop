import XCTest
import KiteloopCore
@testable import Kiteloop

/// The pure halves of three backlog answers: what an approval at the gate
/// reports for each way it can end, what a listed item says about whether
/// pickup would take it, and which status a groom asks for. Each is a
/// function of its arguments, so these need no server.
@MainActor
final class KiteloopControlServerAnswerShapeTests: XCTestCase {

    // MARK: - An approval at the gate

    func testAMergedApprovalIsDoneAndNamesWhatTheMergeWasGatedOn() {
        let answer = KiteloopControlServer.gateAnswer(.approvedAndMerged(commit: "abc1234"), verify: ["swift test"])

        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(answer.fields["merged"] as? Bool, true)
        XCTAssertEqual(answer.fields["resolved"] as? String, "approved")
        XCTAssertEqual(answer.fields["status"] as? String, BacklogItemStatus.done.rawValue)
        XCTAssertEqual(answer.fields["verify"] as? [String], ["swift test"])
    }

    func testAnApprovalThatSkippedTheMergeIsDoneAndSaysWhyNothingMerged() {
        let answer = KiteloopControlServer.gateAnswer(.approvedWithoutMerge("auto-merge is off"), verify: ["swift test"])

        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(answer.fields["merged"] as? Bool, false)
        XCTAssertEqual(answer.fields["mergeSkipped"] as? String, "auto-merge is off")
        XCTAssertEqual(answer.fields["status"] as? String, BacklogItemStatus.done.rawValue)
        XCTAssertNil(answer.fields["verify"], "nothing was verified, so nothing is named as the gate")
    }

    func testARefusedMergeLeavesTheItemAtTheGateWithTheVerifyOutput() {
        let answer = KiteloopControlServer.gateAnswer(
            .mergeFailed("verify failed on merged tree", verifyOutput: "1 test failed"), verify: ["swift test"])

        XCTAssertEqual(answer.status, 409)
        XCTAssertEqual(answer.fields["merged"] as? Bool, false)
        XCTAssertEqual(answer.fields["resolved"] as? String, "not approved")
        XCTAssertEqual(answer.fields["status"] as? String, BacklogItemStatus.awaitingApproval.rawValue)
        XCTAssertEqual(answer.fields["reason"] as? String, "verify failed on merged tree")
        XCTAssertEqual(answer.fields["verifyOutput"] as? String, "1 test failed")
    }

    func testARefusedMergeWithNoOutputCarriesNoVerifyOutputField() {
        let silent = KiteloopControlServer.gateAnswer(.mergeFailed("conflict", verifyOutput: ""), verify: [])
        let absent = KiteloopControlServer.gateAnswer(.mergeFailed("conflict", verifyOutput: nil), verify: [])

        XCTAssertNil(silent.fields["verifyOutput"])
        XCTAssertNil(absent.fields["verifyOutput"])
        XCTAssertEqual(silent.status, 409)
    }

    func testWorkThatNeverReachedABranchIsNotAnApproval() {
        let answer = KiteloopControlServer.gateAnswer(.workNotOnBranch("the checkout is dirty"), verify: ["swift test"])

        XCTAssertEqual(answer.status, 409)
        XCTAssertEqual(answer.fields["resolved"] as? String, "not approved")
        XCTAssertEqual(answer.fields["status"] as? String, BacklogItemStatus.awaitingApproval.rawValue)
        XCTAssertEqual(answer.fields["reason"] as? String, "the checkout is dirty")
        XCTAssertNil(answer.fields["verify"])
    }

    // MARK: - Whether pickup would take a listed item

    func testAGroomedItemWithNoAttemptHistoryIsReadyAndSaysNothingElse() {
        let fields = KiteloopControlServer.readinessFields(verdict: .ready, ceiling: nil)

        XCTAssertEqual(fields["ready"] as? Bool, true)
        XCTAssertEqual(fields.count, 1, "no count without a history, and no reasons without a refusal")
    }

    func testAnItemUnderTheCeilingReportsItsStreakWithoutBeingRetired() {
        let ceiling = RetryCeiling.Verdict(noWorkAttempts: 1, limit: 3)

        let fields = KiteloopControlServer.readinessFields(verdict: .ready, ceiling: ceiling)

        XCTAssertEqual(fields["ready"] as? Bool, true)
        XCTAssertEqual(fields["noWorkAttempts"] as? Int, 1)
        XCTAssertNil(fields["retired"])
        XCTAssertNil(fields["notReady"])
    }

    func testARetiredItemIsNotReadyAndTheCeilingIsNamedAfterTheGroomingClauses() {
        let ungroomed = DefinitionOfReady.Verdict(unmet: [.what], reasons: ["no What section"])
        let ceiling = RetryCeiling.Verdict(noWorkAttempts: 3, limit: 3)

        let fields = KiteloopControlServer.readinessFields(verdict: ungroomed, ceiling: ceiling)

        XCTAssertEqual(fields["ready"] as? Bool, false)
        XCTAssertEqual(fields["retired"] as? Bool, true)
        XCTAssertEqual(fields["noWorkAttempts"] as? Int, 3)
        XCTAssertEqual(fields["notReady"] as? [String], ["no What section", ceiling.summary])
    }

    func testAGroomedItemAtTheCeilingIsNotReadyEither() {
        let ceiling = RetryCeiling.Verdict(noWorkAttempts: 3, limit: 3)

        let fields = KiteloopControlServer.readinessFields(verdict: .ready, ceiling: ceiling)

        XCTAssertEqual(fields["ready"] as? Bool, false)
        XCTAssertEqual(fields["notReady"] as? [String], [ceiling.summary])
    }

    // MARK: - The status a groom asks for

    func testAGroomPromotesUnlessItSaysDraft() {
        XCTAssertEqual(KiteloopControlServer.groomTarget([:]), .ready)
        XCTAssertEqual(KiteloopControlServer.groomTarget(["status": "ready"]), .ready)
        XCTAssertEqual(KiteloopControlServer.groomTarget(["status": "draft"]), .draft)
    }

    func testAGroomRefusesAnyOtherStatus() {
        XCTAssertNil(KiteloopControlServer.groomTarget(["status": BacklogItemStatus.done.rawValue]))
        XCTAssertNil(KiteloopControlServer.groomTarget(["status": "nonsense"]))
    }
}
