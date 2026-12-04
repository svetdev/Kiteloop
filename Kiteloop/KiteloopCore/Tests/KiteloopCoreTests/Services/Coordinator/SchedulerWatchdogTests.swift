import XCTest
@testable import KiteloopCore

final class SchedulerWatchdogTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let interval: TimeInterval = 300

    private func needsRearm(enabled: Bool = true, armed: Bool = true,
                            silentFor: TimeInterval?, busy: Int = 0) -> Bool {
        SchedulerWatchdog.needsRearm(enabled: enabled, armed: armed,
                                     lastLookAt: silentFor.map { now.addingTimeInterval(-$0) },
                                     busySlots: busy, checkInterval: interval, now: now)
    }

    func testALoopSilentForTwoIntervalsIsRebuilt() {
        XCTAssertTrue(needsRearm(silentFor: 2 * interval + 1))
    }

    func testALoopThatLookedWithinTwoIntervalsIsLeftAlone() {
        XCTAssertFalse(needsRearm(silentFor: interval))
        XCTAssertFalse(needsRearm(silentFor: 2 * interval))
    }

    func testARunReallyInFlightIsNotDeafness() {
        // One run at a time: the loop awaits its run, so an hour without a
        // look is the loop working.
        XCTAssertFalse(needsRearm(silentFor: 3600, busy: 1))
    }

    func testASwitchedOffOrUnstartedLoopIsNeverRebuilt() {
        XCTAssertFalse(needsRearm(enabled: false, silentFor: 3600))
        XCTAssertFalse(needsRearm(armed: false, silentFor: 3600))
        XCTAssertFalse(needsRearm(silentFor: nil))
    }

    func testOnlySlotsWhoseProjectIsIdleAreStale() {
        let stale = SchedulerWatchdog.staleSlots(startsInFlight: ["/a", "/b"]) { $0 == "/a" }
        XCTAssertEqual(stale, ["/b"])
    }
}
