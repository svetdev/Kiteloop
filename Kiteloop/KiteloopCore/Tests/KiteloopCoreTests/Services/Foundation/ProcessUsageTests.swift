import XCTest
@testable import KiteloopFoundation

/// `ProcessUsage` is the health monitor's reading of what the app and its
/// agents cost: footprint and processor time, over a whole process tree.
final class ProcessUsageTests: XCTestCase {

    private func startSleeper() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        addTeardownBlock {
            process.terminate()
            process.waitUntilExit()
        }
        return process
    }

    func testThisProcessHasAFootprintAndHasUsedTheProcessor() throws {
        let reading = try XCTUnwrap(ProcessUsage.own())
        XCTAssertGreaterThan(reading.footprintBytes, 1024 * 1024, "a test process holds more than a megabyte")
        XCTAssertGreaterThan(reading.cpuSeconds, 0)
        XCTAssertLessThan(reading.cpuSeconds, 3_600, "a wrong tick conversion reads as hours")
        XCTAssertEqual(reading.footprintMB, Double(reading.footprintBytes) / 1_048_576, accuracy: 0.001)
    }

    func testAPidNothingRunsUnderHasNoReading() {
        XCTAssertNil(ProcessUsage.reading(of: 0x3FFF_FFFF))
        XCTAssertEqual(ProcessUsage.childPIDs(of: 0x3FFF_FFFF), [])
    }

    func testAStartedProcessIsAChildAndInTheTree() throws {
        let child = try startSleeper()

        XCTAssertTrue(ProcessUsage.childPIDs(of: getpid()).contains(child.processIdentifier))
        let tree = ProcessUsage.tree(of: getpid())
        XCTAssertEqual(tree.first, getpid(), "the tree starts at its root")
        XCTAssertTrue(tree.contains(child.processIdentifier))
        XCTAssertEqual(Set(tree).count, tree.count, "no pid is listed twice")
    }

    func testATreesTotalCountsTheRootAndWhatItStarted() throws {
        let child = try startSleeper()
        let own = try XCTUnwrap(ProcessUsage.own())
        let childReading = try XCTUnwrap(ProcessUsage.reading(of: child.processIdentifier))

        let total = ProcessUsage.total(ofTrees: [getpid()])
        // this process's own footprint moves between the two readings; the child's is what must be in the sum
        XCTAssertGreaterThanOrEqual(total.footprintBytes, childReading.footprintBytes + own.footprintBytes / 2)
        XCTAssertGreaterThan(childReading.footprintBytes, 0)
    }

    func testARootNamedTwiceIsCountedOnce() throws {
        let child = try startSleeper()
        let pid = child.processIdentifier
        XCTAssertEqual(ProcessUsage.processes(inTrees: [pid, pid]), [pid])
        // a root that is also another root's descendant is not counted again either
        let both = ProcessUsage.processes(inTrees: [getpid(), pid])
        XCTAssertEqual(both.filter { $0 == pid }.count, 1)
    }

    func testNoRootsCostNothing() {
        XCTAssertEqual(ProcessUsage.total(ofTrees: []), .zero)
    }

    func testReadingsAdd() {
        let sum = ProcessUsage.Reading(footprintBytes: 10, cpuSeconds: 1.5)
            + ProcessUsage.Reading(footprintBytes: 32, cpuSeconds: 0.5)
        XCTAssertEqual(sum, ProcessUsage.Reading(footprintBytes: 42, cpuSeconds: 2))
    }

    func testCoresUsedIsProcessorTimeOverWallTime() {
        let earlier = ProcessUsage.Reading(footprintBytes: 0, cpuSeconds: 10)
        let later = ProcessUsage.Reading(footprintBytes: 0, cpuSeconds: 13)
        XCTAssertEqual(ProcessUsage.coresUsed(from: earlier, to: later, wallSeconds: 2), 1.5)
    }

    func testCoresUsedIsZeroWhenTheTreeShrankOrNoTimePassed() {
        let earlier = ProcessUsage.Reading(footprintBytes: 0, cpuSeconds: 10)
        let later = ProcessUsage.Reading(footprintBytes: 0, cpuSeconds: 13)
        XCTAssertEqual(ProcessUsage.coresUsed(from: later, to: earlier, wallSeconds: 2), 0)
        XCTAssertEqual(ProcessUsage.coresUsed(from: earlier, to: earlier, wallSeconds: 2), 0)
        XCTAssertEqual(ProcessUsage.coresUsed(from: earlier, to: later, wallSeconds: 0), 0)
    }

    func testMachTicksConvertByTheTimebase() {
        let appleSilicon = mach_timebase_info_data_t(numer: 125, denom: 3)
        XCTAssertEqual(ProcessUsage.seconds(fromMachTicks: 24_000_000, timebase: appleSilicon), 1.0, accuracy: 1e-9)
        let intel = mach_timebase_info_data_t(numer: 1, denom: 1)
        XCTAssertEqual(ProcessUsage.seconds(fromMachTicks: 2_500_000_000, timebase: intel), 2.5, accuracy: 1e-9)
        XCTAssertEqual(ProcessUsage.seconds(fromMachTicks: 5, timebase: .init(numer: 1, denom: 0)), 0)
    }
}
