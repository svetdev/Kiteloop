import XCTest
@testable import KiteloopCore

final class WorkSinceQuietTests: XCTestCase {
    func testWorkThatWasOnlyARoutinesNeedsNoFinishedNotice() {
        var work = WorkSinceQuiet()
        work.turnBegan(byRoutine: true)
        XCTAssertTrue(work.takeWasOnlyRoutines())
    }

    func testAPersonsTurnBesideARoutinesStillGetsTheNotice() {
        var work = WorkSinceQuiet()
        work.turnBegan(byRoutine: true)
        work.turnBegan(byRoutine: false)
        XCTAssertFalse(work.takeWasOnlyRoutines())
    }

    func testWorkNoChatTurnStartedStillGetsTheNotice() {
        var work = WorkSinceQuiet()
        XCTAssertFalse(work.takeWasOnlyRoutines())
    }

    func testGoingQuietStartsTheNextStretchFromNothing() {
        var work = WorkSinceQuiet()
        work.turnBegan(byRoutine: false)
        XCTAssertFalse(work.takeWasOnlyRoutines())
        work.turnBegan(byRoutine: true)
        XCTAssertTrue(work.takeWasOnlyRoutines())
    }
}
