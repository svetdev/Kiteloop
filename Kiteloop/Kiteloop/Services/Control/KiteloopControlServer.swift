import Foundation
import KiteloopCore
import os.log

let controlLog = Logger(subsystem: "ai.kasatkin.kiteloop", category: "control-server")

/// The local control API: a loopback HTTP server that lets an external tool — a
/// Claude Code session, a script — start a backlog item, poll its progress, and
/// read the result. Off by default; guarded by a bearer token on 127.0.0.1.
///
/// v1 requires the target project to already be open in the app (its agents up),
/// and runs one item at a time per project. Monitoring is by polling `GET
/// /v1/runs/{id}`; SSE and headless project boot are later increments.
@MainActor
@Observable
final class KiteloopControlServer {

    struct RunInfo {
        let runId: String        // == workflow executionID, unless `startedHere` is false
        let projectID: String
        let itemId: String
        let title: String
        let startedAt: Date
        /// The cost readout last seen while this run was the one in flight —
        /// refreshed on every request that reaches a handler (see
        /// `snapshotLiveCosts()`), and left alone once the run is over.
        ///
        /// Kept because the governor's in-flight figures are cleared the moment
        /// the item ends: the ceiling the run was actually measured against is
        /// gone by the time its result is read, and re-deriving it would ask the
        /// prediction chain a question this very run has since changed the answer
        /// to (its own cost is now the chain's first rung).
        var cost: CostGovernor.Readout?
        /// The workflow execution this run turned out to be, when the run id is
        /// not it. A run this server started *is* its execution id; an autonomous
        /// one is recorded before a workflow exists, so its execution is filled in
        /// by `closeRun` and this is what its charge is addressed by.
        var executionID: String?
        /// Whether this run is addressed by the execution driving it, and so
        /// whether anything here can say how the run is going. True for a run this
        /// server started, and for one adopted from the Autopilot tab: both are
        /// keyed by the workflow's own id, and the ending of both is the
        /// autopilot's, read the same way. False for the autonomous scheduler's
        /// runs: it opens them here so they leave the same records, but it awaits
        /// the whole run itself and asks for the run to be closed — and until it
        /// does, nothing here could say how the run is going, because the minted
        /// `auto-…` id is not one the workflow engine knows.
        var startedHere = true

        /// The execution this run is reported as having been, or nil while there
        /// is nothing to report. A run driven under its own execution id *is* that
        /// execution, so the `runId` answers immediately; a scheduler-opened one
        /// only learns its execution at `closeRun`, and one whose start the pickup
        /// gates refused never gets one at all — reporting its minted `auto-…` id
        /// there would name a transcript directory that does not exist.
        var reportedExecutionID: String? { executionID ?? (startedHere ? runId : nil) }
    }

    /// The port the server falls back to when the user has never chosen one, or
    /// when the persisted value is unusable.
    ///
    /// `nonisolated` — like `resolvedPort`, `isValidPort` and `validPortRange`
    /// below it — because a spawned CLI's environment is built off the main
    /// actor (`ClaudeCodeCLIRuntime.provision`), and it needs this to compose
    /// `KITELOOP_CONTROL_URL` for an operator-tools grant.
    nonisolated static let defaultPort: UInt16 = 4517

    /// Ports the app is willing to bind. The floor is 1024 because a sandboxed,
    /// non-root app cannot bind a privileged port — offering one in Settings would
    /// only produce a server that silently fails to start.
    nonisolated static let validPortRange: ClosedRange<Int> = 1024...65535

    nonisolated static func isValidPort(_ port: Int) -> Bool { validPortRange.contains(port) }

    /// Turns a persisted `controlServerPort` into a port safe to bind. Out-of-range
    /// values fall back to `defaultPort` rather than trapping in `UInt16.init` —
    /// a hand-edited or stale `global-config.json` must not crash the app at launch.
    nonisolated static func resolvedPort(_ persisted: Int?) -> UInt16 {
        guard let persisted, isValidPort(persisted) else { return defaultPort }
        return UInt16(persisted)
    }

