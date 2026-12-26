import XCTest
import KiteloopCore
@testable import Kiteloop

/// What the Health tab's memory gauge says, and the one case it used to get
/// wrong: a reading the kernel refused is not a process using no memory.
final class HealthMonitorTests: XCTestCase {

    private func snapshot(memoryMB: Double? = nil, mainThreadLatencyMs: Double = 0) -> HealthMonitor.Snapshot {
        HealthMonitor.Snapshot(
            processMemoryMB: memoryMB, activeSubprocessCount: 0, mainThreadLatencyMs: mainThreadLatencyMs,
            hitches: [], agentWorking: 0, agentIdle: 0, agentCrashed: 0
        )
    }

    // MARK: - No reading

    func testNoReadingRendersAsDashAndIsNotHealthy() {
        let gauge = snapshot(memoryMB: nil).memoryGauge
        XCTAssertEqual(gauge.text, "—")
        XCTAssertEqual(gauge.level, .unknown)
        XCTAssertNotEqual(gauge.level, .healthy)
    }

    func testZeroIsStillARealReadingAndNotTheUnknownOne() {
        let gauge = snapshot(memoryMB: 0).memoryGauge
        XCTAssertEqual(gauge.text, "0 MB")
        XCTAssertEqual(gauge.level, .healthy)
    }

    // MARK: - A reading

    func testReadingBelowThresholdIsHealthy() {
        let gauge = snapshot(memoryMB: 412.4).memoryGauge
        XCTAssertEqual(gauge.text, "412 MB")
        XCTAssertEqual(gauge.level, .healthy)
    }

    func testThresholdItselfIsStillHealthy() {
        let gauge = snapshot(memoryMB: HealthMonitor.Snapshot.memoryHighThresholdMB).memoryGauge
        XCTAssertEqual(gauge.text, "500 MB")
        XCTAssertEqual(gauge.level, .healthy)
    }

    func testReadingAboveThresholdIsNotHealthy() {
        let gauge = snapshot(memoryMB: 812.9).memoryGauge
        XCTAssertEqual(gauge.text, "813 MB")
        XCTAssertEqual(gauge.level, .high)
    }

    // MARK: - latencyGauge
    //
    // The Main Thread card must agree with what `/health` reports for the same
    // figure -- both compare at-or-above `hitchThresholdMs`, unlike the memory
    // gauge's strictly-above check.

    func testLatencyBelowThresholdIsHealthy() {
        let gauge = snapshot(mainThreadLatencyMs: HealthMonitor.hitchThresholdMs - 0.1).latencyGauge
        XCTAssertEqual(gauge.level, .healthy)
    }

    func testLatencyAtThresholdIsDegraded() {
        let gauge = snapshot(mainThreadLatencyMs: HealthMonitor.hitchThresholdMs).latencyGauge
        XCTAssertEqual(gauge.level, .degraded)
    }

    func testLatencyGaugeTextRendersWholeMilliseconds() {
        let gauge = snapshot(mainThreadLatencyMs: 42.6).latencyGauge
        XCTAssertEqual(gauge.text, "43 ms")
    }

    // MARK: - The reading itself

    /// The kernel answers for this process, so the nil branch cannot be driven
    /// here; what is assertable is that a successful call reports a real figure
    /// rather than the zero the old signature could not tell it apart from.
    func testProcessMemoryReportsAFigureForThisProcess() {
        let mb = HealthMonitor.processMemoryMB()
        XCTAssertNotNil(mb)
        XCTAssertGreaterThan(mb ?? 0, 0)
    }

    // MARK: - What filled a hitch

    func testAHitchLineNamesTheWorkThatFilledIt() {
        let hitch = HealthMonitor.Hitch(id: 1, timestamp: Date(), durationMs: 744, work: [
            .init(label: "markdown render", milliseconds: 520, count: 3, largestSize: 182_000)
        ])
        XCTAssertEqual(HealthMonitor.hitchLine(hitch),
                       "Main thread hitch: 744ms — markdown render 520ms ×3 (182 KB); 224ms elsewhere")
    }

    func testAHitchNoMeasuredSiteCoversSaysSo() {
        let hitch = HealthMonitor.Hitch(id: 1, timestamp: Date(), durationMs: 6786)
        XCTAssertEqual(HealthMonitor.hitchLine(hitch), "Main thread hitch: 6786ms — unattributed")
    }

    /// The monitor's own path: a probe that came back late is kept as a hitch
    /// with the work drained beside it, and one that came back in time is not.
    func testALateProbeIsKeptAsAHitchWithItsWorkAndAPromptOneIsNot() {
        let monitor = HealthMonitor.shared
        let before = monitor.snapshot().hitches.last?.id

        monitor.recordLatency(HealthMonitor.hitchThresholdMs - 1,
                              work: [.init(label: "chat rows", milliseconds: 90, count: 1)])
        XCTAssertEqual(monitor.snapshot().hitches.last?.id, before, "under the threshold is not a hitch")

        monitor.recordLatency(321, work: [.init(label: "text layout", milliseconds: 300, count: 2, largestSize: 21_000)])
        let hitch = monitor.snapshot().hitches.last
        XCTAssertNotEqual(hitch?.id, before)
        XCTAssertEqual(hitch?.durationMs, 321)
        XCTAssertEqual(hitch?.cause, "text layout 300ms ×2 (21 KB); 21ms elsewhere")
        monitor.recordLatency(0)
    }

