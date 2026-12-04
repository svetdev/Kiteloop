@testable import KiteloopCore
import KiteloopTestSupport
import XCTest

/// How a project's jobs share it — one long and one short at a time — and
/// the queue that lands their commits one at a time.
final class JobSlotsTests: XCTestCase {

    private func running(_ id: String, _ slot: JobSlot?) -> JobState {
        JobState(itemID: id, command: "x", pid: 1, processStartedAt: nil, startedAt: Date(), slot: slot)
    }

    // MARK: - Classing

    func testAJobAtOrUnderTheLimitIsShortAndAnythingElseLong() {
        XCTAssertEqual(JobSlots.slot(timeout: 300, shortJobMaxMinutes: 30), .short)
        XCTAssertEqual(JobSlots.slot(timeout: 1800, shortJobMaxMinutes: 30), .short, "at the limit is short")
        XCTAssertEqual(JobSlots.slot(timeout: 1801, shortJobMaxMinutes: 30), .long)
        XCTAssertEqual(JobSlots.slot(timeout: nil, shortJobMaxMinutes: 30), .long, "no timeout is long")
    }

    func testALimitOfZeroMakesEveryJobLong() {
        XCTAssertEqual(JobSlots.slot(timeout: 60, shortJobMaxMinutes: 0), .long)
    }

    func testTheLimitIsClampedToZeroToADay() {
        XCTAssertEqual(JobSlots.clamp(-5), 0)
        XCTAssertEqual(JobSlots.clamp(45), 45)
        XCTAssertEqual(JobSlots.clamp(5000), 1440)
    }

    // MARK: - Occupancy

    func testOneLongAndOneShortRunTogetherButTwoOfAKindDoNot() {
        let long = running("lint", .long)
        XCTAssertNil(JobSlots.occupant(for: .short, running: [long], shortJobMaxMinutes: 30))
        XCTAssertEqual(JobSlots.occupant(for: .long, running: [long], shortJobMaxMinutes: 30)?.itemID, "lint")

        let both = [long, running("probe", .short)]
        XCTAssertEqual(JobSlots.occupant(for: .short, running: both, shortJobMaxMinutes: 30)?.itemID, "probe")
        XCTAssertEqual(JobSlots.occupant(for: .long, running: both, shortJobMaxMinutes: 30)?.itemID, "lint")
    }

    func testWithTheShortSlotOffAnyRunningJobHoldsTheOneSlot() {
        let short = running("probe", .short)
        XCTAssertEqual(JobSlots.occupant(for: .long, running: [short], shortJobMaxMinutes: 0)?.itemID, "probe")
        XCTAssertNil(JobSlots.occupant(for: .long, running: [], shortJobMaxMinutes: 0))
    }

    func testAStateWrittenBeforeSlotsReadsAsLong() {
        let old = running("lint", nil)
        XCTAssertEqual(old.slotOrLong, .long)
        XCTAssertEqual(JobSlots.occupant(for: .long, running: [old], shortJobMaxMinutes: 30)?.itemID, "lint")
        XCTAssertNil(JobSlots.occupant(for: .short, running: [old], shortJobMaxMinutes: 30))
    }

    func testTheSlotIsRecordedAndReadBack() throws {
        let files = JobFiles(projectRoot: try makeTemporaryDirectory(prefix: "job-slots"), itemID: "probe")
        try JobStore.save(running("probe", .short), to: files)
        XCTAssertEqual(JobStore.load(files)?.slot, .short)
    }

    func testTheBusyReasonNamesTheSlotAndTheJobHoldingIt() {
        XCTAssertEqual(JobSlots.busyReason(running("lint", .long), shortJobMaxMinutes: 30),
                       "another long job is running (lint)")
        XCTAssertEqual(JobSlots.busyReason(running("probe", .short), shortJobMaxMinutes: 30),
                       "another short job is running (probe)")
        XCTAssertEqual(JobSlots.busyReason(running("lint", .long), shortJobMaxMinutes: 0),
                       "another job is running (lint)")
    }

    // MARK: - Landing one at a time

    /// Counts work in flight, and the most ever in flight at once.
    private final class Overlap: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0
        private(set) var most = 0

        func enter() { lock.withLock { now += 1; most = max(most, now) } }
        func leave() { lock.withLock { now -= 1 } }
    }

    func testLandingsSubmittedTogetherRunOneAtATime() async {
        let queue = JobLandingQueue()
        let overlap = Overlap()
        await withTaskGroup(of: Int.self) { group in
            for index in 0..<6 {
                group.addTask {
                    await queue.run {
                        overlap.enter()
                        for _ in 0..<1_000 { sched_yield() }  // room for another to enter, were it let in
                        overlap.leave()
                        return index
                    }
                }
            }
            var finished = 0
            for await _ in group { finished += 1 }
            XCTAssertEqual(finished, 6)
        }
        XCTAssertEqual(overlap.most, 1)
    }

    func testTwoJobsCommittingThroughTheQueueEachCommitOnlyTheirOwnPaths() async throws {
        let root = try makeTemporaryDirectory(prefix: "job-landing")
        let path = root.path(percentEncoded: false)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"],
                     ["commit", "-q", "--allow-empty", "-m", "base"]] {
            XCTAssertEqual(SubprocessOutput.git(["-C", path] + args).status, 0, "git \(args)")
        }
        try FileManager.default.createDirectory(at: root.appending(path: "out"), withIntermediateDirectories: true)
        try "a".write(to: root.appending(path: "out/a.txt"), atomically: true, encoding: .utf8)
        try "b".write(to: root.appending(path: "out/b.txt"), atomically: true, encoding: .utf8)

        let queue = JobLandingQueue()
        async let first = queue.run { JobRepository.commit(["out/a.txt"], root: root, message: "a — job output") }
        async let second = queue.run { JobRepository.commit(["out/b.txt"], root: root, message: "b — job output") }
        let results = await [first, second]
        for result in results { XCTAssertNotNil(try result.get()) }

        let log = SubprocessOutput.git(["-C", path, "log", "--name-only", "--format=%s"]).output
        XCTAssertTrue(log.contains("a — job output\n\nout/a.txt"), log)
        XCTAssertTrue(log.contains("b — job output\n\nout/b.txt"), log)
    }
}