    let registry: ControlSessionRegistry
    /// Where a notice is raised, kept and acknowledged.
    var notices = NoticeCenter.shared
    /// Every open project's to-dos.
    var todos = TodoBoard.shared
    /// The routines this app keeps, for the `/v1/routines` endpoints. Only the
    /// app attaches one; a server without answers 503 on them.
    weak var routines: RoutineRunner?
    /// The app's settings, for `/v1/settings` and `/v1/mcp-servers`. Set by
    /// the app on the same terms as `routines`.
    weak var settings: GlobalConfigStore?
    /// Where the settings that are not in the config file live — the sound
    /// theme and the update check. A test hands in its own suite.
    var defaults: UserDefaults = .standard
    /// The app's updater, for the update-check switch in `/v1/settings`.
    weak var updater: SoftwareUpdater?
    /// The spend ledger `GET /v1/spend` reads. Set by the app; a server
    /// without one answers 503.
    var spendLedger: SpendLedger?
    /// The fleet-wide hold — "stop taking new work everywhere, and tell me when the
    /// last run has finished". Owned here because the gate it keeps is read on the
    /// path that starts runs, and the autonomous scheduler reaches it through
    /// `isQuiesced` below.
    let fleet: FleetQuiesce
    /// The configuration changes agents asked for over this API that wait on
    /// a person (`ConfigChangeGate`). The window's waiting drawer reads it.
    let configChanges = HeldConfigChanges()
    /// The app's own directory, where the decision on every held change is
    /// logged — one about a project too, so no agent working in that project
    /// has the log in its folder.
    var configChangeLogDirectory: URL = KiteloopHome.url.appending(path: ".kiteloop")
    private var http: HTTPServer?
    /// The one credential that authorizes the whole API. `var` because it can be
    /// rotated while the server runs — replacing it here is what makes a
    /// rotation take effect without a restart. Nil until it has been read,
    /// which nothing waits on: see `readMissingTokens`.
    var token: String?
    /// The file `token` is read from at launch and written back to on rotation.
    /// Instance state so a test can rotate against a temp file rather than the
    /// developer's real credential.
    private let tokenSlot: SecretSlot
    /// The second credential the API accepts — authorized for everything the
    /// full token is **except** resolving a human gate (see `ControlRoute.isHumanGate`).
    /// Handed to an agent's environment when its "Operator tools" grant is on
    /// (`ClaudeCodeCLIRuntime.provision`), so a chat agent can do what the
    /// operator's own terminal session does without holding the credential that
    /// can approve its own team's work. Minted the same way as `token`, at
    /// `~/.kiteloop/operator-token`, and not rotatable from here — the file is
    /// simply re-read, so replacing it on disk is enough to change it. Nil
    /// until it has been read, with `token`.
    var operatorToken: String?
    var runs: [String: RunInfo] = [:]
    /// The starts `POST /v1/runs` is still waiting on a decision for, by
    /// project — what a second request for the same project is refused on.
    var startsInChecks = StartsInChecks()
    /// How each ended run ended, keyed by run id — the autopilot's own result when
    /// there is one, otherwise the ending reconstructed from what the run left
    /// behind. A run is **open** exactly while it has no entry here, so this is
    /// what `running` and `activeRuns` are read from rather than the absence of
    /// evidence. `finalizeEndedRuns()` is the only thing that writes it.
    ///
    /// Nothing is restored at launch: `runs` starts empty after a restart, so no
    /// record can come back claiming to be running a run this process never began.
    /// What a previous process left behind is answered from `runRecords` instead,
    /// which cannot say `running` about anything.
    var runEndings: [String: BacklogAutopilot.ItemResult] = [:]
    /// Run ids `closeRun`'s fallback closed as a `did-not-run` refusal — the
    /// pickup gates took the item before any work began, so nothing recorded a
    /// real ending. Consulted by both the live `/result` body and `persist`,
    /// so a driver polling mid-session and one reading `GET /v1/runs` after a
    /// restart report the same word for the same run rather than `blocked`,
    /// which a refusal that spent nothing never was.
    var didNotRunIDs: Set<String> = []
    /// The durable half of a run record: what each run finally was, written where
    /// it survives the app and read back at launch, so a `runId` issued before a
    /// restart still answers instead of 404ing for work that may have merged.
    ///
    /// Optional because only the app attaches one — a test server keeps its runs
    /// in memory alone rather than writing into the developer's real history.
    let runRecords: RunRecordStore?
    /// Each project's last sitting summary, by project id — what
    /// `GET /v1/autopilot/sitting-summary` answers with. In memory only: the
    /// run records it was read from are the durable half.
    var sittingSummaries: [String: SittingSummary] = [:]
    /// What `/health` reads beyond liveness — main-thread latency, resident
    /// memory, subprocess count. Defaulted to the live monitor's own reading;
    /// injected in tests so both the `ok` and `degraded` verdicts can be
    /// asserted without waiting on `HealthMonitor`'s real one-second timer.
    private let healthSnapshotProvider: () -> HealthMonitor.Snapshot
    /// The app-wide learning-engine store, so `GET /v1/metrics` can serve runs
    /// this process never started. Optional because the endpoint is the only
    /// thing that needs it — unattached, it answers 503 rather than an empty list.
    let metricStore: TaskMetricStore?
    /// The SQLite projection of the same logs, so `GET /v1/metrics` can answer a
    /// `GROUP BY` over the whole history instead of a capped page of records.
    /// Optional and never authoritative: unattached, listing falls back to the
    /// in-memory log and only `?aggregate=` — which has nothing to fall back to —
    /// answers 503.
    let metricIndex: MetricIndex?
    /// The app-wide grooming ledger, so `GET /v1/grooming` can report what was
    /// filed and what a pre-run check refused. Optional for the same reason the
    /// metric store is — unattached, the endpoint answers 503 rather than an
    /// empty list a caller would read as "nothing was refused".
    let groomingLedger: GroomingLedger?
    /// The app's one queue-refill loop, so a driver can switch it on, choose its
    /// mode and set the day's grooming ceiling. Optional for the same reason the
    /// metric store is — unattached, the two refill endpoints answer 503 rather
    /// than reporting settings nothing is reading.
    private let injectedQueueRefill: CoordinatorQueueRefill?
    /// The one refill loop, whichever way it was attached — injected at init, or
    /// published onto the registry by the window. Read through here and never
    /// from the two sources directly: reading the injected one in `PUT` and the
    /// registry's in `GET` is how the two endpoints came to disagree about
    /// whether a loop existed at all, answering 200 and 503 for the same app.
    var queueRefill: CoordinatorQueueRefill? {
        injectedQueueRefill ?? registry.queueRefill
    }
    /// The app's one autonomous run scheduler, so a driver can read what it has
    /// been starting overnight and — the reason it is reachable at all — switch
    /// it off without opening the app. Optional like the loop above: unattached,
    /// the two scheduling endpoints answer 503.
    let runScheduler: CoordinatorRunScheduler?
    /// When this server was built. The app builds one at launch and keeps it
    /// across Settings toggles, so this is effectively app uptime — which is the
    /// number a driver wants, since a restart is what ends every run in flight
    /// and turns the ones it holds into historical records.
    let startedAt: Date
    /// The repeating pass that closes ended runs while nobody is asking. Non-nil
    /// exactly while some tracked run is still open — see
    /// `updateFinalizationTicker()`, which is the only thing that sets it.
    var finalizationTicker: Task<Void, Never>?

    /// How long a finished run's record may stay open before the ticker closes
    /// it. In the same band as the live cost figure, which `snapshotLiveCosts`
    /// notes trails by about as much: a record is durable state, and closing it
    /// within half a minute of the ending is soon enough for anything that reads
    /// the file afterwards.
    #if DEBUG
    /// A `var` under DEBUG only, so a test can watch a tick arrive without
    /// spending half a minute per case.
    static var finalizationInterval: TimeInterval = 30
    #else
    static let finalizationInterval: TimeInterval = 30
    #endif

    /// True only once the current listener has reported `.ready` — never set
    /// just because `HTTPServer.start()` returned without throwing, since the
    /// bind it performs is asynchronous and can still fail or later be
    /// cancelled by the network stack. See `handleListenerState`.
    private(set) var isRunning = false
    private(set) var activePort: UInt16?
    /// The port `start(port:)` was last asked to bind, for as long as the
    /// server is meant to be listening — cleared by `stop()`. What a late or
    /// stray listener callback is checked against, and what a `.failed`
    /// listener restarts on.
    private var desiredPort: UInt16?
    /// Consecutive `.failed` reports for `desiredPort` since the last `.ready`
    /// or `stop()` — what the backoff delay and the retry ceiling below are
    /// read against.
    private var consecutiveListenerFailures = 0
    /// The pending restart after a `.failed` listener, while backoff is still
    /// running its course. At most one is ever outstanding: `stop()` and a
    /// fresh `start(port:)` both cancel it.
    private var listenerRestartTask: Task<Void, Never>?
    /// Why the listener last failed, in one line — what Settings shows under
    /// "Not currently listening" and the give-up notice names beside the port.
    /// Empty while listening or stopped.
    private(set) var lastListenerFailure = ""
    /// Who holds the port the listener was refused, as `PortHolder` describes
    /// it — nil until that lookup answers, and when it found no one.
    private(set) var portHolder: String?
    /// The `PortHolder` lookup for the latest failure, superseded by the next.
    private var portHolderLookup: Task<Void, Never>?
    /// The inbox a give-up is filed in. A closure because the API is app-wide
    /// and an inbox belongs to a project: it is read at the moment of giving
    /// up, not when the server is built, before any project was open.
    let inbox: @MainActor () -> NotificationStoring?
    /// The give-up notice still standing, and the inbox it went to — what a
    /// later give-up replaces and a listener that comes up resolves.
    private var listenerGaveUpNotice: (id: String, inbox: NotificationStoring)?
    /// The last inbox write about the give-up, so the next waits behind it: a
    /// resolve must not reach the inbox before the notice it resolves.
    private var listenerNoticeWork: Task<Void, Never>?

    /// How many times in a row a failed listener is restarted before giving up
    /// and only logging — bounds a port permanently held by another process to
    /// a fixed number of attempts instead of retrying forever.
    static let maxListenerRestarts = 5

    /// The roll-up key the give-up notice carries: one live row however many
    /// times the listener gives up.
    static let listenerGaveUpRollUpKey = "control-api-gave-up"

    /// The delay before the first restart attempt, doubled for each further
    /// consecutive failure and capped at 30s. `var` under DEBUG only, so a
    /// test can shrink it instead of waiting out real seconds — the same
    /// pattern `finalizationInterval` above uses.
    #if DEBUG
    static var listenerRestartBaseInterval: TimeInterval = 2
    #else
    static let listenerRestartBaseInterval: TimeInterval = 2
    #endif

    private static func listenerRestartDelay(afterFailures count: Int) -> TimeInterval {
        min(30, listenerRestartBaseInterval * pow(2, Double(count - 1)))
    }

    #if DEBUG
    /// Test-only window onto `consecutiveListenerFailures`, so a test can wait
    /// for a bind conflict to actually have been observed before asserting on
    /// `isRunning`, rather than guessing how long that takes.
    var debugConsecutiveListenerFailures: Int { consecutiveListenerFailures }
    #endif

