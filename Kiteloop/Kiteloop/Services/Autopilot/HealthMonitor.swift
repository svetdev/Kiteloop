import Foundation
import KiteloopCore
import MetricKit

final class HealthMonitor: @unchecked Sendable {
    static let shared = HealthMonitor()

    struct Hitch: Identifiable {
        let id: UInt64
        let timestamp: Date
        let durationMs: Double
        /// The measured main-thread work that ran while the probe waited, the
        /// costliest first; empty when none of the measured sites ran.
        var work: [MainThreadWork.Share] = []

        /// What filled the stall, as the log line and the Health tab say it.
        var cause: String { MainThreadWork.summary(of: work, hitchMilliseconds: durationMs) }
    }

    /// What the agents' processes cost together: every `claude` this app
    /// started and everything those started in turn.
    struct AgentProcesses: Equatable {
        let count: Int
        let memoryMB: Double
        /// Processors kept busy since the reading before this one.
        let cores: Double

        var text: String { String(format: "%.0f MB · %.1f cores", memoryMB, cores) }
    }

    struct Snapshot {
        /// `nil` when the kernel refused the reading — which is not the same as
        /// a process using no memory at all.
        let processMemoryMB: Double?
        let activeSubprocessCount: Int
        let mainThreadLatencyMs: Double
        let hitches: [Hitch]
        let agentWorking: Int
        let agentIdle: Int
        let agentCrashed: Int
        /// Nil until the first reading, and when the app has started no agent.
        var agentProcesses: AgentProcesses?

        /// What the Health tab's memory gauge shows, and whether it reads as
        /// healthy. A reading nobody could take stays unknown rather than
        /// showing `0 MB` in green, the healthiest figure the gauge has.
        struct MemoryGauge: Equatable {
            enum Level { case healthy, high, unknown }

            let text: String
            let level: Level
        }

        var memoryGauge: MemoryGauge {
            guard let mb = processMemoryMB else {
                return MemoryGauge(text: "—", level: .unknown)
            }
            return MemoryGauge(text: String(format: "%.0f MB", mb),
                               level: mb > Self.memoryHighThresholdMB ? .high : .healthy)
        }

        static let memoryHighThresholdMB: Double = 500

        /// What the Health tab's Main Thread gauge shows, and whether it reads
        /// as healthy. The level is at-or-above `HealthMonitor.hitchThresholdMs`
        /// — the same comparison `/health` uses — so the two never disagree at
        /// the boundary the way a strictly-above check would.
        struct LatencyGauge: Equatable {
            enum Level { case healthy, degraded }

            let text: String
            let level: Level
        }

        var latencyGauge: LatencyGauge {
            LatencyGauge(text: String(format: "%.0f ms", mainThreadLatencyMs),
                         level: mainThreadLatencyMs >= HealthMonitor.hitchThresholdMs ? .degraded : .healthy)
        }
    }

    /// Whether a timer tick should dispatch a new latency probe: `false`
    /// while an earlier probe is still waiting on the main thread, so a
    /// stall spanning several ticks queues one probe — and yields one
    /// hitch, at its full length — instead of one per tick it lasted.
    struct ProbeScheduler {
        private(set) var outstanding = false
        private var dispatchedAt: DispatchTime?

        mutating func shouldDispatch(now: DispatchTime = .now()) -> Bool {
            guard !outstanding else { return false }
            outstanding = true
            dispatchedAt = now
            return true
        }

        mutating func probeCompleted() {
            outstanding = false
            dispatchedAt = nil
        }

        /// How long the outstanding probe has been waiting, as of `now` — `nil`
        /// once it has completed, or if none was ever dispatched.
        func outstandingElapsedMs(now: DispatchTime = .now()) -> Double? {
            guard let dispatchedAt else { return nil }
            return Double(now.uptimeNanoseconds - dispatchedAt.uptimeNanoseconds) / 1_000_000
        }
    }

    private let lock = NSLock()
    private var _latestLatencyMs: Double = 0
    private var _hitches: [Hitch] = []
    private var _nextHitchID: UInt64 = 0
    private let hitchCapacity = 100
    /// A static, not a private instance constant: `/health` reads this to decide
    /// `degraded` from the same snapshot this monitor takes, so the endpoint and
    /// the monitor cannot come to disagree about what a hitch is.
    static let hitchThresholdMs: Double = 200

    private var timer: DispatchSourceTimer?
    private var subprocessCountProvider: (() -> Int)?
    private var orchestratorProvider: (@MainActor () -> Orchestrator?)?
    private var _cachedAgentWorking = 0
    private var _cachedAgentIdle = 0
    private var _cachedAgentCrashed = 0
    private var probeScheduler = ProbeScheduler()
    private var agentRootPIDs: (() -> [pid_t])?
    private var _agentProcesses: AgentProcesses?
    private var lastAgentReading: (usage: ProcessUsage.Reading, at: DispatchTime)?
    private var ticksSinceSample = 0
    /// A sample line goes to the log once in this many one-second ticks: often
    /// enough to see memory climb over a sitting, rare enough to leave the log
    /// to everything else.
    static let ticksPerSample = 60

