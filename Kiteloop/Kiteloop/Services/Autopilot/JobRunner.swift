import Foundation
import KiteloopCore

/// Runs a project's `flow:job` items: one shell command each, started as a
/// supervised process at the project root instead of handed to an agent.
///
/// A worker's turn cannot hold a pass that takes hours — a background process
/// it starts dies with its run — so a job is started, watched and finished
/// here. A project runs at most one long job and one short job at a time
/// (`JobSlots`), in slots of their own: a job uses no agent, spends no tokens
/// and does not count against the scheduler's runs.
///
/// Every look reads the job files under `.kiteloop/jobs/` afresh, so a
/// relaunched app picks up each job still running by its pid and start time,
/// and one that ended while the app was away by the exit status its wrapper
/// wrote.
/// The backlog as a job runner reads and writes it — what `BacklogViewModel`
/// does, named here so a service does not reach up into a view model.
@MainActor
protocol JobBacklog: AnyObject {
    var backlogFile: BacklogFile? { get }
    func item(withID id: String) -> BacklogItem?
    func loadDetail(for item: BacklogItem) -> BacklogItemDetail?
    func detailURL(for item: BacklogItem) -> URL?
    func updateItemStatus(itemID: String, newStatus: BacklogItemStatus)
    func block(itemID: String, reason: String)
    func markDone(itemID: String, queries: Int?, cost: Double?)
    @discardableResult func appendNote(itemID: String, _ note: String) -> Bool
}

@MainActor
@Observable
final class JobRunner {
    private let projectRoot: URL
    @ObservationIgnored private weak var backlog: (any JobBacklog)?

    /// The project's autonomy, read at each look: a ready job starts on its
    /// own only at `land`; below it, it waits for a person to start it.
    @ObservationIgnored var autonomy: () -> AutopilotAutonomy = { .off }
    /// Whether the project or the fleet is parked — read at each look, and
    /// holds an unattended start the way it holds a run.
    @ObservationIgnored var isHeld: () -> Bool = { false }
    /// The project's `shortJobMaxMinutes`, read whenever a job is classed:
    /// a job whose `timeout:` is at or under it is short. 0 is one slot.
    @ObservationIgnored var shortJobMaxMinutes: () -> Int = { JobSlots.defaultShortJobMaxMinutes }
    /// Called when a job ends, whatever the outcome: the queue may have
    /// changed, and what waited on the job may be ready.
    @ObservationIgnored var onJobFinished: (() -> Void)?

    /// Each job item's latest run, by item id, as last read from disk.
    private(set) var states: [String: JobState] = [:]
    /// Each running job's last log lines, by item id, refreshed at each look.
    private(set) var tails: [String: [String]] = [:]

    @ObservationIgnored private var loop: Task<Void, Never>?
    /// A look or a start is under way; another waits for the next look.
    @ObservationIgnored private var busy = false
    /// The verify and commit of each job that exited 0, by item id — off the
    /// look, so a long verify holds up neither the other job nor a start.
    @ObservationIgnored private var landings: [String: Task<Void, Never>] = [:]
    /// The project's job commits, one at a time.
    @ObservationIgnored private let landingQueue = JobLandingQueue()

    static let lookInterval: Duration = .seconds(15)
    nonisolated static let verifyTimeout: TimeInterval = 30 * 60
    static let tailLines = 20

    init(projectRoot: URL, backlog: any JobBacklog) {
        self.projectRoot = projectRoot
        self.backlog = backlog
        reloadStates()
    }

