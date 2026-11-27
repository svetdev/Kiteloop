import XCTest
import KiteloopCore
@testable import KiteloopCore
@testable import KiteloopAutopilot
@testable import KiteloopBacklog

/// The rescue extension's decision half: whether a merge-gate exclusion is
/// worth spending one capped agent run on, and the prompt/state that run is
/// built from — both exercised without git, an agent or a clock.
final class RescueRunTests: XCTestCase {

    // MARK: - classify

    func testAnExclusionIsWorthARescueWhenConsentedAndNeverRescuedBefore() {
        let signals = RescueRun.Signals(itemID: "item-1", autonomousWorkEnabled: true, alreadyRescued: false)
        XCTAssertEqual(RescueRun.classify(signals), .spawn)
    }

    /// A rescue is itself unattended work, and nothing here may start it
    /// without the project's own consent — asked first, before the ledger.
    func testNoRescueWithoutConsentForAutonomousWork() {
        let signals = RescueRun.Signals(itemID: "item-1", autonomousWorkEnabled: false, alreadyRescued: false)
        guard case .skip(let reason) = RescueRun.classify(signals) else {
            return XCTFail("consent must be required")
        }
        XCTAssertTrue(reason.contains("autonomous work is off"), reason)
    }

    /// One rescue per item, ever: a second qualifying exclusion on an item
    /// already rescued once — landed or not — does not spawn a second one.
    func testASecondRescueOnTheSameItemIsSkipped() {
        let signals = RescueRun.Signals(itemID: "item-1", autonomousWorkEnabled: true, alreadyRescued: true)
        guard case .skip(let reason) = RescueRun.classify(signals) else {
            return XCTFail("an item already rescued must not be rescued again")
        }
        XCTAssertTrue(reason.contains("already spent"), reason)
    }

    /// Consent is checked before the ledger — an item with no rescue on
    /// record yet is still refused outright when the project has not agreed
    /// to unattended work.
    func testConsentIsCheckedBeforeTheLedger() {
        let signals = RescueRun.Signals(itemID: "item-1", autonomousWorkEnabled: false, alreadyRescued: true)
        guard case .skip(let reason) = RescueRun.classify(signals) else {
            return XCTFail("consent must still gate an already-rescued item")
        }
        XCTAssertTrue(reason.contains("autonomous work is off"), reason)
    }

    // MARK: - Ledger

    func testAFreshLedgerHasNoRescueOnRecord() {
        XCTAssertFalse(RescueRun.Ledger().hasRescued(project: "demo", itemID: "item-1"))
    }

    func testRecordingARescueMakesItVisibleToHasRescued() {
        var ledger = RescueRun.Ledger()
        ledger.record(project: "demo", itemID: "item-1", outcome: "rescued", reason: "merged")
        XCTAssertTrue(ledger.hasRescued(project: "demo", itemID: "item-1"))
    }

    /// A failed rescue still spent the one attempt `classify` allows.
    func testAFailedRescueStillCountsAsSpent() {
        var ledger = RescueRun.Ledger()
        ledger.record(project: "demo", itemID: "item-1", outcome: "failed", reason: "review rejected")
        XCTAssertTrue(ledger.hasRescued(project: "demo", itemID: "item-1"))
    }

    func testALedgerEntryIsScopedToItsOwnProjectAndItem() {
        var ledger = RescueRun.Ledger()
        ledger.record(project: "demo", itemID: "item-1", outcome: "rescued", reason: "merged")
        XCTAssertFalse(ledger.hasRescued(project: "other", itemID: "item-1"))
        XCTAssertFalse(ledger.hasRescued(project: "demo", itemID: "item-2"))
    }

    func testALedgerRoundTripsThroughDisk() throws {
        let tempDir = try makeTemporaryDirectory(prefix: "rescue-run-ledger")
        let url = tempDir.appending(path: "rescue-run.jsonl")
        RescueRun.Ledger.append(
            RescueRun.Ledger.Entry(at: Date(), project: "demo", itemID: "item-1",
                                   outcome: "rescued", reason: "merged"),
            to: url)

        let reloaded = RescueRun.Ledger.load(from: url)
        XCTAssertTrue(reloaded.hasRescued(project: "demo", itemID: "item-1"))
    }

    // MARK: - Outcome vocabulary

    /// Distinguishable from every ordinary outcome string, so a machine
    /// rescue is never silently folded into `done` or an ordinary `blocked`.
    func testOutcomeStringsAreDistinguishableFromOrdinaryOnes() {
        XCTAssertEqual(RescueRun.rescuedOutcome, "rescued")
        XCTAssertNotEqual(RescueRun.rescuedOutcome, "done")
        XCTAssertNotEqual(RescueRun.rescuedOutcome, "awaiting-approval")
        XCTAssertEqual(RescueRun.rescueFailedOutcome, "blocked:rescue-failed")
        XCTAssertTrue(RescueRun.rescueFailedOutcome.hasPrefix("blocked:"),
                      "still a blocked:<reason>, so nothing reading that prefix has to special-case it")
    }
}