    private init() {}

    func start(
        subprocessCountProvider: @escaping () -> Int,
        agentRootPIDs: @escaping () -> [pid_t] = { [] },
        orchestratorProvider: @escaping @MainActor () -> Orchestrator?
    ) {
        lock.lock()
        self.subprocessCountProvider = subprocessCountProvider
        self.agentRootPIDs = agentRootPIDs
        self.orchestratorProvider = orchestratorProvider
        lock.unlock()

        let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        source.schedule(deadline: .now() + 1, repeating: 1.0)
        source.setEventHandler { [weak self] in
            self?.tick()
        }
        source.resume()
        lock.lock()
        self.timer = source
        lock.unlock()
    }

    func snapshot() -> Snapshot {
        lock.lock()
        let latency = Self.reportedLatencyMs(latest: _latestLatencyMs, scheduler: probeScheduler)
        let hitches = _hitches
        let working = _cachedAgentWorking
        let idle = _cachedAgentIdle
        let crashed = _cachedAgentCrashed
        let countProvider = subprocessCountProvider
        let agentProcesses = _agentProcesses
        lock.unlock()

        return Snapshot(
            processMemoryMB: Self.processMemoryMB(),
            activeSubprocessCount: countProvider?() ?? 0,
            mainThreadLatencyMs: latency,
            hitches: hitches,
            agentWorking: working,
            agentIdle: idle,
            agentCrashed: crashed,
            agentProcesses: agentProcesses
        )
    }

    /// The latency a snapshot should report: the last probe that actually
    /// completed, or — while one is still outstanding longer than that —
    /// how long it has been waiting. An outstanding reading never survives
    /// the probe that produced it: `probeCompleted()` clears it, so once the
    /// probe returns this falls back to `latest` again.
    static func reportedLatencyMs(latest: Double, scheduler: ProbeScheduler, now: DispatchTime = .now()) -> Double {
        max(latest, scheduler.outstandingElapsedMs(now: now) ?? 0)
    }

    private func tick() {
        let sent = DispatchTime.now()
        let shouldDispatch = lock.withLock { probeScheduler.shouldDispatch(now: sent) }
        if shouldDispatch {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1_000_000
                self.lock.withLock { self.probeScheduler.probeCompleted() }
                // Drained on every probe, hitch or not, so the work a hitch
                // is reported with is the work of its own window.
                self.recordLatency(elapsed, work: MainThreadWork.shared.drain())
            }
        }
        readAgentProcesses(now: sent)
        logSampleWhenDue()

        lock.lock()
        let provider = orchestratorProvider
        lock.unlock()