    func testARuntimeWithNoSessionHasNoProcessToMeasure() {
        let runtime = ClaudeCodeCLIRuntime()
        XCTAssertEqual(runtime.activeProcessIDs, [])
        XCTAssertFalse(ClaudeCodeCLIRuntime.globalActiveProcessIDs.contains(getpid()))
    }

    // MARK: - Agent processes

    private let usage = ProcessUsage.Reading(footprintBytes: 512 * 1024 * 1024, cpuSeconds: 13)

    func testNoAgentProcessesIsNoReading() {
        XCTAssertNil(HealthMonitor.agentProcesses(count: 0, usage: .zero, since: nil, now: .now()))
    }

    func testTheFirstReadingHasMemoryAndNoProcessorFigureYet() {
        let reading = HealthMonitor.agentProcesses(count: 4, usage: usage, since: nil, now: .now())
        XCTAssertEqual(reading, HealthMonitor.AgentProcesses(count: 4, memoryMB: 512, cores: 0))
    }

    func testALaterReadingMeasuresProcessorsFromTheOneBefore() {
        let then = DispatchTime.now()
        let now = DispatchTime(uptimeNanoseconds: then.uptimeNanoseconds + 2_000_000_000)
        let earlier = ProcessUsage.Reading(footprintBytes: 0, cpuSeconds: 10)
        let reading = HealthMonitor.agentProcesses(count: 4, usage: usage, since: (earlier, then), now: now)
        XCTAssertEqual(reading?.cores ?? 0, 1.5, accuracy: 0.0001)
        XCTAssertEqual(reading?.text, "512 MB · 1.5 cores")
    }

    // MARK: - The sample line

    func testASampleLineCarriesEveryGauge() {
        var sample = snapshot(memoryMB: 312.4, mainThreadLatencyMs: 4.2)
        sample.agentProcesses = HealthMonitor.AgentProcesses(count: 3, memoryMB: 993.3, cores: 0.42)
        XCTAssertEqual(HealthMonitor.sampleLine(sample),
                       "Sample: app 312 MB, 3 agent processes 993 MB 0.4 cores, main thread 4 ms, 0 working")
    }

    func testASampleLineWithNoAgentsAndNoMemoryReadingSaysSo() {
        XCTAssertEqual(HealthMonitor.sampleLine(snapshot()),
                       "Sample: app —, no agent processes, main thread 0 ms, 0 working")
        var one = snapshot(memoryMB: 100)
        one.agentProcesses = HealthMonitor.AgentProcesses(count: 1, memoryMB: 80, cores: 0)
        XCTAssertTrue(HealthMonitor.sampleLine(one).contains("1 agent process 80 MB"))
    }

    // MARK: - ProbeScheduler
    //
    // A stall of the main thread spans several one-second timer ticks before
    // the probe dispatched at its start gets to run. `ProbeScheduler` is the
    // pure decision of which ticks dispatch a probe at all: exactly the first
    // one of a stall, none of the ones queued up behind it. That is what
    // turns one long stall into one hitch instead of one per tick it lasted.

    func testFirstTickDispatchesAProbe() {
        var scheduler = HealthMonitor.ProbeScheduler()
        XCTAssertTrue(scheduler.shouldDispatch())
        XCTAssertTrue(scheduler.outstanding)
    }

    func testTicksDuringAStallDispatchNothingWhileAProbeIsOutstanding() {
        var scheduler = HealthMonitor.ProbeScheduler()
        XCTAssertTrue(scheduler.shouldDispatch())

        // A 3.7s stall spans four ticks; only the first should have
        // dispatched a probe.
        XCTAssertFalse(scheduler.shouldDispatch())
        XCTAssertFalse(scheduler.shouldDispatch())
        XCTAssertFalse(scheduler.shouldDispatch())
    }

    func testATickAfterTheProbeReturnsDispatchesAnother() {
        var scheduler = HealthMonitor.ProbeScheduler()
        XCTAssertTrue(scheduler.shouldDispatch())

        scheduler.probeCompleted()
        XCTAssertFalse(scheduler.outstanding)

        // A second, independent stall gets its own probe -- and so its own
        // hitch -- rather than being folded into the first.
        XCTAssertTrue(scheduler.shouldDispatch())
    }

    // MARK: - ProbeScheduler: in-flight elapsed time
    //
    // While the main thread is wedged, the probe dispatched at the start of
    // the stall never completes -- so `outstandingElapsedMs` is what lets a
    // snapshot taken mid-stall see it, instead of only ever hearing about a
    // stall after the main thread has already recovered.

    func testNeverDispatchedReportsNothingPending() {
        let scheduler = HealthMonitor.ProbeScheduler()
        XCTAssertNil(scheduler.outstandingElapsedMs())
    }