    /// Looks now and every `lookInterval` until `stopWatching`.
    func startWatching() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.look()
                try? await Task.sleep(for: Self.lookInterval)
            }
        }
    }

    func stopWatching() {
        loop?.cancel()
        loop = nil
    }

    /// The jobs running or verifying now, oldest start first — by item id when
    /// two started in the same second, so the order never depends on how the
    /// states happen to be held.
    var runningJobs: [JobState] {
        states.values.filter { !$0.phase.isFinished }
            .sorted { ($0.startedAt, $0.itemID) < ($1.startedAt, $1.itemID) }
    }

    // MARK: - The look

    /// Finishes each running job that has ended, then — when the project's
    /// autonomy allows and nothing holds it — starts a ready job in each free
    /// slot.
    func look() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        reloadStates()
        reblockFinishedFailures()
        for state in runningJobs where landings[state.itemID] == nil {
            await check(state)
        }
        if autonomy() == .land, !isHeld() {
            await startReady()
        }
    }

    /// Waits until no landing is under way.
    func waitForLandings() async {
        while let landing = landings.values.first {
            await landing.value
        }
    }

    private func reloadStates() {
        states = Dictionary(JobStore.all(projectRoot: projectRoot).map { ($0.itemID, $0) }) { _, last in last }
        tails = Dictionary(uniqueKeysWithValues: runningJobs.map {
            ($0.itemID, JobStore.logTail(files($0.itemID), lines: Self.tailLines))
        })
    }

    /// Starts ready jobs in queue order while a slot is free: a short job may
    /// start past a long one that waits on the long slot.
    private func startReady() async {
        var tried: Set<String> = []
        while let item = jobItems.first(where: { !tried.contains($0.id) && startsOnItsOwn($0) }) {
            tried.insert(item.id)
            _ = await begin(itemID: item.id, by: "autopilot")
        }
    }

    private func startsOnItsOwn(_ item: BacklogItem) -> Bool {
        item.status == .ready && readiness(item).isReady && occupant(for: item) == nil
            && JobSupervision.mayStartOnItsOwn(lastRun: states[item.id], command: backlog?.loadDetail(for: item)?.job?.run)
    }

    /// A job that ended without succeeding leaves its item blocked. One found
    /// `active` again — a write that did not stick, or a relaunch's
    /// reconciliation — is blocked again, so it never reads as runnable.
    private func reblockFinishedFailures() {
        for state in states.values where state.phase.isFinished && state.phase != .succeeded
            && backlog?.item(withID: state.itemID)?.status == .active {
            backlog?.block(itemID: state.itemID, reason: "job \(state.phase.rawValue): \(state.reason ?? "no reason recorded")")
        }
    }

    /// The job items in the order a run would walk them.
    var jobItems: [BacklogItem] {
        BacklogLane.ordered((backlog?.backlogFile?.sections ?? []).flatMap(\.items).filter { $0.flow == .job })
    }

    private func readiness(_ item: BacklogItem) -> DefinitionOfReady.Verdict {
        DefinitionOfReady.evaluate(item: item, detail: backlog?.loadDetail(for: item),
                                   dependencies: backlog?.backlogFile.map { DefinitionOfReady.Dependencies(file: $0) })
    }

    /// The slot a job item would run in, by the `timeout:` its detail file
    /// gives now. The committed one decides at the start.
    func slot(for item: BacklogItem) -> JobSlot {
        JobSlots.slot(timeout: backlog?.loadDetail(for: item)?.job?.timeout, shortJobMaxMinutes: shortJobMaxMinutes())
    }

    /// The running job holding the slot `item` would need, unless it is
    /// `item`'s own.
    func occupant(for item: BacklogItem) -> JobState? {
        occupant(for: slot(for: item)).flatMap { $0.itemID == item.id ? nil : $0 }
    }

    private func occupant(for slot: JobSlot) -> JobState? {
        JobSlots.occupant(for: slot, running: runningJobs, shortJobMaxMinutes: shortJobMaxMinutes())
    }

    /// Why a ready job item has not started, or nil when it is not waiting.
    func waitingReason(for item: BacklogItem) -> String? {
        guard item.flow == .job, item.status == .ready else { return nil }
        let verdict = readiness(item)
        if !verdict.isReady { return verdict.summary }
        if let occupant = occupant(for: item) {
            return JobSlots.busyReason(occupant, shortJobMaxMinutes: shortJobMaxMinutes())
        }
        if autonomy() != .land { return "waiting for a person to start it — the project's autonomy is below land" }
        if isHeld() { return "the project or the fleet is paused" }
        return "starts at the next look"
    }

    // MARK: - Starting

    /// Starts a ready job item now — a person's start, which is the approval a
    /// project below `land` waits for.
    func start(itemID: String, by who: String) async -> Result<JobState, JobRepository.Refusal> {
        guard !busy else { return .failure(.init("a job is being started or checked — try again in a moment")) }
        busy = true
        defer { busy = false }
        reloadStates()
        return await begin(itemID: itemID, by: who)
    }

    private func begin(itemID: String, by who: String) async -> Result<JobState, JobRepository.Refusal> {
        let detail: URL
        switch startable(itemID) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let url): detail = url
        }
        let root = projectRoot
        let prepared = await Task.detached { Self.prepare(detail: detail, root: root) }.value
        switch prepared {
        case .failure(let refusal): return .failure(refusal)
        case .success(let spec):
            if let refusal = await verifyRefusal(itemID: itemID, detail: detail, by: who) { return .failure(refusal) }
            return launch(itemID: itemID, spec: spec, by: who)
        }
    }

    /// The verify the job will be judged by, read before it runs
    /// (`VerifyPreflight`): one that cannot pass is found now, not after the
    /// hours the job takes. An automatic start blocks the item with the
    /// reason, so the next look does not try again; a person's start is
    /// refused with it.
    private func verifyRefusal(itemID: String, detail: URL, by who: String) async -> JobRepository.Refusal? {
        let fallback = backlog?.item(withID: itemID)?.verify
        let root = projectRoot
        let problem = await Task.detached { () -> String? in
            var commands = JobRepository.committedVerify(detail: detail)
            if commands.isEmpty, let fallback, !fallback.isEmpty { commands = [fallback] }
            return VerifyPreflight.problem(commands: commands, root: root)
        }.value
        guard let problem else { return nil }
        let reason = "not started — \(problem)"
        if who == "autopilot" { backlog?.block(itemID: itemID, reason: reason) }
        return .init(reason)
    }

    /// The item's detail file, when the item may start: a ready job item, its
    /// Definition of Ready met. Whether its slot is free is asked of the
    /// committed spec, in `launch`.
    private func startable(_ itemID: String) -> Result<URL, JobRepository.Refusal> {
        guard let item = backlog?.item(withID: itemID) else { return .failure(.init("no item \(itemID)")) }
        guard item.flow == .job else { return .failure(.init("\(itemID) is not a job item (flow:job)")) }
        guard item.status == .ready else {
            return .failure(.init("\(itemID) is \(item.status.rawValue) — only a ready job starts"))
        }
        let verdict = readiness(item)
        guard verdict.isReady else { return .failure(.init("not ready: \(verdict.summary)")) }
        guard let detail = backlog?.detailURL(for: item) else { return .failure(.init("\(itemID) has no detail file")) }
        return .success(detail)
    }

    /// The committed spec, if the volume has the room it asks for.
    nonisolated private static func prepare(detail: URL, root: URL) -> Result<JobSpec, JobRepository.Refusal> {
        JobRepository.committedSpec(detail: detail).flatMap { spec in
            let refusal = JobSupervision.diskRefusal(freeGB: JobProcess.freeGigabytes(at: root),
                                                     minFreeGB: spec.minFreeGB)
            return refusal.map { .failure(.init($0)) } ?? .success(spec)
        }
    }

    private func launch(itemID: String, spec: JobSpec, by who: String) -> Result<JobState, JobRepository.Refusal> {
        let slot = JobSlots.slot(timeout: spec.timeout, shortJobMaxMinutes: shortJobMaxMinutes())
        if let occupant = occupant(for: slot) {
            return .failure(.init(JobSlots.busyReason(occupant, shortJobMaxMinutes: shortJobMaxMinutes())))
        }
        let files = files(itemID)
        let launched: JobProcess.Launched
        do {
            launched = try JobProcess.launch(command: spec.run, directory: projectRoot, files: files)
        } catch {
            return .failure(.init(String(describing: error)))
        }
        let state = JobState(itemID: itemID, command: spec.run, pid: launched.pid,
                             processStartedAt: launched.startedAt, startedAt: Date(),
                             commitPaths: spec.commitPaths, timeout: spec.timeout, slot: slot)
        try? JobStore.save(state, to: files)
        states[itemID] = state
        backlog?.updateItemStatus(itemID: itemID, newStatus: .active)
        backlog?.appendNote(itemID: itemID, JobSupervision.startedNote(command: spec.run, at: state.startedAt)
                            + " — started by \(who), \(slot.rawValue) slot, pid \(launched.pid)")
        return .success(state)
    }

    // MARK: - Watching

    private func check(_ state: JobState) async {
        let files = files(state.itemID)
        let observation = JobSupervision.observe(state, isRunning: JobProcess.isRunning(state),
                                                 recordedExit: JobStore.recordedExit(files),
                                                 timeout: state.timeout, now: Date())
        switch observation {
        case .running:
            keepActive(state.itemID)
        case .exited(0):
            beginLanding(state)
        case .exited(let code):
            end(state, .failed, exitCode: code, reason: "the job exited \(code)")
        case .timedOut:
            await JobProcess.terminate(state)
            let limit = JobSupervision.duration(Int(state.timeout ?? 0))
            end(state, .timedOut, reason: "ran past its timeout of \(limit) and was stopped")
        case .lost:
            end(state, .lost, reason: "lost (app restarted) — its process is gone and no exit was recorded")
        }
    }

    /// A job's item stays `active` while it runs — put back if a relaunch's
    /// reconciliation of items with no agent run behind them moved it.
    private func keepActive(_ itemID: String) {
        guard let item = backlog?.item(withID: itemID), item.status != .active else { return }
        backlog?.updateItemStatus(itemID: itemID, newStatus: .active)
    }

    /// Exit 0: the item's verify, then the commit of its `commit:` paths —
    /// in a task of its own, so the look goes on, and the commit queued
    /// behind any other job's.
    private func beginLanding(_ state: JobState) {
        var verifying = state
        verifying.phase = .verifying
        verifying.exitCode = 0
        try? JobStore.save(verifying, to: files(state.itemID))
        states[state.itemID] = verifying
        let item = backlog?.item(withID: state.itemID)
        let landing = Landing(state: verifying, item: item, detail: item.flatMap { backlog?.detailURL(for: $0) },
                              root: projectRoot, queue: landingQueue)
        landings[state.itemID] = Task { [weak self] in
            let outcome = await Task.detached { await landing.run() }.value
            self?.land(verifying, outcome)
        }
    }

    private func land(_ state: JobState, _ outcome: Result<String?, JobRepository.Refusal>) {
        landings[state.itemID] = nil
        switch outcome {
        case .success(let commit):
            end(state, .succeeded, exitCode: 0, reason: commit.map { "committed \($0)" } ?? "nothing to commit")
        case .failure(let refusal):
            end(state, .failed, exitCode: 0, reason: refusal.description)
        }
    }

    /// The verify and the commit, off the main actor. Two jobs' verifies may
    /// run side by side; their commits go through `queue` one at a time.
    private struct Landing: Sendable {
        let state: JobState
        let item: BacklogItem?
        let detail: URL?
        let root: URL
        let queue: JobLandingQueue

        func run() async -> Result<String?, JobRepository.Refusal> {
            var commands = detail.map { JobRepository.committedVerify(detail: $0) } ?? []
            if commands.isEmpty, let line = item?.verify, !line.isEmpty { commands = [line] }
            if let refusal = JobRepository.verify(commands, root: root, timeout: JobRunner.verifyTimeout) {
                return .failure(refusal)
            }
            let paths = state.commitPaths ?? [], root = root
            let message = "\(state.itemID): \(item?.title ?? state.itemID) — job output"
            return await queue.run { JobRepository.commit(paths, root: root, message: message) }
        }
    }

    // MARK: - Ending

    /// Stops a running job: SIGTERM to its process group, SIGKILL after a
    /// grace period. The item is blocked, saying who stopped it.
    func cancel(itemID: String, by who: String) async -> Result<JobState, JobRepository.Refusal> {
        reloadStates()
        guard let state = states[itemID], state.phase == .running, landings[itemID] == nil else {
            return .failure(.init("\(itemID) has no running job"))
        }
        await JobProcess.terminate(state)
        return .success(end(state, .cancelled, reason: "cancelled by \(who)"))
    }

    @discardableResult
    private func end(_ state: JobState, _ phase: JobState.Phase, exitCode: Int32? = nil, reason: String) -> JobState {
        var ended = state
        ended.phase = phase
        ended.endedAt = Date()
        ended.exitCode = exitCode ?? state.exitCode
        ended.reason = reason
        let files = files(state.itemID)
        try? JobStore.save(ended, to: files)
        states[state.itemID] = ended
        tails[state.itemID] = nil
        let tail = JobStore.logTail(files, lines: 10)
        backlog?.appendNote(itemID: state.itemID, JobSupervision.endedNote(ended, logTail: tail, now: ended.endedAt ?? Date()))
        if phase == .succeeded {
            backlog?.markDone(itemID: state.itemID, queries: nil, cost: nil)
        } else {
            backlog?.block(itemID: state.itemID, reason: "job \(phase.rawValue): \(reason)")
        }
        onJobFinished?()
        return ended
    }

    func files(_ itemID: String) -> JobFiles { JobFiles(projectRoot: projectRoot, itemID: itemID) }
}