        if let provider {
            Task { @MainActor in
                guard let orchestrator = provider() else { return }
                let agents = orchestrator.agents
                let working = agents.filter { $0.state == .working }.count
                let crashed = agents.filter { $0.state == .crashed }.count
                let idle = agents.count - working - crashed

                self.lock.withLock {
                    self._cachedAgentWorking = working
                    self._cachedAgentIdle = idle
                    self._cachedAgentCrashed = crashed
                }
            }
        }
    }

    func recordLatency(_ ms: Double, work: [MainThreadWork.Share] = []) {
        lock.lock()
        _latestLatencyMs = ms
        guard ms >= Self.hitchThresholdMs else { return lock.unlock() }
        _nextHitchID &+= 1
        let hitch = Hitch(id: _nextHitchID, timestamp: Date(), durationMs: ms, work: work)
        _hitches.append(hitch)
        if _hitches.count > hitchCapacity {
            _hitches.removeFirst(_hitches.count - hitchCapacity)
        }
        lock.unlock()
        kiteloopLog(Self.hitchLine(hitch), category: "health", level: .error)
    }

    /// `Main thread hitch: 744ms — markdown render 520ms ×3 (182 KB); 224ms elsewhere`.
    static func hitchLine(_ hitch: Hitch) -> String {
        "Main thread hitch: \(Int(hitch.durationMs))ms — \(hitch.cause)"
    }

    /// What the agents' process trees cost as of this tick. Off the main
    /// thread — the timer's queue — since it is a system call per process.
    private func readAgentProcesses(now: DispatchTime) {
        let roots = lock.withLock { agentRootPIDs }?() ?? []
        let pids = ProcessUsage.processes(inTrees: roots)
        let usage = pids.compactMap(ProcessUsage.reading(of:)).reduce(.zero, +)
        lock.withLock {
            _agentProcesses = Self.agentProcesses(count: pids.count, usage: usage, since: lastAgentReading, now: now)
            lastAgentReading = (usage, now)
        }
    }

    /// The reading the snapshot carries: nil with no agent process running,
    /// and no processor figure until there is an earlier reading to measure from.
    static func agentProcesses(
        count: Int, usage: ProcessUsage.Reading,
        since earlier: (usage: ProcessUsage.Reading, at: DispatchTime)?, now: DispatchTime
    ) -> AgentProcesses? {
        guard count > 0 else { return nil }
        let cores = earlier.map {
            ProcessUsage.coresUsed(from: $0.usage, to: usage,
                                   wallSeconds: Double(now.uptimeNanoseconds - $0.at.uptimeNanoseconds) / 1_000_000_000)
        } ?? 0
        return AgentProcesses(count: count, memoryMB: usage.footprintMB, cores: cores)
    }

    private func logSampleWhenDue() {
        let due = lock.withLock {
            ticksSinceSample += 1
            guard ticksSinceSample >= Self.ticksPerSample else { return false }
            ticksSinceSample = 0
            return true
        }
        if due { kiteloopLog(Self.sampleLine(snapshot()), category: "health") }
    }

    /// One reading of everything the monitor watches, as a log line — the
    /// history the live gauges do not keep, in the log that is already
    /// rotated and pruned: `Sample: app 312 MB, 3 agent processes 993 MB
    /// 0.4 cores, main thread 4 ms, 2 working`.
    static func sampleLine(_ snapshot: Snapshot) -> String {
        let agents = snapshot.agentProcesses.map {
            "\($0.count) agent process\($0.count == 1 ? "" : "es") "
                + String(format: "%.0f MB %.1f cores", $0.memoryMB, $0.cores)
        } ?? "no agent processes"
        return "Sample: app \(snapshot.memoryGauge.text), \(agents), "
            + "main thread \(snapshot.latencyGauge.text), \(snapshot.agentWorking) working"
    }

    /// This process's memory footprint — the figure Activity Monitor shows —
    /// or `nil` when the kernel refused to answer.
    static func processMemoryMB() -> Double? {
        ProcessUsage.own()?.footprintMB
    }
}

/// Keeps what macOS itself records about this app's hangs, processor overuse
/// and crashes.
///
/// The monitor above times a stall and names the measured work inside it; it
/// cannot say where an unmeasured one was. MetricKit can: a hang diagnostic
/// carries the main thread's call stack. Each payload the system delivers is
/// written as it came, JSON, beside the hang samples under
/// `~/.kiteloop/diagnostics`, and a line in the log says it arrived.
final class SystemDiagnostics: NSObject, MXMetricManagerSubscriber, Sendable {
    static let shared = SystemDiagnostics()

    static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".kiteloop/diagnostics")
    }

    private let directory: URL

    init(directory: URL = SystemDiagnostics.defaultDirectory) {
        self.directory = directory
    }

    func start() {
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let kept = Self.keep(payload.jsonRepresentation(), receivedAt: Date(), in: directory)
            kiteloopLog(Self.receiptLine(hangs: payload.hangDiagnostics?.count ?? 0,
                                         cpuExceptions: payload.cpuExceptionDiagnostics?.count ?? 0,
                                         crashes: payload.crashDiagnostics?.count ?? 0,
                                         keptAt: kept?.lastPathComponent),
                        category: "health", level: .error)
        }
    }

    /// Writes one payload as `metrickit-YYYYMMDD-HHMMSS.json` (UTC) in
    /// `directory`, made if it is not there; a second payload in the same
    /// second gets `-2`, and so on. Nil when it could not be written.
    static func keep(_ payload: Data, receivedAt: Date, in directory: URL) -> URL? {
        let files = FileManager.default
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        let stem = "metrickit-" + stamp(receivedAt)
        var url = directory.appending(path: stem + ".json")
        var copy = 2
        while files.fileExists(atPath: url.path(percentEncoded: false)) {
            url = directory.appending(path: "\(stem)-\(copy).json")
            copy += 1
        }
        do {
            try payload.write(to: url, options: .withoutOverwriting)
            return url
        } catch {
            return nil
        }
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    static func receiptLine(hangs: Int, cpuExceptions: Int, crashes: Int, keptAt: String?) -> String {
        func counted(_ count: Int, _ one: String, _ many: String) -> String { "\(count) \(count == 1 ? one : many)" }
        let kinds = [counted(hangs, "hang", "hangs"),
                     counted(cpuExceptions, "CPU exception", "CPU exceptions"),
                     counted(crashes, "crash", "crashes")].joined(separator: ", ")
        return "System diagnostics received: \(kinds) — " + (keptAt.map { "kept as \($0)" } ?? "could not be kept")
    }
}