    func testOutstandingProbeReportsAtLeastTheElapsedInterval() {
        var scheduler = HealthMonitor.ProbeScheduler()
        let dispatched = DispatchTime.now()
        XCTAssertTrue(scheduler.shouldDispatch(now: dispatched))

        let asked = dispatched + .milliseconds(250)
        let elapsed = scheduler.outstandingElapsedMs(now: asked)

        XCTAssertNotNil(elapsed)
        XCTAssertGreaterThanOrEqual(elapsed ?? 0, 250)
    }

    func testCompletedProbeReportsNothingPending() {
        var scheduler = HealthMonitor.ProbeScheduler()
        XCTAssertTrue(scheduler.shouldDispatch())
        scheduler.probeCompleted()

        XCTAssertNil(scheduler.outstandingElapsedMs())
    }

    // MARK: - reportedLatencyMs
    //
    // What a snapshot combines the last completed probe's figure with: an
    // outstanding probe waiting longer than that, so a stall reads as
    // degraded while it is happening rather than only once it ends.

    func testReportedLatencyDuringAnOutstandingStallIsAtLeastTheThreshold() {
        var scheduler = HealthMonitor.ProbeScheduler()
        let dispatched = DispatchTime.now()
        XCTAssertTrue(scheduler.shouldDispatch(now: dispatched))

        let asked = dispatched + .milliseconds(Int(HealthMonitor.hitchThresholdMs) + 50)
        let reported = HealthMonitor.reportedLatencyMs(latest: 3, scheduler: scheduler, now: asked)

        XCTAssertGreaterThanOrEqual(reported, HealthMonitor.hitchThresholdMs)
    }

    func testReportedLatencyIgnoresAShortOutstandingWaitBelowTheLatestFigure() {
        var scheduler = HealthMonitor.ProbeScheduler()
        let dispatched = DispatchTime.now()
        XCTAssertTrue(scheduler.shouldDispatch(now: dispatched))

        let asked = dispatched + .milliseconds(5)
        let reported = HealthMonitor.reportedLatencyMs(latest: 42, scheduler: scheduler, now: asked)

        XCTAssertEqual(reported, 42)
    }

    func testReportedLatencyAfterCompletionIsTheCompletedFigureAgain() {
        var scheduler = HealthMonitor.ProbeScheduler()
        let dispatched = DispatchTime.now()
        XCTAssertTrue(scheduler.shouldDispatch(now: dispatched))
        scheduler.probeCompleted()

        // Asked long after the probe that was outstanding would have crossed
        // the threshold -- the stale reading must not resurface.
        let asked = dispatched + .milliseconds(Int(HealthMonitor.hitchThresholdMs) + 500)
        let reported = HealthMonitor.reportedLatencyMs(latest: 6.4, scheduler: scheduler, now: asked)

        XCTAssertEqual(reported, 6.4)
    }

    // MARK: - System diagnostics

    func testADiagnosticPayloadIsKeptUnderItsArrivalTime() throws {
        let directory = try makeTemporaryDirectory()
        let arrived = Date(timeIntervalSince1970: 1_797_817_516)
        let payload = Data(#"{"hangDiagnostics":[]}"#.utf8)

        let url = try XCTUnwrap(SystemDiagnostics.keep(payload, receivedAt: arrived, in: directory))

        XCTAssertEqual(url.lastPathComponent, "metrickit-20261221-014516.json")
        XCTAssertEqual(try Data(contentsOf: url), payload)
    }

    func testTwoPayloadsInOneSecondAreBothKept() throws {
        let directory = try makeTemporaryDirectory()
        let arrived = Date(timeIntervalSince1970: 1_797_817_516)

        let first = try XCTUnwrap(SystemDiagnostics.keep(Data("one".utf8), receivedAt: arrived, in: directory))
        let second = try XCTUnwrap(SystemDiagnostics.keep(Data("two".utf8), receivedAt: arrived, in: directory))

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: first), Data("one".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("two".utf8))
    }

    func testAPayloadIsKeptInADirectoryThatDidNotExist() throws {
        let directory = try makeTemporaryDirectory().appending(path: "diagnostics")
        XCTAssertNotNil(SystemDiagnostics.keep(Data("x".utf8), receivedAt: Date(), in: directory))
    }

    func testAPayloadThatCannotBeWrittenIsNotClaimedKept() throws {
        let file = try makeTemporaryDirectory().appending(path: "not-a-directory")
        try Data().write(to: file)
        XCTAssertNil(SystemDiagnostics.keep(Data("x".utf8), receivedAt: Date(), in: file))
    }

    func testAReceiptLineCountsEachKind() {
        XCTAssertEqual(SystemDiagnostics.receiptLine(hangs: 2, cpuExceptions: 0, crashes: 1, keptAt: "metrickit-1.json"),
                       "System diagnostics received: 2 hangs, 0 CPU exceptions, 1 crash — kept as metrickit-1.json")
        XCTAssertEqual(SystemDiagnostics.receiptLine(hangs: 1, cpuExceptions: 1, crashes: 0, keptAt: nil),
                       "System diagnostics received: 1 hang, 1 CPU exception, 0 crashes — could not be kept")
    }
}