    /// `token`, `tokenSlot`, `operatorToken`, `operatorTokenSlot` and `startedAt`
    /// are for tests only — production callers omit all five and get the
    /// tokens from where the app keeps them (`defaultTokenSlot`,
    /// `defaultOperatorTokenSlot`), rotate `token` back into its own slot, and
    /// start their uptime clock now.
    ///
    /// Returns without waiting on a keeper: a token not handed in is read in
    /// the background, and the server listens once both are here.
    init(
        registry: ControlSessionRegistry,
        token: String? = nil,
        tokenSlot: SecretSlot = KiteloopControlServer.defaultTokenSlot,
        operatorToken: String? = nil,
        operatorTokenSlot: SecretSlot = KiteloopControlServer.defaultOperatorTokenSlot,
        metricStore: TaskMetricStore? = nil,
        metricIndex: MetricIndex? = nil,
        groomingLedger: GroomingLedger? = nil,
        queueRefill: CoordinatorQueueRefill? = nil,
        runScheduler: CoordinatorRunScheduler? = nil,
        runRecords: RunRecordStore? = nil,
        inbox: (@MainActor () -> NotificationStoring?)? = nil,
        healthSnapshotProvider: @escaping () -> HealthMonitor.Snapshot = HealthMonitor.shared.snapshot,
        deviceTokens: ControlDeviceTokens? = nil,
        scopedTokens: ControlScopedTokens? = nil,
        routineHooks: RoutineHooks? = nil,
        accessLog: ControlAccessLog? = nil,
        eventFeed: AppEventFeed = .shared,
        startedAt: Date = Date()
    ) {
        self.registry = registry
        self.eventFeed = eventFeed
        self.deviceTokens = deviceTokens
        self.scopedTokens = scopedTokens
        self.routineHooks = routineHooks
        self.accessLog = accessLog
        self.fleet = FleetQuiesce(registry: registry)
        self.tokenSlot = tokenSlot
        (self.token, self.operatorToken) = (token, operatorToken)
        self.metricStore = metricStore
        self.metricIndex = metricIndex
        self.groomingLedger = groomingLedger
        self.injectedQueueRefill = queueRefill
        self.runScheduler = runScheduler
        self.runRecords = runRecords
        self.healthSnapshotProvider = healthSnapshotProvider
        self.startedAt = startedAt
        // Unless told otherwise, the first open project's inbox — the tab a
        // person sees first, and where the bell is most likely looked at.
        self.inbox = inbox ?? { [registry] in
            registry.openProjects.first?.session.orchestrator.notificationStore
        }
        // Wired here rather than at `start(port:)`: closing a record has nothing
        // to do with whether the API is listening, and a server switched off in
        // Settings still holds the runs it began. Weak, since the registry
        // outlives the server and the server holds the registry.
        registry.finalizeRuns = { [weak self] in await self?.finalizeRunsBeforeProjectCloses() }
        // Same reasoning, same lifetime: a run started from the Autopilot tab has
        // to leave a record whether or not anyone switched the API on, since the
        // record is the only thing that can answer for it afterwards.
        registry.adoptRun = { [weak self] projectID, itemID, title, executionID, startedAt in
            self?.adoptRun(projectID: projectID, itemID: itemID, title: title,
                           executionID: executionID, startedAt: startedAt)
        }
        registry.sittingEnded = { [weak self] projectID, from, to in
            await self?.reportSitting(projectID: projectID, from: from, to: to)
        }
        readMissingTokens(operatorTokenSlot: operatorTokenSlot)
    }

    /// Idempotent: restarts on the given port, applying a changed port if already
    /// running. Safe to call from a Settings toggle.
    ///
    /// `isRunning` does not flip here — `HTTPServer.start()` only constructs the
    /// listener and asks it to bind; the bind itself is asynchronous. It flips
    /// in `handleListenerState` once the listener actually reports `.ready`,
    /// which is also what schedules a bounded-backoff restart if it instead
    /// reports `.failed` while this is still the port asked for.
    func start(port: UInt16) {
        stop()
        desiredPort = port
        consecutiveListenerFailures = 0
        beginListening(port: port)
    }

    /// Tries the port again after the listener gave up — Settings' Retry. The
    /// failure count starts over, so a port that is still held gets the whole
    /// backoff again rather than one attempt. Does nothing once stopped.
    func retryListening() {
        guard let port = desiredPort else { return }
        listenerRestartTask?.cancel()
        listenerRestartTask = nil
        consecutiveListenerFailures = 0
        beginListening(port: port)
    }

    func stop() {
        desiredPort = nil
        listenerRestartTask?.cancel()
        listenerRestartTask = nil
        http?.stop()
        http = nil
        isRunning = false
        activePort = nil
        clearListenerFailure()
    }

    private func clearListenerFailure() {
        portHolderLookup?.cancel()
        portHolderLookup = nil
        lastListenerFailure = ""
        portHolder = nil
    }

    /// Looks up who holds `port`, off the main actor, and keeps the answer
    /// only while that port is still wanted and still not ours.
    private func lookUpPortHolder(port: UInt16) {
        portHolderLookup?.cancel()
        portHolderLookup = Task { @MainActor [weak self] in
            let holder = await Task.detached { PortHolder.describe(PortHolder.listeners(onPort: port)) }.value
            guard !Task.isCancelled, let self, self.desiredPort == port, !self.isRunning else { return }
            self.portHolder = holder
        }
    }

    private func beginListening(port: UInt16) {
        // `tokensArrived` comes back here for the port still wanted by then.
        guard !isWaitingForTokens else { return }
        let server = HTTPServer(port: port) { [weak self] request in
            guard let self else { return .error("Server gone", status: 500) }
            return await self.handle(request)
        }
        server.onStateChange = { [weak self] state in
            Task { @MainActor in
                self?.handleListenerState(state, port: port)
            }
        }
        do {
            try server.start()
            http = server
            activePort = port
        } catch {
            controlLog.error("failed to start control API: \(String(describing: error), privacy: .public)")
            lastListenerFailure = String(describing: error)
            lookUpPortHolder(port: port)
            isRunning = false
            activePort = nil
            scheduleListenerRestart(afterFailureOn: port)
        }
    }

    /// Reacts to the listener this server currently owns changing state. A
    /// callback naming a port that is no longer `desiredPort` is a straggler
    /// from a listener `stop()` or a fresh `start(port:)` already superseded,
    /// and is ignored — otherwise a `.cancelled` from the listener `stop()`
    /// just tore down could race a later `start(port:)` and clear `isRunning`
    /// for the new one.
    private func handleListenerState(_ state: HTTPServer.ListenerState, port: UInt16) {
        guard desiredPort == port else { return }
        switch state {
        case .ready:
            isRunning = true
            activePort = port
            consecutiveListenerFailures = 0
            clearListenerFailure()
            resolveListenerGaveUpNotice()
            controlLog.info("control API started on 127.0.0.1:\(port, privacy: .public)")
        case .failed(let reason):
            isRunning = false
            lastListenerFailure = reason
            lookUpPortHolder(port: port)
            controlLog.error("control API listener on 127.0.0.1:\(port, privacy: .public) failed: \(reason, privacy: .public)")
            scheduleListenerRestart(afterFailureOn: port)
        case .cancelled:
            isRunning = false
        }
    }

