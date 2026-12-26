import XCTest
@testable import KiteloopFoundation

/// `MainThreadWork` is what lets a hitch line in the log name its cause.
final class MainThreadWorkTests: XCTestCase {

    func testWorkRecordedUnderOneLabelAddsUp() {
        let work = MainThreadWork()
        work.record("markdown render", milliseconds: 100, size: 4_000)
        work.record("markdown render", milliseconds: 50, size: 9_000)
        work.record("markdown render", milliseconds: 25, size: 2_000)

        XCTAssertEqual(work.drain(), [
            .init(label: "markdown render", milliseconds: 175, count: 3, largestSize: 9_000)
        ])
    }

    func testDrainListsTheCostliestFirstAndStartsAfresh() {
        let work = MainThreadWork()
        work.record("text layout", milliseconds: 20)
        work.record("markdown render", milliseconds: 300)
        work.record("chat rows", milliseconds: 80)

        XCTAssertEqual(work.drain().map(\.label), ["markdown render", "chat rows", "text layout"])
        XCTAssertEqual(work.drain(), [], "a drained window must not be reported twice")
    }

    func testMeasureReturnsTheWorksValueAndCountsIt() {
        let work = MainThreadWork()
        let value = work.measure("chat rows", size: 12) { 6 * 7 }

        XCTAssertEqual(value, 42)
        let shares = work.drain()
        XCTAssertEqual(shares.map(\.label), ["chat rows"])
        XCTAssertEqual(shares.first?.count, 1)
        XCTAssertEqual(shares.first?.largestSize, 12)
        XCTAssertGreaterThanOrEqual(shares.first?.milliseconds ?? -1, 0)
    }

    func testMeasureCountsWorkThatThrows() {
        struct Refused: Error {}
        let work = MainThreadWork()
        XCTAssertThrowsError(try work.measure("chat rows") { throw Refused() })
        XCTAssertEqual(work.drain().first?.count, 1)
    }

    func testSummaryNamesTheWorkAndWhatIsLeftOver() {
        let shares: [MainThreadWork.Share] = [
            .init(label: "markdown render", milliseconds: 520.7, count: 3, largestSize: 182_400),
            .init(label: "text layout", milliseconds: 180, count: 2)
        ]
        XCTAssertEqual(MainThreadWork.summary(of: shares, hitchMilliseconds: 744.9),
                       "markdown render 520ms ×3 (182 KB), text layout 180ms ×2; 44ms elsewhere")
    }

    func testSummaryLeavesOutARemainderUnderAMillisecond() {
        let shares: [MainThreadWork.Share] = [.init(label: "text layout", milliseconds: 250, count: 1)]
        XCTAssertEqual(MainThreadWork.summary(of: shares, hitchMilliseconds: 250.4), "text layout 250ms ×1")
        // work measured across the probe's edge can exceed the hitch it is reported with
        XCTAssertEqual(MainThreadWork.summary(of: shares, hitchMilliseconds: 240), "text layout 250ms ×1")
    }

    func testSummaryOfNothingMeasuredSaysSo() {
        XCTAssertEqual(MainThreadWork.summary(of: [], hitchMilliseconds: 6786), "unattributed")
    }

    func testSizeLabelsReadInTheUnitTheyReach() {
        XCTAssertEqual(MainThreadWork.sizeLabel(812), "812")
        XCTAssertEqual(MainThreadWork.sizeLabel(999), "999")
        XCTAssertEqual(MainThreadWork.sizeLabel(1_000), "1 KB")
        XCTAssertEqual(MainThreadWork.sizeLabel(182_400), "182 KB")
        XCTAssertEqual(MainThreadWork.sizeLabel(999_999), "999 KB")
        XCTAssertEqual(MainThreadWork.sizeLabel(3_400_000), "3.4 MB")
    }

    func testRecordingFromManyThreadsLosesNothing() {
        let work = MainThreadWork()
        DispatchQueue.concurrentPerform(iterations: 200) { _ in
            work.record("chat rows", milliseconds: 1)
        }
        XCTAssertEqual(work.drain(), [.init(label: "chat rows", milliseconds: 200, count: 200)])
    }
}