    /// Restarts a listener that just failed, backing off further each
    /// consecutive time — up to `maxListenerRestarts`, past which the failure
    /// is left logged rather than retried forever.
    private func scheduleListenerRestart(afterFailureOn port: UInt16) {
        guard desiredPort == port else { return }
        consecutiveListenerFailures += 1
        guard consecutiveListenerFailures <= Self.maxListenerRestarts else {
            controlLog.error("control API on 127.0.0.1:\(port, privacy: .public) failed \(self.consecutiveListenerFailures, privacy: .public) times in a row; giving up")
            fileListenerGaveUpNotice(port: port)
            return
        }
        let delay = Self.listenerRestartDelay(afterFailures: consecutiveListenerFailures)
        listenerRestartTask?.cancel()
        listenerRestartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.desiredPort == port else { return }
            self.beginListening(port: port)
        }
    }

    /// Says in the inbox that the API stopped trying, naming the port and the
    /// failure. A notice from an earlier give-up is resolved first, even when it
    /// went to another project's inbox, so one row stands however often it
    /// recurs.
    private func fileListenerGaveUpNotice(port: UInt16) {
        guard let store = inbox() else { return }
        let previous = listenerGaveUpNotice
        let item = NotificationItem(
            agentID: "",
            type: .error,
            title: "Control API stopped listening on port \(port)",
            body: "127.0.0.1:\(port) failed \(consecutiveListenerFailures) times in a row — "
                + "\(lastListenerFailure)."
                + (portHolder.map { " Held by \($0)." } ?? "")
                + " Retry from Settings → Control API.",
            rollUpKey: Self.listenerGaveUpRollUpKey)
        listenerGaveUpNotice = (item.id, store)
        let earlier = listenerNoticeWork
        listenerNoticeWork = Task {
            await earlier?.value
            if let previous { await previous.inbox.markResolved(id: previous.id) }
            await store.add(item)
        }
    }

    /// Resolves the give-up notice once a listener is up again.
    private func resolveListenerGaveUpNotice() {
        guard let notice = listenerGaveUpNotice else { return }
        listenerGaveUpNotice = nil
        let earlier = listenerNoticeWork
        listenerNoticeWork = Task {
            await earlier?.value
            await notice.inbox.markResolved(id: notice.id)
        }
    }

    // MARK: - Routing

    /// The in-process transport: a request answered exactly as the socket
    /// answers it — same routing, same auth, same payload — with no socket.
    /// `start(port:)` hands every request off the wire to this same function.
    /// A test that needs the whole path takes the loopback socket through
    /// `ControlServerHarness`; one that needs an endpoint's behaviour calls
    /// this and spends no port, no probe and no retry.
    func handle(_ request: HTTPServer.Request) async -> HTTPServer.Response {
        let started = Date()
        let response = await route(request)
        if let accessLog {
            let credential = credentialName(request)
            let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
            let status = response.status
            Task {
                await accessLog.record(at: started, method: request.method, path: request.path,
                                       credential: credential, status: status, milliseconds: milliseconds)
            }
        }
        return response
    }

    /// Who a request came as, for the access log and for the evidence and
    /// proposals an outcome records: a paired phone by its name, else which
    /// shared token, else none.
    func credentialName(_ req: HTTPServer.Request) -> String {
        switch authScope(req) {
        case .full: return "control"
        case .operatorScoped: return "operator"
        case .paired: return pairedDevice(req)?.name ?? "phone"
        case .scoped(let held): return scopedToken(req).map { "\($0.name) (\(held.rawValue))" } ?? "scoped"
        case .none: return "none"
        }
    }

    private func route(_ req: HTTPServer.Request) async -> HTTPServer.Response {
        let matched = ControlRouter.match(method: req.method, path: req.path)
        let scope = authScope(req)

        // Auth is checked before the route is resolved: `/health` is the one
        // unauthenticated probe, and an unmatched path 401s rather than leaking
        // which routes exist. Hence `== false` and not `!= true` — only a route
        // that explicitly opts out skips the token; an unmatched path (`nil`)
        // goes through the scope check like any other.
        guard matched?.requiresAuth == false || scope != .none else {
            return .error("Missing or invalid bearer token", status: 401)
        }
        guard let matched else {
            return .error("No route for \(req.method) \(req.path)", status: 404)
        }

        // What this credential may not call is decided ahead of the handler
        // rather than inside it, so no approve path can forget the guard: a
        // human gate stays a person's call, managing tokens takes the control
        // token, and a scoped token keeps to its scope (`ControlAccess`).
        if let credential = scope.credential,
           let reason = ControlAccess.refusal(of: credential, calling: matched, as: "\(req.method) \(req.path)") {
            return .error(reason, status: 403)
        }

        // A configuration change made with a token a person handed out waits
        // here until that person answers it. After the auth checks, so only a
        // call that would otherwise apply is ever held; before the handler,
        // so no configure route can forget to ask.
        if let answered = await ConfigChangeEndpoints(server: self).held(
            matched, req, credential: scope.credential, caller: credentialName(req),
            applying: { await self.answered(matched, req) }) {
            return answered
        }
        return await answered(matched, req)
    }

    /// The route's own answer, once nothing stands between the request and
    /// its handler — at once, or when a held change is approved.
    private func answered(_ matched: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        // Close whatever has ended before any handler reads a run. Done here, once,
        // rather than at each ending: a handler that forgets would leave a record
        // reading `running` for the rest of the app's life, and `/health` counting
        // it. This is also what makes `GET /v1/runs` and `/health` answer from the
        // same set within a request.
        await finalizeEndedRuns()

        return await dispatch(matched, req)
    }

    /// Who a request reads held configuration changes as: the person, or the
    /// one credential it carries — a scoped token by its id, since two may
    /// share a name.
    func configChangeReader(_ req: HTTPServer.Request) -> ConfigChangeReader {
        ConfigChangeReader(isThePerson: authScope(req).credential?.isThePersons == true,
                           key: scopedToken(req).map { "token:\($0.id.uuidString)" } ?? credentialName(req))
    }

    /// Which area of the API answers this route. Every case of `ControlRoute` is
    /// named here and nowhere else at this level, so the switch is exhaustive and
    /// a route added without an area is a compile error rather than a 404 found
    /// in production. The areas are `ControlRoute`'s own groups: what a request
    /// is *about* — the team, the backlog, autopilot, the fleet, a run — is also
    /// what makes it change, so each area's arms move for one reason.
    private func dispatch(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .health, .openAPIDocument, .claimPairingCode, .listQuickReplies,
             .registerPushDevice, .registerLiveActivity,
             .listTokens, .mintToken, .revokeToken:
            return await metaRoute(route, req)
        case .listProjects, .openProject, .reorderProjects, .askAboutProject, .pinProjectDocument,
             .workspaceChanges, .workspaceFile, .previewScreenshot,
             .hireAgent, .updateAgent, .removeAgent, .listAgents, .messageAgent, .agentTranscript, .agentEvents,
             .interruptAgent, .answerAgentPlan, .answerAgentQuestion,
             .answerAgentPermission, .answerAgentChoices, .setAgentMode, .listAgentTasks, .stopAgentTask,
             .listMemoryProposals, .approveMemoryProposal, .rejectMemoryProposal:
            return await teamRoute(route, req)
        case .listBacklog, .backlogItemDetail, .backlogItemDiff, .listTemplates,
             .approveBacklogItem, .landBacklogItem, .releaseBacklogItem, .refreshBacklogItem,
             .groomBacklogItem, .moveBacklogItem, .setBacklogItemLane, .stampTemplate, .fileBacklogItem,
             .listMetrics, .listEstimates, .listGrooming, .portfolioReport:
            return await BacklogEndpoints(server: self).answer(route, req)
        case .getAutopilot, .setAutopilot, .resetAutopilot, .pauseAutopilot, .resumeAutopilot, .sittingSummary:
            return await AutopilotEndpoints(server: self).answer(route, req)
        case .getCoordinatorRefill, .setCoordinatorRefill,
             .getCoordinatorScheduling, .setCoordinatorScheduling,
             .listProposals, .approveProposal, .dismissProposal,
             .listRoutines, .listRoutineRuns, .putRoutine, .deleteRoutine, .runRoutine,
             .rehearseRoutine, .cancelFollowUp,
             .fireHook, .mintHook, .revokeHook,
             .listWorktrees, .removeWorktree, .pruneWorktrees:
            return await loopsRoute(route, req)
        case .fleetStatus, .quiesceFleet, .resumeFleet, .usage, .spend, .spendForecast, .attention, .appEvents,
             .answerConfigChange, .listConfigChanges, .configChangeOutcome:
            return await FleetEndpoints(server: self).answer(route, req)
        case .startRun, .listRuns, .runStatus, .runResult, .runEvents, .runLog,
             .approveRun, .cancelRun, .steerRun, .manage, .outcomes, .jobs, .notices, .todos:
            return await runOrManagementRoute(route, req)
        }
    }

    /// The last areas: a run, setting a team up, outcomes and jobs.
    private func runOrManagementRoute(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .outcomes(let outcome): return OutcomeEndpoints(server: self).answer(outcome, req)
        case .jobs(let job): return await JobEndpoints(server: self).answer(job, req)
        case .notices(let notice):
            return await NoticeEndpoints(center: notices, caller: credentialName(req)).answer(notice, req)
        case .todos(let todo):
            return await TodoEndpoints(server: self, caller: credentialName(req)).answer(todo, req)
        case .manage(let managed): return await manage(managed, req)
        default: return await RunEndpoints(server: self).answer(route, req)
        }
    }

    /// What runs on its own clock — the Planner's two loops, and routines —
    /// and the housekeeping beside them: a project's worktrees.
    private func loopsRoute(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .listRoutines, .listRoutineRuns, .putRoutine, .deleteRoutine, .runRoutine,
             .rehearseRoutine, .cancelFollowUp:
            // 503 from a server no app gave routines to.
            guard let routines else { return .error("This Kiteloop keeps no routines", status: 503) }
            return await RoutineEndpoints(routines: routines).answer(route, req)
        case .fireHook, .mintHook, .revokeHook:
            return RoutineHookEndpoints(routines: routines, hooks: routineHooks).answer(route, req)
        case .listWorktrees, .removeWorktree, .pruneWorktrees:
            return await WorktreeEndpoints(registry: registry).answer(route, req)
        default:
            return CoordinatorEndpoints(server: self).answer(route, req)
        }
    }

    /// The two routes that describe the API rather than a project: the liveness
    /// probe and the machine-readable document a client generates types from.
    private func metaRoute(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .health: return health()
        case .openAPIDocument: return openAPIDocument()
        case .listQuickReplies: return .json(["replies": quickReplies()])
        case .registerPushDevice: return await registerPushDevice(req)
        case .registerLiveActivity: return registerLiveActivity(body: req.body)
        default: return await PairingEndpoints(server: self).answer(route, req)
        }
    }

    /// The push token of a Live Activity the phone started for a turn, so the
    /// Mac can move it on while the phone sleeps: waiting on you, then done.
    private func registerLiveActivity(body: Data) -> HTTPServer.Response {
        let json = Self.jsonBody(body)
        guard let token = json["token"] as? String, !token.isEmpty, token.allSatisfy(\.isHexDigit),
              let environment = (json["environment"] as? String).flatMap(APNs.Environment.init(rawValue:)),
              let project = json["project"] as? String, let agent = json["agent"] as? String else {
            return .error("Body must include a hex \"token\", \"environment\", \"project\" and \"agent\"", status: 400)
        }
        PushRelay.shared.registerActivity(token: token, environment: environment, project: project, agent: agent)
        return .json(["registered": true])
    }

    /// A phone's push token, kept so the Mac can tell it when an item reaches
    /// the gate, an agent asks something or a turn it started ends. The same
    /// token again replaces its entry.
    private func registerPushDevice(_ req: HTTPServer.Request) async -> HTTPServer.Response {
        let json = Self.jsonBody(req.body)
        guard let token = json["token"] as? String, !token.isEmpty, token.allSatisfy(\.isHexDigit),
              let environment = (json["environment"] as? String).flatMap(APNs.Environment.init(rawValue:)) else {
            return .error("Body must include a hex \"token\" and \"environment\": sandbox or production", status: 400)
        }
        guard let devices = PushRelay.shared.devices else {
            return .error("Pushes are not set up on this Mac", status: 503)
        }
        let name = (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "iPhone"
        // A paired phone takes the name it reports, in place of "Paired …".
        if let device = pairedDevice(req) { deviceTokens?.rename(device.id, to: name) }
        await devices.register(PushDevice(token: token, environment: environment, name: name, registeredAt: .now))
        var reply: [String: Any] = ["registered": true]
        if let problem = PushRelay.shared.problem { reply["problem"] = problem }
        return .json(reply)
    }

    /// The team and what it works on: the open projects, the agents on them, and
    /// the memory those agents propose back.
    private func teamRoute(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .listProjects, .openProject, .reorderProjects, .askAboutProject, .pinProjectDocument,
             .workspaceChanges, .workspaceFile, .previewScreenshot:
            return await ProjectEndpoints(server: self).answer(route, req)
        case .listMemoryProposals, .approveMemoryProposal, .rejectMemoryProposal:
            return await MemoryProposalEndpoints(server: self).answer(route, req)
        default:
            return await AgentEndpoints(server: self).answer(route, req)
        }
    }

    /// The `default` arm every area handler needs and none of them can reach:
    /// `dispatch(_:_:)` is exhaustive over `ControlRoute` and sends each route to
    /// exactly one area, so this fires only if an area's own switch were to lose
    /// an arm the dispatch still points at it.
    static func notThisArea(_ route: ControlRoute) -> HTTPServer.Response {
        .error("No handler for \(route)", status: 500)
    }

    /// The unauthenticated liveness probe: is the app up, which build, and how
    /// much of what a driver holds is still valid — a restart resets
    /// `uptimeSeconds` and turns every run that was in flight into an
    /// `interrupted` record.
    ///
    /// `status` is what tells a wedged app from a busy one: `"ok"` beside "ok" is
    /// indistinguishable from a working app, which is what a headless driver
    /// used to have to wait 20 minutes of no progress to rule out. It reads
    /// `"degraded"` at or above `HealthMonitor.hitchThresholdMs` of the latest
    /// main-thread latency reading — the same threshold the monitor itself logs
    /// a hitch at — and `"ok"` below it.
    ///
    /// `holds` is the other standing question a watcher has: **is anything not
    /// starting, and why?** An autonomous hold used to be visible only on the
    /// sidebar of a window nobody was in front of, which is how one project's
    /// three retries stopped the fleet for six hours on 2026-08-12 without
    /// anything saying so. Empty is the healthy state and the shipped one.
    ///
    /// `routines` asks the same of routines: which last went badly — refused,
    /// waiting or skipped — each with a severity (`RoutineHealth`). Empty too
    /// when all is well, and for a server that keeps no routines.
    private func health() -> HTTPServer.Response {
        let snapshot = healthSnapshotProvider()
        let degraded = snapshot.mainThreadLatencyMs >= HealthMonitor.hitchThresholdMs
        return .json([
            "status": degraded ? "degraded" : "ok",
            "version": Self.appVersion,
            "apiVersion": ControlRouter.apiVersion,
            "uptimeSeconds": max(0, Int(Date().timeIntervalSince(startedAt))),
            "projectsOpen": registry.entries.count,
            "activeRuns": activeRunCount,
            "mainThreadLatencyMs": snapshot.mainThreadLatencyMs,
            "hitchCount": snapshot.hitches.count,
            "processMemoryMB": snapshot.processMemoryMB as Any,
            "activeSubprocessCount": snapshot.activeSubprocessCount,
            "agentProcesses": Self.agentProcessesJSON(snapshot.agentProcesses),
            "lastHitch": Self.hitchJSON(snapshot.hitches.last),
            "holds": (runScheduler?.holds.active ?? []).map(Self.holdJSON),
            "routines": RoutineHealth.attention(routines: routines?.routines ?? [],
                                                lastRun: { [routines] in routines?.lastRun(of: $0) }).map(\.json),
            "tools": registry.openProjects.map { Self.toolsJSON($0.session.toolReachability()) }
        ])
    }

    /// What the agents' process trees cost, or `null` with none running — so a
    /// watcher sees the gigabyte the agents hold, which `processMemoryMB`,
    /// being the app's own, never showed.
    static func agentProcessesJSON(_ processes: HealthMonitor.AgentProcesses?) -> Any {
        guard let processes else { return NSNull() }
        return ["count": processes.count, "memoryMB": processes.memoryMB, "cores": processes.cores]
    }

    /// The newest main-thread hitch and the measured work that filled it, or
    /// `null` when none was recorded — **why** the app stalled, beside
    /// `hitchCount`'s how often.
    static func hitchJSON(_ hitch: HealthMonitor.Hitch?) -> Any {
        guard let hitch else { return NSNull() }
        return ["at": ISO8601DateFormatter().string(from: hitch.timestamp),
                "durationMs": hitch.durationMs,
                "cause": hitch.cause]
    }

    /// One open project's verify tools: where each resolved, or — with `path`
    /// null — the directories the app searched for it. **Which tools can this
    /// app reach for this project, and where?** used to be answerable only by
    /// a refused run: a `cargo` verify refused at grooming and a `lizard`
    /// invisible at the merge gate on 2026-09-03, both installed. `exports`
    /// is what every verify and spawn on the project's behalf runs with
    /// beyond `PATH` — the shared build output (`BuildEnvironment`).
    private static func toolsJSON(_ report: ToolReachability.ProjectReport) -> [String: Any] {
        [
            "project": report.project,
            "path": report.path,
            "tools": report.tools.map { row -> [String: Any] in
                var json: [String: Any] = ["name": row.name, "path": row.path as Any]
                if row.path == nil { json["searched"] = row.searched }
                return json
            },
            "exports": report.exports.map { ["name": $0.name, "value": $0.value] }
        ]
    }

    /// One autonomous hold: which project is not starting runs, and why — the
    /// hold's own reason, which names the evidence and what would end it.
    static func holdJSON(_ hold: RunScheduling.ProjectHold) -> [String: Any] {
        [
            "project": hold.project,
            "path": hold.path,
            "reason": hold.reason,
            "failures": hold.failures.count,
            "items": hold.itemCount,
            // Whether it is the same-cause kind. It matters to a reader: an
            // ordinary hold ends when the project's queue changes, and this one
            // does not — it waits on the autopilot config, the global config or
            // a human.
            "systemic": hold.isSystemic
        ]
    }

    /// The API describing itself: an OpenAPI 3.1 document generated from
    /// `ControlRouter.table`, so a client generating types from it is reading the
    /// endpoints this build actually answers rather than a checked-in file that
    /// went stale. Stamped with the running app's version and the port this server
    /// is bound to, so `servers[0].url` is usable as it stands.
    private func openAPIDocument() -> HTTPServer.Response {
        .json(ControlAPISpec.document(version: Self.appVersion, port: activePort ?? Self.defaultPort))
    }

    /// The phones paired with a token each (Settings → Control API → Paired
    /// phones); nil for a server that keeps none, as tests build by default.
    let deviceTokens: ControlDeviceTokens?
    /// One line per request in `~/.kiteloop/logs/control-access.log`; nil for
    /// a server that keeps none, as tests build by default.
    private let accessLog: ControlAccessLog?
    /// What `GET /v1/events` streams; the app-wide feed unless a test hands
    /// in its own.
    let eventFeed: AppEventFeed

    var pairedPhones: [ControlDevice] { deviceTokens?.devices ?? [] }

    /// The devices that sent a code on offer and wait for the person to allow
    /// them on the sheet showing it. A code alone pairs nothing.
    let pairingRequests = PairingRequests()

    /// The one-tap replies `GET /v1/quick-replies` serves. The app points it
    /// at Settings at launch; a server nobody configured offers the starters.
    var quickReplies: @MainActor () -> [String] = { QuickReplies.starters }

    /// The phone each claimed code paired, by the name it sent, so the sheet
    /// showing a code can say it has been used.
    var pairingClaims: [String: String] = [:]

    /// The scoped tokens minted over `/v1/tokens`; nil for a server that keeps
    /// none, as tests build by default.
    let scopedTokens: ControlScopedTokens?

    /// The routines' webhooks minted over `/v1/hooks`; nil for a server that
    /// keeps none, as tests build by default.
    let routineHooks: RoutineHooks?

    /// Of the items at `awaiting-approval`, how many the merge gate already
    /// ran against and refused — the same `GateState` each item's own row
    /// reports. A driver counting its night used to read every one of these
    /// as a decision it was waiting on a person for.
    static func refusedAtGateCount(_ backlogViewModel: BacklogViewModel) -> Int {
        (backlogViewModel.backlogFile?.sections.flatMap(\.items) ?? [])
            .count { backlogViewModel.gateState(for: $0)?.kind == .refused }
    }

    /// The project's backlog flattened across epics in file order, each item
    /// carrying the gate's verdict on it.
    ///
    /// The single grooming path both `listBacklog` and `listProjects` read, so
    /// the per-item `ready` flag and the listing's `queue.runnable` count are the
    /// same answer rather than two derivations that can drift apart. The verdict
    /// is `DefinitionOfReady`'s own — the gate `BacklogAutopilot` filters its
    /// queue with — so a rule change there reaches both endpoints untouched.
    /// The retry ceiling, autopilot's *other* pickup gate, is applied on top of
    /// this by `listBacklog` alone: it is judged from the run ledger rather than
    /// from the backlog file, and only that handler holds one.
    ///
    /// Only `ready` items are judged. `loadDetail` parses a file off disk per
    /// item, and pickup readiness is a meaningless question for a `done`,
    /// `blocked` or `draft` one — inventing a verdict for it would be noise.
    static func judgedBacklog(_ backlogViewModel: BacklogViewModel) -> [JudgedItem] {
        let sections = backlogViewModel.backlogFile?.sections ?? []
        // Resolved across every epic, since sequencing routinely crosses them.
        let dependencies = DefinitionOfReady.Dependencies(items: sections.flatMap(\.items))
        let companions = backlogViewModel.projectCompanions
        return sections.flatMap { section in
            section.items.map { item in
                guard item.status == .ready else {
                    return JudgedItem(epic: section.name, item: item, verdict: nil)
                }
                let detail = backlogViewModel.loadDetail(for: item)
                return JudgedItem(
                    epic: section.name, item: item,
                    verdict: DefinitionOfReady.evaluate(
                        item: item, detail: detail, dependencies: dependencies, companions: companions),
                    detail: detail)
            }
        }
    }

    /// Whether the repeating pass is currently scheduled. Nothing in the app reads
    /// it — it is how a test can see that the ticker stops once the last record
    /// has closed, rather than waiting out a timer that would prove nothing either
    /// way.
    var isFinalizationTickerRunning: Bool { finalizationTicker != nil }

    /// The move itself, and its answer. Out of `blocked` goes through
    /// `unblock`, which keeps the reason as a Notes line.
    static func groom(_ item: BacklogItem, to target: BacklogItemStatus,
                              in backlogViewModel: BacklogViewModel) -> HTTPServer.Response {
        if item.status == .blocked {
            backlogViewModel.unblock(itemID: item.id, to: target)
        } else if item.status == .ready, target == .draft {
            // Written down, like the pickup gates' own demotions: three items
            // promoted on 2026-09-19 were back at draft by the 20th and nothing
            // on the item said who moved them.
            backlogViewModel.sendBackToDraft(itemID: item.id, reason: "over the control API (POST /v1/backlog/groom)")
        } else {
            backlogViewModel.updateItemStatus(itemID: item.id, newStatus: target)
        }
        return .json([
            "item": item.id,
            "was": item.status.rawValue,
            "status": target.rawValue,
            "changed": item.status != target,
        ])
    }

    /// The 422 a promotion answers when the item is not groomed: the same
    /// `DefinitionOfReady` verdict pickup would refuse it with, so the caller
    /// reads the clauses now rather than from a run that never started. Nil
    /// when the item is ready.
    ///
    /// The `needs:` clause is left unjudged. A dependency not yet done says
    /// *when* the item may run, not whether it is groomed, and pickup already
    /// holds it back until then; judging it here refused promoting the second
    /// half of a split until the first half had landed.
    static func promotionRefusal(item: BacklogItem, backlogViewModel: BacklogViewModel) -> HTTPServer.Response? {
        let verdict = DefinitionOfReady.evaluate(
            item: item, detail: backlogViewModel.loadDetail(for: item), dependencies: nil,
            companions: backlogViewModel.projectCompanions)
        guard !verdict.isReady else { return nil }
        return .json([
            "error": "Item is not ready — \(verdict.summary); pass \"force\": true to promote it anyway",
            "item": item.id,
            "status": item.status.rawValue,
            "notReady": verdict.reasons,
        ], status: 422)
    }

    var groomOneShot: GroomOneShot?

    /// A filing that carries a `key` is filed once: the key, slugged, is the
    /// item's id, and a second sighting is answered with the item already
    /// there — or with `closed` for one that has since left the backlog —
    /// instead of a `-2` beside it. Nil when there is nothing yet to answer with.
    static func alreadyFiled(_ filing: ItemFiling, in backlog: BacklogViewModel) -> HTTPServer.Response? {
        guard let key = filing.key else { return nil }
        let id = QueueRefill.Draft.slug(key)
        guard !id.isEmpty else { return .error("\"key\" needs a letter or a digit", status: 400) }
        if let item = backlog.item(withID: id) {
            return .json(["item": id, "existing": true, "status": item.status.rawValue])
        }
        return backlog.hasUsedID(id) ? .json(["item": id, "existing": true, "status": "closed"]) : nil
    }

    /// The line, and with a note the detail file whose What it is.
    static func file(_ filing: ItemFiling, id: String, in backlog: BacklogViewModel) -> BacklogViewModel.FilingOutcome {
        if let job = filing.job { return fileJob(filing, job, id: id, in: backlog) }
        guard let note = filing.note else {
            return backlog.addItem(sectionName: filing.epic, id: id, title: filing.title, verify: nil, status: .draft)
        }
        return backlog.fileGroomedItem(sectionName: filing.epic, id: id, title: filing.title, size: nil, verify: nil,
                                       status: .draft, detailMarkdown: "## What\n\n\(note)\n")
    }

    /// A `flow:job` item: its detail file carries the command in its
    /// frontmatter and the note, or else the title, as its What. Filed at
    /// `draft` like every filing — a person promotes it, and commits the
    /// detail file the job will run from.
    private static func fileJob(_ filing: ItemFiling, _ job: JobSpec, id: String,
                                in backlog: BacklogViewModel) -> BacklogViewModel.FilingOutcome {
        let markdown = BacklogSerializer.jobFrontmatter(job) + "\n## What\n\n\(filing.note ?? filing.title)\n"
        let outcome = backlog.fileGroomedItem(sectionName: filing.epic, id: id, title: filing.title, size: nil,
                                              verify: nil, status: .draft, detailMarkdown: markdown)
        if outcome.didFile { backlog.updateItemFlow(itemID: id, flow: .job) }
        return outcome
    }

    static func filingRefusal(_ outcome: BacklogViewModel.FilingOutcome, id: String) -> HTTPServer.Response {
        let reason = "Couldn't file \(id): \(outcome.refusalReason ?? "the backlog refused it")"
        switch outcome {
        case .emptyTitle, .holdsFieldSeparator: return .error(reason, status: 400)
        case .noBacklogOpen, .duplicateID: return .error(reason, status: 409)
        default: return .error(reason, status: 500)
        }
    }

    /// Says on the item why its grooming was not written — a proposal the
    /// grounding check still refuses, most often. An item filed without a note
    /// has no detail file and so nowhere to hold one; it gets the file a noted
    /// filing gets, its What the title, rather than a refusal nobody can read.
    static func noteUnwrittenGrooming(_ refusal: String, itemID: String, in backlog: BacklogViewModel) {
        if let item = backlog.item(withID: itemID), item.detailPath == nil {
            backlog.createDetail(for: item, content: "## What\n\n\(item.title)\n")
        }
        _ = backlog.appendNote(itemID: itemID, "Grooming filed from the phone was not written — \(refusal)")
    }

    /// The answer for each way an approval can end. `labels` is what the merge
    /// was gated on: a caller that approves headlessly never sees the run log,
    /// and "merged: true" alone does not say whether anything relevant ran.
    static func gateAnswer(_ outcome: BacklogViewModel.GateOutcome, verify labels: [String]) -> GateAnswer {
        var fields: [String: Any] = [
            "resolved": "approved", "status": BacklogItemStatus.done.rawValue
        ]
        switch outcome {
        case .workNotOnBranch(let why):
            return notApproved(why, verifyOutput: nil)
        case .mergeFailed(let why, let verifyOutput):
            return notApproved(why, verifyOutput: verifyOutput)
        case .approvedWithoutMerge(let note):
            fields["merged"] = false
            fields["mergeSkipped"] = note
        case .approvedAndMerged:
            fields["merged"] = true
            fields["verify"] = labels
        case .rejected:
            break   // unreachable: the gate was asked to approve
        }
        return GateAnswer(fields: fields, status: 200)
    }

    /// The gate-side fields of one backlog item — `freshness` and `gate` —
    /// present only for an item at the approval gate, empty otherwise.
    static func gateFields(item: BacklogItem, backlog: BacklogViewModel) -> [String: Any] {
        var fields: [String: Any] = [:]
        if let freshness = freshnessJSON(item: item, cache: backlog.freshnessByItemID) { fields["freshness"] = freshness }
        if let gate = backlog.gateState(for: item) { fields["gate"] = gateJSON(gate) }
        return fields
    }

    /// The `gate` object for a project in `GET /v1/projects`: the item whose
    /// merge gate is verifying right now, whoever asked for it — a run's own
    /// gate or an approval's — so a phone can tell "verifying" from "waiting
    /// on you" without reading every item.
    static func projectGateJSON(_ backlog: BacklogViewModel) -> [String: Any]? {
        guard let earliest = backlog.gateActivity.min(by: { $0.value < $1.value }) else { return nil }
        return ["item": earliest.key, "since": iso.string(from: earliest.value), "state": GateState.Kind.verifying.rawValue]
    }

    // MARK: - Helpers

    func approvalQuestion(entry: ControlSessionRegistry.Entry, runId: String) -> String? {
        entry.session.orchestrator.pendingWorkflowApprovals.first { $0.executionID == runId }?.question
    }

    static func isTerminal(_ type: KiteloopEvent.EventType) -> Bool {
        type == .workflowCompleted || type == .workflowFailed || type == .workflowCancelled
    }

    static func eventJSON(_ event: KiteloopEvent) -> String {
        let obj: [String: Any] = [
            "ts": iso.string(from: event.timestamp),
            "type": event.type.rawValue,
            "source": event.source,
            "payload": event.payload
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }

    func itemStatus(entry: ControlSessionRegistry.Entry, itemId: String) -> String {
        entry.session.backlogViewModel.backlogFile?
            .sections.flatMap(\.items)
            .first { $0.id == itemId }?
            .status.rawValue ?? "unknown"
    }

    static func statusLabel(_ status: BacklogAutopilot.Status) -> String {
        status.label
    }

    /// The wire label for an outcome. Routed through `persistedOutcome` so the
    /// live response and the record on disk cannot come to disagree about what a
    /// `blocked` run is called.
    static func outcomeLabel(_ outcome: BacklogAutopilot.ItemResult.Outcome) -> String {
        persistedOutcome(outcome).rawValue
    }

    static func persistedOutcome(_ outcome: BacklogAutopilot.ItemResult.Outcome) -> PersistedRunRecord.Outcome {
        switch outcome {
        case .done: return .done
        // The wire vocabulary answers "where did the item end up", and a claim
        // run ends it at the approval gate (one the reviewer verified ended
        // it done, and arrives here as `.done`) — which is what a driver has to act
        // on, and what `itemStatus` beside it says too. The distinction the
        // claim makes is about the *ledger*, not about the gate: it is
        // `TaskMetricRecord.alreadyImplementedOutcome` that keeps the run out of
        // the retry ceiling, and the claim itself is in the item's Notes. So no
        // new wire value is minted for it.
        case .awaitingApproval, .alreadyImplemented: return .awaitingApproval
        // A refuted premise *does* get its own wire value: the item is at the
        // gate too, but a driver counting its night has to tell an item that
        // was built from one found not to need building — the whole reason
        // the ending exists (2026-09-03).
        case .investigation: return .investigation
        case .usageLimitParked: return .usageLimitParked
        case .blocked: return .blocked
        case .cancelled: return .cancelled
        }
    }

    static let iso = ISO8601DateFormatter()

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    // MARK: - Token

    /// Whether a token is still being read. The server does not listen until
    /// both are here, and accepts no credential before it has its own.
    var isWaitingForTokens: Bool { token == nil || operatorToken == nil }

    /// The line the main window shows while the tokens are outstanding; nil
    /// once they are here.
    var keychainWaitNotice: String? {
        isWaitingForTokens
            ? "Waiting for Keychain access. The control API starts when it is granted."
            : nil
    }

    /// Reads the tokens `init` was not handed, off the main thread: macOS may
    /// hold a Keychain read until a person answers its dialog, and the window
    /// has to open meanwhile. On a dispatch queue rather than in a task, since
    /// a read that waits on a person would hold one of the few threads every
    /// task shares.
    private func readMissingTokens(operatorTokenSlot: SecretSlot) {
        guard isWaitingForTokens else { return }
        let (token, operatorToken, tokenSlot) = (token, operatorToken, tokenSlot)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let full = token ?? KiteloopControlServer.loadOrCreateToken(in: tokenSlot)
            let operatorScoped = operatorToken ?? KiteloopControlServer.loadOrCreateToken(in: operatorTokenSlot)
            Task { @MainActor [weak self] in
                self?.tokensArrived(token: full, operatorToken: operatorScoped)
            }
        }
    }

    /// Takes the tokens and starts listening, if a port was asked for while
    /// they were outstanding. A token handed to `init` may have been rotated
    /// since, so one already held stands.
    private func tokensArrived(token: String, operatorToken: String) {
        self.token = self.token ?? token
        self.operatorToken = operatorToken
        if let port = desiredPort { beginListening(port: port) }
    }

    /// Where the bearer token lives in a real install: the Keychain, under the
    /// path it used to be a file at — `~/.kiteloop/control-token`, which is
    /// still where it is when nothing installed a keeper.
    ///
    /// `nonisolated`, like `defaultOperatorTokenSlot` and `loadOrCreateToken`
    /// below it: `readMissingTokens` and `ClaudeCodeCLIRuntime.startSession`
    /// read off the main actor, and this is the same resolution that runs.
    nonisolated static var defaultTokenSlot: SecretSlot { .inHome("control-token") }

    /// Where the operator-scoped token lives, beside the full one.
    nonisolated static var defaultOperatorTokenSlot: SecretSlot { .inHome("operator-token") }

    /// The kept token, or nil when there is none or it cannot be read.
    nonisolated static func readExactToken(in slot: SecretSlot) -> String? {
        try? slot.read()
    }

    /// The bearer token in `slot`, created on first use. Used for both the
    /// full token and the operator one — the two are minted and read back
    /// identically, only what they authorize differs.
    ///
    /// Internal rather than private so a test can drive the creation path — and
    /// the path where it cannot be kept — without standing up a server.
    ///
    /// Blocks for as long as the keeper does, so never on the main thread.
    nonisolated static func loadOrCreateToken(in slot: SecretSlot) -> String {
        do {
            if let existing = try slot.read(), !existing.isEmpty { return existing }
        } catch {
            // A keeper that could not answer may well hold a token. Minting
            // over it would break every client holding that one, so this run
            // gets a token of its own and what is kept is left alone.
            controlLog.error("""
                control token at \(slot.whereabouts, privacy: .public) could not be read; \
                using one for this run only: \(String(describing: error), privacy: .public)
                """)
            return mintToken()
        }
        // The server's read and an agent's start can both find nothing kept.
        // One mints and the other takes what it minted.
        minting.lock()
        defer { minting.unlock() }
        if let minted = readExactToken(in: slot), !minted.isEmpty { return minted }
        let token = mintToken()
        do {
            try slot.write(token)
        } catch {
            // Nothing else can be done here — the server has no other credential
            // to start with and the caller cannot proceed without one — so hand
            // back the minted token anyway. Saying so is the point: a token that
            // was never kept is one the user cannot read, and this used to
            // fail silently.
            controlLog.error("""
                control token could not be kept at \
                \(slot.whereabouts, privacy: .public): \
                \(String(describing: error), privacy: .public)
                """)
        }
        return token
    }

    /// Replaces the bearer token with a freshly minted one — where the user
    /// reads it from *and* in this running server, so the old token stops
    /// authenticating the moment this returns and the new one works with no
    /// restart. Every client holding the old token breaks immediately, including a
    /// driver mid-run; that is the point of a rotation, and the caller is expected
    /// to have said so before getting here.
    ///
    /// Returns the new token, or `nil` if it could not be kept — in which case
    /// nothing has changed and the old token still works. Where it is kept is
    /// the only place the token can be read from, so a rotation that landed in
    /// memory alone would leave a credential nobody could look up. Nil as well
    /// while the token is still being read, as there is none to replace yet.
    @discardableResult
    func regenerateToken() -> String? {
        guard token != nil else { return nil }
        let fresh = Self.mintToken()
        do {
            try tokenSlot.write(fresh)
        } catch {
            controlLog.error("control token rotation failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        token = fresh
        controlLog.info("control token rotated; existing clients must read the token again")
        return fresh
    }

    /// Held while a first token is minted and kept, never over a read that
    /// could wait on a person: with nothing kept there is nothing to ask about.
    nonisolated private static let minting = NSLock()

    nonisolated static func mintToken() -> String {
        UUID().uuidString + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }
}
