import Foundation
import KiteloopCore
import os.log

/// The runs area of the control API: which handler answers each route.
@MainActor
struct RunEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .listRuns, .runStatus, .runResult, .runEvents, .runLog:
            return await read(route, req)
        default:
            return await command(route, req)
        }
    }

    private func read(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .listRuns:
            return server.listRuns(project: req.query["project"], limit: req.query["limit"])
        case .runStatus(let runID): return await server.runStatus(runId: runID)
        case .runResult(let runID): return await server.runResult(runId: runID)
        case .runEvents(let runID): return server.runEvents(runId: runID)
        case .runLog(let runID): return server.runLog(runId: runID, limit: req.query["limit"])
        default: return KiteloopControlServer.notThisArea(route)
        }
    }

    private func command(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .startRun: return await server.startRun(body: req.body)
        case .approveRun(let runID): return await server.approveRun(runId: runID, body: req.body)
        case .cancelRun(let runID): return await server.cancelRun(runId: runID)
        case .steerRun(let runID): return server.steerRun(runId: runID, body: req.body)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }
}

/// Starting, following, approving, cancelling and steering a run.
extension KiteloopControlServer {
    // MARK: - Run lifecycle

    /// Every run this server knows of, newest first: the ones this process
    /// started, plus what earlier processes wrote down. `historical` tells them
    /// apart — where a row was answered from, not whether its run has ended: a
    /// run that ended in this session says how it ended too.
    ///
    /// `?project=` narrows to one project and `?limit=` bounds the history, as on
    /// the other listings — without them a driver watching one project pays for
    /// months of every project's history on every poll.
    ///
    /// Two things differ from `listGrooming`, deliberately. A run record outlives
    /// its project being open, so a project that is **not** open is answered from
    /// the records rather than refused with a 409 — the run happened, and closing a
    /// tab doesn't unhappen it. And `limit` bounds only the historical rows: what
    /// this process is tracking is what a driver polls for, so the default can
    /// never hide a live run behind a page of finished ones.
    func listRuns(project: String?, limit: String?) -> HTTPServer.Response {
        guard let limit = Self.parseHistoryLimit(limit) else {
            return .error("\"limit\" must be an integer in \(Self.historyLimitRange)", status: 400)
        }
        let matches = projectMatcher(project)
        var listed = runs.values.filter { matches($0.projectID) }.map { ($0.startedAt, liveListing($0)) }
        // Records for runs this process is tracking are the stale copy of what is
        // above them — skip those, list the rest. `newestFirst` is already the
        // order `limit` pages, so the cap keeps the newest history rather than an
        // arbitrary slice of it.
        let history = (runRecords?.newestFirst ?? [])
            .filter { runs[$0.runId] == nil && matches($0.projectID) }
            .prefix(limit)
        listed += history.map { ($0.startedAt, Self.historicalListing($0)) }
        return .json(["runs": listed.sorted { $0.0 > $1.0 }.map(\.1)])
    }

    /// One run this process is tracking, as the listing reports it.
    private func liveListing(_ run: RunInfo) -> [String: Any] {
        let entry = registry.entries[run.projectID]
        let projectURL = entry?.session.project.rootURL ?? URL(fileURLWithPath: run.projectID)
        var listing: [String: Any] = [
            "runId": run.runId,
            "item": run.itemId,
            "title": run.title,
            "project": projectURL.lastPathComponent,
            "startedAt": Self.iso.string(from: run.startedAt),
            // A closed project can't be inspected, so its runs read "unknown".
            "state": entry.map { runState(run: run, entry: $0) } ?? "unknown",
            "historical": false
        ]
        // The workflow this run is, when that is known — what its transcript
        // directory and its metric record are keyed by, and the only way to
        // join an `auto-…` run to either.
        if let execution = run.reportedExecutionID { listing["executionId"] = execution }
        // What it has spent, and against what — the meter a headless
        // driver has to pace itself by, since the only other place the
        // figure appears is the Autopilot panel nobody is watching.
        listing.merge(costFields(run: run, entry: entry)) { _, new in new }
        // How it ended, once it has — read off the record `finalizeEndedRuns`
        // wrote before this handler ran rather than re-derived here, so a run
        // reads the same whether or not the process that ran it is still up.
        // A run still working has no ending recorded and reaches none of it.
        if runEndings[run.runId] != nil, let ended = runRecords?.record(runId: run.runId) {
            listing.merge(Self.endingFields(ended)) { _, new in new }
        }
        return listing
    }

    /// One run only its record remembers, as the listing reports it.
    private static func historicalListing(_ record: PersistedRunRecord) -> [String: Any] {
        var listing: [String: Any] = [
            "runId": record.runId,
            "item": record.itemID,
            "title": record.title,
            "project": record.projectName,
            "startedAt": Self.iso.string(from: record.startedAt),
            "state": RunRecordReport.historicalState(record),
            "historical": true
        ]
        if let execution = record.executionID { listing["executionId"] = execution }
        listing.merge(RunRecordReport.recordCostFields(record)) { _, new in new }
        listing.merge(Self.endingFields(record)) { _, new in new }
        return listing
    }

    /// How a run ended, read off its durable record: when it ended, the outcome,
    /// why it ended that way (`outcome` alone puts a reviewer rejection, a cost
    /// overrun and a run nothing recorded an ending for in one column), how long
    /// it took and how the judge scored it. The one emitter of the five — both
    /// halves of `GET /v1/runs`, and a historical `/result` — so a run reads the
    /// same however it is asked for. Absent, never null, when the record holds
    /// none.
    private static func endingFields(_ record: PersistedRunRecord) -> [String: Any] {
        var fields: [String: Any] = [:]
        fields.merge(endedAtField(record)) { _, new in new }
        if let outcome = RunRecordReport.reportedOutcome(record) { fields["outcome"] = outcome }
        if let reason = record.reason { fields["reason"] = reason }
        if let duration = record.durationSec { fields["durationSec"] = duration }
        if let score = record.qualityScore {
            fields["qualityScore"] = score
            if let dims = record.judgeDimensions { fields["judgeDimensions"] = dims }
        } else if let unavailable = record.judgeUnavailable {
            fields["judgeUnavailable"] = unavailable
        }
        return fields
    }

    /// When the run reached its ending, read off its durable record wherever a
    /// readout reports an ending at all — the listing, a live `/result` and
    /// `/status`, and their historical counterparts — so one run reports the
    /// same instant however it is asked for, and a night read back the next
    /// morning lays against the app's logs without a restart first. Not
    /// derivable from `durationSec`: that measures the item, not the wall clock
    /// between `startedAt` and the close.
    ///
    /// Absent, not null, on a run that never reached an ending — an interrupted
    /// one by construction has no end time, and inventing one would put a number
    /// on a run nobody watched finish. Absent too when there is no record to
    /// read, which is the same answer for the same reason.
    private static func endedAtField(_ record: PersistedRunRecord?) -> [String: Any] {
        guard let endedAt = record?.endedAt else { return [:] }
        return ["endedAt": iso.string(from: endedAt)]
    }

    /// The one place a run is recorded, so `GET /v1/runs` and the per-run
    /// endpoints always see the same set.
    ///
    /// Also opens the run's durable record. That opening line is not a second
    /// finalization — it carries no ending — but it is the only thing that can
    /// tell a run the app died under from one this install never heard of: at the
    /// next launch an unclosed record reads `interrupted`, and an id with no
    /// record at all still 404s.
    /// First writer wins, so a run is opened once however many surfaces notice it.
    /// The one id two of them can both reach is a workflow execution: `POST
    /// /v1/runs` learns it by polling for it, and `adoptRun` is handed it the
    /// moment it exists, and which of the two arrives first is a matter of
    /// scheduling. Tracking it twice would append a second opening line and reset
    /// what the first had already recorded about the run.
    func track(_ info: RunInfo) {
        guard runs[info.runId] == nil else { return }
        runs[info.runId] = info
        runRecords?.upsert(PersistedRunRecord(
            runId: info.runId, projectID: info.projectID,
            itemID: info.itemId, title: info.title, startedAt: info.startedAt))
        // The opening line is what makes an unclosed record read `interrupted` at
        // the next launch, so this is where the thing that closes it starts: an
        // unattended night sees no request at all, and until this ran on a timer
        // every finished item's record held only the line written here.
        updateFinalizationTicker()
    }

    // MARK: - Runs this server didn't start

    /// Opens a run for the autonomous scheduler, which calls
    /// `BacklogAutopilot.start` directly and so reaches none of the tracking above.
    /// Returns the id the run is addressable by on every run surface.
    ///
    /// Recorded here rather than written by the scheduler so that a run record has
    /// one author: the ending is written by `closeRun` through the same
    /// `persist(run:entry:result:)` a control-API run ends through, and an
    /// unattended night reads back on the same terms as a driven one.
    ///
    /// The id is minted rather than the workflow's: the record is opened as the run
    /// begins, and no execution exists yet to name it after. Prefixed so a driver
    /// reading `GET /v1/runs` can see at a glance that nobody asked for this one.
    func openRun(projectID: String, itemID: String, title: String, startedAt: Date) -> String {
        let runId = "auto-\(UUID().uuidString.lowercased())"
        track(RunInfo(runId: runId, projectID: projectID, itemId: itemID, title: title,
                      startedAt: startedAt, startedHere: false))
        return runId
    }

    /// Records a run the Autopilot tab's Start button began, which reaches neither
    /// of the paths above: it calls `BacklogAutopilot.start` directly, so the run
    /// was in no `runs` entry, got no line in `control-runs.jsonl`, never appeared
    /// in `GET /v1/runs`, and could not afterwards be asked how it ended. Durable
    /// history that depends on which surface pressed start is history with holes
    /// in it, and nothing in it says which runs are missing.
    ///
    /// Adopted rather than opened: the workflow already exists by the time anyone
    /// can call this, so the run is addressable by its execution id like a
    /// control-API run. Whether that execution is a run of its own or a second
    /// name for one already open — the scheduler's, or the one `POST /v1/runs`
    /// started — is `adopt(_:)`'s question; either way, one run, one record.
    ///
    /// The ending needs no writer of its own. `finalizeEndedRuns()` closes any
    /// tracked run once the autopilot has a result for its item, and `MainWindow`
    /// asks for a pass as the run finishes so the record is closed then rather
    /// than at whatever request happens to arrive next.
    func adoptRun(projectID: String, itemID: String, title: String, executionID: String, startedAt: Date) {
        // A project the registry doesn't hold can never be inspected to close the
        // run, so opening a record for it would only mint an `interrupted` line at
        // the next launch.
        guard registry.entries[projectID] != nil else { return }
        adopt(RunInfo(runId: executionID, projectID: projectID, itemId: itemID,
                      title: title, startedAt: startedAt))
    }

    /// Closes a run `openRun` opened, now that the scheduler has seen it end.
    ///
    /// The ending itself still comes from `finalizeEndedRuns()` — the autopilot's
    /// own result, persisted the way every other ending is — rather than from
    /// whatever the caller believes happened. What this adds is the *timing*: an
    /// unattended night may see no HTTP request at all, and a record left open
    /// until one arrives reads `interrupted` at the next launch for a run that
    /// finished perfectly well.
    ///
    /// `execution` is the workflow execution the run turned out to be, when it got
    /// one. The item's charge is addressed by it, so a start refused before any
    /// workflow existed is reported with no cost rather than with an earlier
    /// attempt's.
    ///
    /// - Parameter didNotRunReason: the gate's own words, from a caller that has
    ///   already established that nothing ran — a pickup-gate refusal, almost
    ///   always. Given one, no finalization pass runs first: a refused start
    ///   returns before the autopilot clears its results, so that pass would
    ///   match the previous attempt's `ItemResult` by item id and close this
    ///   record with the earlier run's outcome, duration, branch and PR. Nil
    ///   leaves the pass its ending to find; either way the fallback below ends
    ///   the run `did-not-run`, never `blocked`: a refusal got stuck at nothing.
    func closeRun(_ runId: String, execution: String? = nil, didNotRunReason: String? = nil) async {
        if let execution { runs[runId]?.executionID = execution }
        // Skipped where the caller has said nothing ran, so no earlier attempt
        // at the same item can have its result taken for this run's.
        if didNotRunReason == nil { await finalizeEndedRuns() }
        noteExecutionID(of: runId)
        // Nothing recorded a result for it. Closed here rather than left open,
        // which would come back as `interrupted` — a claim about the app dying.
        guard let run = runs[runId], runEndings[runId] == nil,
              let entry = registry.entries[run.projectID] else { return }
        closeAsDidNotRun(run, entry: entry, reason: didNotRunReason)
    }

    /// The did-not-run ending itself, written without a finalization pass first:
    /// a refused start has no execution for that pass to inspect, and an idle
    /// autopilot reads to it as "nothing is driving this" — `cancelled`, which
    /// is a claim about a run that never existed.
    private func closeAsDidNotRun(_ run: RunInfo, entry: ControlSessionRegistry.Entry, reason: String?) {
        didNotRunIDs.insert(run.runId)
        let ending = BacklogAutopilot.ItemResult(
            id: run.itemId, title: run.title,
            outcome: .blocked(reason ?? "run ended without a recorded result"),
            duration: Date().timeIntervalSince(run.startedAt))
        runEndings[run.runId] = ending
        persist(run: run, entry: entry, result: ending)
    }

    /// How long a run request waits out a run still in flight before refusing.
    /// Long enough for the previous run's tail (the advisory quality judge is an
    /// LLM call), short enough that a driver isn't left holding a socket.
    #if DEBUG
    /// A `var` under DEBUG only, so a test can exercise the refusal without
    /// spending half a minute on it.
    static var busyWaitMilliseconds = 30_000
    #else
    static let busyWaitMilliseconds = 30_000
    #endif

    /// The previous run keeps the autopilot busy for a few seconds after its
    /// result reads "finished" — the advisory quality judge (an LLM call) and
    /// agent teardown run before the loop returns — so this waits that tail out
    /// rather than 409ing back-to-back requests (e.g. a marathon).
    ///
    /// Read from `inFlightRun()`, never from `status`: a status left non-idle by
    /// a run that never began (a cost cap firing before the first item) is not a
    /// run, and refusing every item against it left projects stuck until the app
    /// was restarted. When there really is one, the refusal names it — "still
    /// busy" with no run id is unfalsifiable from the outside.
    private func waitOutTail(_ autopilot: BacklogAutopilot) async -> InFlightRun? {
        var waitedMs = 0
        var inFlight = await autopilot.inFlightRun()
        while inFlight != nil, waitedMs < Self.busyWaitMilliseconds {
            try? await Task.sleep(nanoseconds: 500_000_000)
            waitedMs += 500
            inFlight = await autopilot.inFlightRun()
        }
        return inFlight
    }

    func startRun(body: Data) async -> HTTPServer.Response {
        let request: RunRequest
        switch RunRequest.parse(body) {
        case .success(let parsed): request = parsed
        case .failure(let invalid): return .error(invalid.message, status: 400)
        }
        let entry: ControlSessionRegistry.Entry
        switch entryAcceptingRuns(request.project) {
        case .value(let open): entry = open
        case .failure(let refusal): return refusal
        }
        let autopilot = entry.autopilot
        let items = entry.session.backlogViewModel.backlogFile?.sections.flatMap(\.items) ?? []
        // Every id is looked up before anything starts: a list with a typo in
        // it runs nothing, rather than everything but the item meant.
        if let unknown = request.firstUnknown(among: Set(items.map(\.id))) {
            return .error("No backlog item '\(unknown)' in this project", status: 404)
        }
        if let busy = await busyRefusal(entry) { return busy }
        // Nothing is running, so nothing may claim to be: a run request is one of
        // the two places a stale claim is put right (the other is opening the
        // project), and leaving it would keep the Autopilot tab's Start disabled.
        await autopilot.reconcileStatus(reason: "run requested")
        guard autopilot.workerAgentID != nil, autopilot.reviewerAgentID != nil else {
            return .error("Configure worker and reviewer agents in the Autopilot screen first", status: 409)
        }
        return await begin(request, entry: entry, backlog: items)
    }

    /// The open project a run was asked of, or the 409 for a hold it would
    /// start into. Both holds are "retry later", never 422: the item is fine,
    /// the moment is not.
    private func entryAcceptingRuns(_ project: String) -> StampStep<ControlSessionRegistry.Entry> {
        // The fleet gate, before anything else this could do. A driver on its
        // usual cadence would otherwise start a fresh run into a fleet that was
        // being drained for a restart, which is exactly how the hand-run idle
        // window kept closing.
        if fleet.isQuiesced {
            return .failure(.error(
                "The fleet is quiesced for a restart — no new runs are being accepted. "
                + "POST /v1/fleet/resume to lift the hold, or GET /v1/fleet/quiesce to see it.",
                status: 409
            ))
        }
        guard let entry = registry.entry(forProject: project) else {
            return .failure(.error("Project not open in Kiteloop: \(project)", status: 409))
        }
        // The project's own hold, named the same way the fleet-wide one just was
        // above. Pausing is one act now — the fleet board's switch and a held
        // autopilot queue both read the same here — so a driver's usual cadence
        // cannot start a fresh run into a project it, or a person, just paused.
        if Self.isPaused(entry) {
            return .failure(.error(
                "This project is paused — no new runs are being accepted. "
                + "POST /v1/autopilot/resume to lift the hold, or GET /v1/projects to see it.",
                status: 409
            ))
        }
        return .value(entry)
    }

    /// The 409 for a project that is already doing what this request asks to
    /// begin, or nil when it is free.
    ///
    /// A start still in its pickup checks is refused at once: it has no run in
    /// flight to wait out, and it is asked about before anything else here
    /// touches the autopilot, so nothing about that first start changes. What
    /// blocks otherwise is another run, not a flag — see `waitOutTail`.
    private func busyRefusal(_ entry: ControlSessionRegistry.Entry) async -> HTTPServer.Response? {
        if let deciding = startsInChecks.refusal(project: entry.session.project.id) {
            return .error(deciding, status: 409)
        }
        if let inFlight = await waitOutTail(entry.autopilot) {
            return .error("Autopilot is still busy for this project — \(inFlight.summary)", status: 409)
        }
        return nil
    }

    /// Hands the autopilot what was asked for and answers with what it
    /// decided: the execution it created, or the refusal that means there is
    /// none. Every check about the request and the moment is behind it.
    private func begin(_ request: RunRequest, entry: ControlSessionRegistry.Entry,
                       backlog items: [BacklogItem]) async -> HTTPServer.Response {
        let autopilot = entry.autopilot
        // Claimed with nothing suspending before the start is asked for, and
        // held until it is decided: two requests that both got this far — each
        // waited out the same run's tail — are told apart here, and the second
        // is refused rather than entering the start the first is still in.
        let projectID = entry.session.project.id
        if let deciding = startsInChecks.claim(project: projectID, items: request.ids) {
            return .error(deciding, status: 409)
        }
        defer { startsInChecks.release(project: projectID) }
        // Stamped before the queue moves, not after the execution id arrives a few
        // seconds later: `GET /v1/runs/{id}/log` slices the autopilot's log by this
        // instant, and the opening lines ("Executing: …", the cost-cap line) are
        // written in that gap.
        let startedAt = Date()
        let priorAttempt = autopilot.lastStartOutcome?.attempt ?? 0
        autopilot.selectedItemIDs = Set(request.ids)
        // A list's order rides beside the selection, which is a set and cannot
        // carry it. A single item hands over none and starts as it always did.
        autopilot.requestedOrder = request.requestedOrder
        // Asked for and waited on in that order with nothing suspending in
        // between: the wait is registered before the start has run a line, so
        // its decision cannot land unobserved.
        Task { await autopilot.start() }

        // Held until the autopilot has decided — an execution exists, or there
        // will not be one — and for no particular length of time. This used to
        // look for four seconds and then answer "accepted and spinning up" with
        // no id, which left a driver to find out by other means whether the run
        // existed; the pickup gates on a large tree, and the base check behind
        // them, routinely decide later than any window worth holding a guess to.
        switch await autopilot.awaitStartDecision(afterAttempt: priorAttempt) {
        case .started(let runId):
            let inFlight = await autopilot.inFlightRun()?.itemID
            return runStarted(runId: runId, request: request, inFlight: inFlight, backlog: items,
                              projectID: entry.session.project.id, startedAt: startedAt)

        case .refused(let outcome):
            return .error("Run did not start: \(outcome.detail)", status: Self.httpStatus(for: outcome))
        }
    }

    /// The 202: the run is tracked under the item its execution belongs to, and
    /// the reply names that item.
    ///
    /// For a single item that is the item asked for. For a list it is the item
    /// in flight — the first in the order that the pickup gates let through,
    /// which is the first id unless a gate turned that one away — and `items`
    /// echoes the order that was posted. The items behind it get executions of
    /// their own as the run reaches them; `GET /v1/runs` lists each.
    private func runStarted(runId: String, request: RunRequest, inFlight: String?, backlog: [BacklogItem],
                            projectID: String, startedAt: Date) -> HTTPServer.Response {
        let itemID = inFlight.flatMap { request.ids.contains($0) ? $0 : nil } ?? request.ids[0]
        let title = backlog.first { $0.id == itemID }?.title ?? itemID
        track(RunInfo(runId: runId, projectID: projectID, itemId: itemID, title: title, startedAt: startedAt))
        var reply: [String: Any] = ["runId": runId, "item": itemID, "title": title, "status": "running"]
        if let order = request.requestedOrder { reply["items"] = order }
        return .json(reply, status: 202)
    }

    /// What a refused start is worth as HTTP.
    ///
    /// 422 stays what it has always meant here: the pickup gates refusing *this
    /// item* — ungroomed, not ready, retired, not grounded, wrong status — which
    /// stays true until somebody re-grooms it. A driver reads 422 as permanent
    /// and drops the item from its rotation, which is right for those and wrong
    /// for everything else. A spent daily budget, a project without agent
    /// sessions, a run already in flight: all conditions of the moment, and the
    /// caller should come back rather than write the item off.
    static func httpStatus(for outcome: StartOutcome) -> Int {
        switch outcome.refusal {
        case .noRunnableItems: return 422
        default: return 409
        }
    }

    func runStatus(runId: String) async -> HTTPServer.Response {
        guard let run = runs[runId], let entry = registry.entries[run.projectID] else {
            guard let record = runRecords?.record(runId: runId) else {
                return .error("Unknown run: \(runId)", status: 404)
            }
            // Nothing is polling any more, so there is nothing live to report:
            // the same closing readout `/result` gives, with an empty event list.
            // Bus history isn't durable and this endpoint has never claimed to
            // hold more than the last 20 events.
            var body = historicalBody(record)
            body["events"] = [[String: Any]]()
            if let entry = registry.entries[record.projectID] {
                body["autopilot"] = Self.statusLabel(entry.autopilot.status)
            }
            return .json(body)
        }
        let exec = await entry.session.orchestrator.workflowEngine.execution(id: runId)
        let backlogStatus = itemStatus(entry: entry, itemId: run.itemId)
        let events = await entry.session.orchestrator.eventBus.recentEvents()
            .filter { $0.payload["executionID"] == runId }
            .suffix(20)
            .map { event -> [String: Any] in
                ["ts": Self.iso.string(from: event.timestamp), "type": event.type.rawValue, "source": event.source]
            }

        var body: [String: Any] = [
            "runId": runId,
            "item": run.itemId,
            "title": run.title,
            "startedAt": Self.iso.string(from: run.startedAt),
            "autopilot": Self.statusLabel(entry.autopilot.status),
            "itemStatus": backlogStatus,
            "events": Array(events),
            "historical": false
        ]
        // Absent, not null, on a run that never got an execution — see `liveRunFields`.
        if let execution = run.reportedExecutionID { body["executionId"] = execution }
        // And when the run this endpoint is being polled about has already ended,
        // the instant it did — a poll loop sitting here reads it off the record
        // the run was closed with rather than waiting for a restart to be told.
        // A run still working has an open record and reaches none of it.
        body.merge(Self.endedAtField(runRecords?.record(runId: runId))) { _, new in new }
        if let exec {
            body["currentNode"] = exec.currentNode
            body["executionStatus"] = exec.status.rawValue
        }
        if let question = approvalQuestion(entry: entry, runId: runId) { body["approvalQuestion"] = question }
        return .json(body)
    }

    func runResult(runId: String) async -> HTTPServer.Response {
        guard let run = runs[runId], let entry = registry.entries[run.projectID] else {
            guard let record = runRecords?.record(runId: runId) else {
                return .error("Unknown run: \(runId)", status: 404)
            }
            // 200, not 202: there is nothing left to wait for. A poll loop sitting
            // on this endpoint across a restart has to be released, not parked
            // forever on a run no process is driving.
            return .json(historicalBody(record))
        }
        let backlogStatus = itemStatus(entry: entry, itemId: run.itemId)

        // The ending the record was closed with, not the autopilot's live results:
        // those are cleared at the start of the next run, and a finished run has to
        // keep answering for itself after that.
        if let result = runEndings[runId] {
            return .json(finishedRunBody(run: run, entry: entry, result: result, backlogStatus: backlogStatus))
        }

        // Still open → working, or paused at the human approval gate.
        var body: [String: Any] = [
            "runId": runId,
            "item": run.itemId,
            "title": run.title,
            "startedAt": Self.iso.string(from: run.startedAt),
            "state": runState(run: run, entry: entry),
            "itemStatus": backlogStatus,
            "historical": false
        ]
        // Spend so far, and the execution it is: the 202 is what a poll loop
        // sits on, so this is where both are read from most.
        body.merge(liveRunFields(run: run, entry: entry)) { _, new in new }
        if let question = approvalQuestion(entry: entry, runId: runId) { body["approvalQuestion"] = question }
        return .json(body, status: 202)
    }

    /// The 200 for a run this process finished and is still tracking. Deliberately
    /// the same shape as `historicalBody`, plus what only a live run can say — the
    /// two are what a driver polling across a restart reads in turn.
    private func finishedRunBody(run: RunInfo, entry: ControlSessionRegistry.Entry,
                                 result: BacklogAutopilot.ItemResult, backlogStatus: String) -> [String: Any] {
        var body: [String: Any] = [
            "runId": run.runId,
            "item": run.itemId,
            "title": run.title,
            // What `durationSec` is measured from, and the only thing that
            // places the run in time — a driver holding a runId would
            // otherwise have to list every run to tell last night's from
            // last month's.
            "startedAt": Self.iso.string(from: run.startedAt),
            "state": "finished",
            "outcome": didNotRunIDs.contains(run.runId) ? "did_not_run" : Self.outcomeLabel(result.settledOutcome),
            "durationSec": Int(result.duration),
            "itemStatus": backlogStatus,
            "historical": false
        ]
        // The other end of the bracket, taken off the record this run was closed
        // with rather than from the clock now — the same instant the readout
        // after a restart reports, from the same place. See `endedAtField`.
        body.merge(Self.endedAtField(runRecords?.record(runId: run.runId))) { _, new in new }
        if case .blocked(let reason) = result.outcome { body["reason"] = reason }
        // What the run finally cost, against the ceiling it was measured
        // against, and which execution it turned out to be — the same fields
        // `GET /v1/runs` carries, so a driver can compare the forecast it
        // paced itself by with the bill, and reach the transcript.
        body.merge(liveRunFields(run: run, entry: entry)) { _, new in new }
        if let branch = result.branch { body["branch"] = branch }
        // Only when the run approved the item itself. Absent is the ordinary
        // case and means nobody has approved it *here* — a driver polling a
        // `done` run would otherwise have no way to tell the setting's
        // acceptance from a person's.
        if let approval = result.approval { body["approval"] = approval.rawValue }
        body.merge(RunRecordReport.mergeFields(merged: result.merged, commit: result.mergeCommit)) { _, new in new }
        // Only when one was opened. A run that skipped the PR says why in
        // the item's Notes, which is where a reason belongs — a `null` here
        // would tell a driver nothing it could act on.
        if let pr = result.pullRequestURL { body["pullRequestUrl"] = pr }
        body.merge(metricFields(run: run, entry: entry)) { _, new in new }
        return body
    }

    /// A run's coarse lifecycle state: a closed record is `finished`; an open one
    /// is either paused at a human gate or still working.
    func runState(run: RunInfo, entry: ControlSessionRegistry.Entry) -> String {
        if runEndings[run.runId] != nil { return "finished" }
        let awaiting = approvalQuestion(entry: entry, runId: run.runId) != nil
            || itemStatus(entry: entry, itemId: run.itemId) == BacklogItemStatus.awaitingApproval.rawValue
        return awaiting ? "awaiting_approval" : "running"
    }

    /// Tracked runs still open — working or paused at the human gate. Runs whose
    /// project has since been closed read `unknown` in `GET /v1/runs` and are not
    /// counted here: nothing is driving them any more.
    var activeRunCount: Int {
        runs.values.filter { registry.entries[$0.projectID] != nil && runEndings[$0.runId] == nil }.count
    }

    /// Closes every tracked run that has ended, and is the only thing that does.
    /// Called once per request, before any handler reads a run — and, while
    /// anything it holds is still open, every `finalizationInterval` whether or
    /// not a request ever arrives.
    ///
    /// The question it asks of each open run is "is anything still driving this?",
    /// which is what makes it whole: a run left behind by an ending nobody thought
    /// to handle — cancelled, stalled, timed out, or an app-side session that died
    /// under it — closes here just the same, because the answer is no.
    ///
    /// Closing keeps the outcome, so `GET /v1/runs/{id}/result` still answers for a
    /// finished run long after the autopilot has cleared its own in-memory results
    /// for the next one. That clearing is why deriving `finished` from those results
    /// wasn't enough: runs that had merged days earlier read `running` again.
    func finalizeEndedRuns() async {
        snapshotLiveCosts()
        for (runId, run) in runs {
            // A closed project can't be inspected. Its runs read `unknown` and are
            // counted as neither open nor finished, as they were before.
            guard let entry = registry.entries[run.projectID] else { continue }
            // The autopilot's own result is the best ending there is. While the run
            // still owns the autopilot this is re-read rather than frozen: the
            // quality judge attaches its score seconds after the item lands.
            if let result = endingResult(run: run, entry: entry),
               runEndings[runId] == nil || isWorking(entry: entry, runId: runId) {
                runEndings[runId] = result
                persist(run: run, entry: entry, result: result)
                continue
            }
            guard runEndings[runId] == nil else { continue }
            if let ending = await endingWithoutResult(run: run, entry: entry) {
                runEndings[runId] = ending
                persist(run: run, entry: entry, result: ending)
            }
        }
        sweepEndedRuns()
        // Whatever this pass just closed, the ticker only has work while some run
        // is still open — so the pass that empties the set is also what stops it.
        updateFinalizationTicker()
    }

    /// How many ended runs stay in memory once they have closed — the live half's
    /// bound, and the in-memory counterpart of the durable half's
    /// `RunRecordStore.retentionLimit`.
    ///
    /// It needs one because `GET /v1/runs` deliberately lists every run this
    /// process is tracking regardless of `limit`, so that a default page of
    /// finished work can never hide a live run: without a bound here, an app left
    /// up for a week — the way this one is meant to be left — answers every poll
    /// with every run it has ever tracked, and the same map is walked in full on
    /// every finalization pass besides. Smaller than the durable limit because
    /// this half is the one nothing pages and everything re-emits: a night is a
    /// few dozen runs, so 50 keeps whatever a driver is still plausibly polling
    /// about live, and older work is listed from its record instead — the same
    /// rows, carrying `historical`.
    static let endedRunRetentionLimit = 50

    /// Drops the ended runs this process no longer needs to hold, keeping the
    /// `endedRunRetentionLimit` most recently started of them. Called where the
    /// finalization pass ends, because that pass is the only thing that makes a
    /// run ended.
    ///
    /// Only a run `runRecords` holds a record for is swept: that record is what
    /// answers for it afterwards — `historicalBody` for `/result`, the listing's
    /// history half for `GET /v1/runs` — so a run without one would lose its only
    /// copy. An open run is never swept however much finished work sits behind
    /// it in the map: reporting exactly those is what the live half is for.
    private func sweepEndedRuns() {
        let ended = runs.values.filter {
            runEndings[$0.runId] != nil && runRecords?.record(runId: $0.runId) != nil
        }
        guard ended.count > Self.endedRunRetentionLimit else { return }
        let sorted = ended.sorted { $0.startedAt > $1.startedAt }
        for run in sorted.dropFirst(Self.endedRunRetentionLimit) {
            runs[run.runId] = nil
            runEndings[run.runId] = nil
            didNotRunIDs.remove(run.runId)
        }
    }

    /// The autopilot result that is *this* run's ending.
    ///
    /// Addressed by execution id, the way `costFields` addresses the charge: an
    /// item that runs twice in one session (rejected, returned to `ready`, run
    /// again) leaves two entries in one result list, both keyed by the item id,
    /// and matching on that alone closed whichever record was still open with the
    /// later run's outcome, duration, branch and PR URL. A record closes when a
    /// request arrives or when the ticker's pass comes round, so the window where
    /// the first record is still open when the second run lands is narrow on an
    /// unattended night rather than the whole night — and still a window.
    ///
    /// The item-id match survives as a fallback for results carrying no execution
    /// id — those already in memory when this shipped, and the error path that
    /// never got one — so nothing is stranded open. A result stamped with a
    /// *different* execution is that run's ending and is passed over.
    private func endingResult(
        run: RunInfo, entry: ControlSessionRegistry.Entry
    ) -> BacklogAutopilot.ItemResult? {
        let results = entry.autopilot.results
        // Nothing identifies this run yet — a scheduler-opened one before
        // `closeRun` reports its execution. The item id is all there is, as it
        // always was.
        guard let execution = run.reportedExecutionID else {
            return results.last(where: { $0.id == run.itemId })
        }
        return results.last(where: { $0.executionID == execution })
            ?? results.last(where: { $0.id == run.itemId && $0.executionID == nil })
    }

    /// The last finalization pass a closing project gets, called by
    /// `ControlSessionRegistry.unregister` before the entry goes.
    ///
    /// A run does not need the app to die to be stranded — closing its tab was
    /// enough. `finalizeEndedRuns()` can only close a run whose project it can
    /// still inspect, so after the entry is dropped that run's record stays open
    /// for ever and the next launch reads it as `interrupted`: the store's word
    /// for "the app died under it", said about work that may have merged and
    /// opened a PR.
    ///
    /// It is the ordinary pass, not a special ending: a run that genuinely had
    /// not ended is left open here, because it really is being interrupted.
    func finalizeRunsBeforeProjectCloses() async {
        await finalizeEndedRuns()
    }

    /// The pass the ticker runs, and the one anything else can ask for without
    /// making a request. Same body as every other trigger: a run that has ended
    /// is closed with the ending it reached, and one still going is left open.
    func finalizeOpenRuns() async {
        await finalizeEndedRuns()
    }

    /// Starts or stops the repeating pass, from the one question that decides it:
    /// is any tracked run still open?
    ///
    /// Called where a run is opened and at the end of every finalization pass, so
    /// the ticker exists exactly while there is something for it to close. It is
    /// deliberately not tied to `start(port:)`/`stop()` — for the reason the
    /// `registry.finalizeRuns` wiring in `init` already gives, a server switched
    /// off in Settings still holds the runs it began, and those records still
    /// have to close.
    private func updateFinalizationTicker() {
        guard activeRunCount > 0 else {
            finalizationTicker?.cancel()
            finalizationTicker = nil
            return
        }
        guard finalizationTicker == nil else { return }
        finalizationTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.finalizationInterval * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                // Which cancels this very task once the last open run has closed,
                // so the loop ends here rather than on the next iteration's check.
                await self.finalizeOpenRuns()
            }
        }
    }

    /// The last finalization pass of all, called by `AppDelegate` as an orderly
    /// quit is answered.
    ///
    /// The ticker closes what has ended within a `finalizationInterval` of its
    /// ending, so what is left here is the interval itself: an item that lands in
    /// the seconds before the app is quit, whose pass never comes. The quit is the
    /// last moment anything can still inspect the project the run belongs to, so
    /// it is the last chance to say how the run actually ended — and the next
    /// launch would otherwise read a run that merged, and may have opened a PR, as
    /// `interrupted`.
    ///
    /// The ordinary pass, not a special ending, on the same terms as
    /// `finalizeRunsBeforeProjectCloses()`: a run that genuinely had not ended is
    /// left open, because it really is being interrupted. Crash and force quit
    /// reach nothing here at all, and are correctly left to that reading.
    func finalizeRunsAtQuit() async {
        await finalizeEndedRuns()
        // A card nobody answered dies with the app: say so in the log.
        ConfigChangeEndpoints(server: self).abandonWaiting()
    }

    /// Writes the ending down, where it outlives the app. Called from
    /// `finalizeEndedRuns` and nowhere else, so every exit path that route
    /// already covers — cancelled, stalled, timed out, finished, or a session
    /// that died under the run — is persisted on the same terms, and there is
    /// exactly one writer of a terminal record.
    ///
    /// Re-derived rather than frozen while the run still owns its autopilot: the
    /// quality judge attaches its score seconds after the item lands. The store
    /// drops a record identical to the one it holds, so a poll loop over a
    /// settled run writes nothing.
    private func persist(run: RunInfo, entry: ControlSessionRegistry.Entry, result: BacklogAutopilot.ItemResult) {
        guard let runRecords else { return }
        var record = runRecords.record(runId: run.runId)
            ?? PersistedRunRecord(runId: run.runId, projectID: run.projectID,
                                  itemID: run.itemId, title: run.title, startedAt: run.startedAt)
        // First close wins: a later pass adds the judge's verdict, it does not
        // re-date the ending.
        record.endedAt = record.endedAt ?? Date()
        // `closeRun`'s fallback marks its own runs: the item never reached an
        // ending of its own, so `.blocked` — the only vocabulary a synthetic
        // `ItemResult` here can carry — would misreport a refusal that spent
        // nothing as a run that got stuck.
        record.outcome = didNotRunIDs.contains(run.runId) ? .didNotRun : Self.persistedOutcome(result.settledOutcome)
        record.durationSec = Int(result.duration)
        record.itemStatus = itemStatus(entry: entry, itemId: run.itemId)
        if case .blocked(let reason) = result.outcome { record.reason = reason }
        record.branch = result.branch
        record.pullRequestURL = result.pullRequestURL
        // Who cleared the gate, when the run cleared it itself. This is the only
        // copy that survives a restart, and "done" without it cannot be told
        // from work a person accepted.
        record.approval = result.approval?.rawValue
        record.merged = result.merged
        record.mergeCommit = result.mergeCommit
        // Same first-close-wins treatment as `endedAt`, so a later judge pass
        // cannot rewrite which execution the run was. A record still holding nil
        // is not "won" — the id simply wasn't known yet, and a scheduler-opened
        // run only learns it at `closeRun`.
        record.executionID = record.executionID ?? run.reportedExecutionID

        let cost = costFields(run: run, entry: entry)
        record.costUSD = cost["costUSD"] as? Double
        record.costCapUSD = cost["costCapUSD"] as? Double
        record.predictionSource = cost["predictionSource"] as? String

        if let metric = Self.metric(of: run, entry: entry) {
            record.qualityScore = metric.qualityScore
            record.judgeDimensions = metric.qualityScore != nil ? metric.judgeDimensions : nil
            record.judgeUnavailable = metric.qualityScore == nil ? metric.judgeUnavailableReason : nil
            RunRecordReport.copyVerdict(metric.verify, onto: &record)
        }
        runRecords.upsert(record)
    }

    /// Writes down which workflow execution a run turned out to be, for the one
    /// case `persist` cannot reach: a scheduler-opened run whose record was
    /// already closed by a poll landing in the gap between its result and
    /// `closeRun`. The execution id arrives after that closing, and `persist`
    /// deliberately does not re-derive a record it has finished with.
    ///
    /// Not an ending, so it does not go through `persist` and cannot invent one:
    /// it fills a field that was empty and writes nothing otherwise.
    private func noteExecutionID(of runId: String) {
        guard let runRecords, let execution = runs[runId]?.reportedExecutionID,
              var record = runRecords.record(runId: runId), record.executionID == nil else { return }
        record.executionID = execution
        runRecords.upsert(record)
    }

    // MARK: - Runs this process is not running

    /// The readout for a run answered from its durable record rather than from
    /// anything live — finished before the app restarted, interrupted by one, or
    /// belonging to a project that has since been closed.
    ///
    /// Deliberately the same shape as the live `/result` body, minus what only a
    /// live run can say. `historical` is the flag a driver branches on.
    private func historicalBody(_ record: PersistedRunRecord) -> [String: Any] {
        var body: [String: Any] = [
            "runId": record.runId,
            "item": record.itemID,
            "title": record.title,
            // The record's own start, in the spelling `GET /v1/runs` uses. A
            // durable record read back after a restart reports `durationSec`
            // with nothing to anchor it to otherwise.
            "startedAt": Self.iso.string(from: record.startedAt),
            "state": RunRecordReport.historicalState(record),
            "itemStatus": historicalItemStatus(record),
            "historical": true
        ]
        // Absent, not null, on a record written before the field existed and on a
        // run that never got an execution — the same rule the cost fields follow,
        // for the same reason: an invented id would point at a transcript that
        // isn't there.
        if let execution = record.executionID { body["executionId"] = execution }
        body.merge(Self.endingFields(record)) { _, new in new }
        if let branch = record.branch { body["branch"] = branch }
        if let pr = record.pullRequestURL { body["pullRequestUrl"] = pr }
        // The same rule as the live reading above: present only when the run
        // itself approved the item, so a night read back the next morning still
        // says which of its `done` runs nobody looked at.
        if let approval = record.approval { body["approval"] = approval }
        body.merge(RunRecordReport.mergeFields(merged: record.merged, commit: record.mergeCommit)) { _, new in new }
        body.merge(RunRecordReport.recordCostFields(record)) { _, new in new }
        body.merge(RunRecordReport.verifyFields(record)) { _, new in new }
        return body
    }

    /// How a run ended when the autopilot recorded no result for it — cancelled
    /// from under it, or a run whose session died mid-workflow. `nil` while the run
    /// is still genuinely open.
    private func endingWithoutResult(
        run: RunInfo,
        entry: ControlSessionRegistry.Entry
    ) async -> BacklogAutopilot.ItemResult? {
        // Still the autopilot's current work? Then it is executing, whatever the
        // item and the execution say: an item is marked `blocked` or `done` well
        // before the run around it has finished tearing down and recording itself.
        guard !isWorking(entry: entry, runId: run.runId) else { return nil }

        func ending(_ outcome: BacklogAutopilot.ItemResult.Outcome) -> BacklogAutopilot.ItemResult {
            BacklogAutopilot.ItemResult(
                id: run.itemId,
                title: run.title,
                outcome: outcome,
                duration: Date().timeIntervalSince(run.startedAt)
            )
        }

        // The item is the app's own record of whether work is still happening —
        // autopilot moves it out of the working stages on every ending, including
        // the ones that record no result. An item that can't be read (deleted, or a
        // backlog that never loaded) is not evidence either way, so it says nothing.
        let status = itemFor(entry: entry, itemId: run.itemId)?.status
        switch status {
        case .done: return ending(.done)
        case .blocked: return ending(.blocked("run ended with the item blocked"))
        case .ready, .draft: return ending(.cancelled)
        case .active, .inReview, .awaitingApproval, nil: break
        }

        // The item still reads as work in progress, so ask the workflow. A settled
        // execution is over even when the item hasn't caught up — the cancel case,
        // where the workflow is cancelled up front and autopilot only unwinds the
        // item a poll or two later.
        guard let exec = await entry.session.orchestrator.workflowEngine.execution(id: run.runId),
              exec.status.isTerminal else { return nil }
        switch exec.status {
        case .cancelled: return ending(.cancelled)
        case .timedOut: return ending(.blocked("workflow timed out"))
        case .failed: return ending(.blocked("workflow failed"))
        default:
            // Completed, but nothing recorded the item: the run around the
            // workflow didn't survive to write its result. Report where the item
            // stands rather than assuming the work was accepted.
            return status == .awaitingApproval
                ? ending(.awaitingApproval)
                : ending(.blocked("run ended without a recorded result"))
        }
    }

    // MARK: - Live monitoring (SSE)

    func runEvents(runId: String) -> HTTPServer.Response {
        guard let run = runs[runId], let entry = registry.entries[run.projectID] else {
            return notLive(runId, "the event bus it was streamed from is gone; read GET /v1/runs/\(runId)/result")
        }
        let bus = entry.session.orchestrator.eventBus
        // A run can go minutes between events, so ping every 15s: clients (and any
        // proxy in between) see traffic instead of assuming a dead stream.
        return .sse(keepAlive: 15) { writer in
            // Backfill this run's history first; if it already ended, close.
            if await Self.backfill(runId, from: bus, to: writer) { return }
            let consumerID = "__control_sse_\(runId)_\(UUID().uuidString)__"
            await Self.follow(runId, as: consumerID, on: bus, to: writer)
        }
    }

    /// Sends what the bus still remembers of the run; true when that history
    /// already holds its ending, so there is nothing left to follow.
    static func backfill(_ runId: String, from bus: EventBus, to writer: HTTPServer.SSEWriter) async -> Bool {
        var sawTerminal = false
        for event in await bus.recentEvents() where event.payload["executionID"] == runId {
            writer.send(eventJSON(event))
            if isTerminal(event.type) { sawTerminal = true }
        }
        return sawTerminal
    }

    /// Sends the run's events as they happen, until it ends or the client
    /// hangs up. `consumerID` is the name the bus knows this stream by.
    static func follow(_ runId: String, as consumerID: String, on bus: EventBus,
                       to writer: HTTPServer.SSEWriter) async {
        let stream = await bus.subscribe(agentID: consumerID, types: Set(KiteloopEvent.EventType.allCases))
        // A run can be quiet for minutes, so this parks here between events.
        // A client that hangs up cancels this task, which ends the iteration
        // and drops the subscription below — otherwise the bus would keep
        // fanning every event out to a stream nobody is reading.
        for await event in stream {
            if writer.isClosed { break }
            guard event.payload["executionID"] == runId else { continue }
            writer.send(eventJSON(event))
            if isTerminal(event.type) { break }
        }
        await bus.unsubscribe(agentID: consumerID)
    }

    // MARK: - Cancellation

    /// Abandon a run that is still in flight — the missing counterpart to
    /// `POST /v1/runs`: until now a driver could start a run headlessly but had to
    /// reach for the Autopilot tab's stop button to get out of one gone wrong.
    ///
    /// Three things happen, in order: the agent holding the current node is
    /// interrupted (cancelling the execution alone leaves its CLI subprocess
    /// streaming — and billing — against a workflow nobody is waiting on), the
    /// execution is cancelled, and the project's queue is stopped so autopilot
    /// doesn't march straight on to the next item. The agent is interrupted rather
    /// than stopped so its session survives and the next run can start without a
    /// human reopening the chat.
    ///
    /// Answers **202**: autopilot notices the cancellation on its next poll (~2s),
    /// and only then puts the item back to `ready` and records the `cancelled`
    /// result. Poll `GET /v1/runs/{runId}/result` for the unwound state.
    func cancelRun(runId: String) async -> HTTPServer.Response {
        guard let run = runs[runId], let entry = registry.entries[run.projectID] else {
            return notLive(runId, "there is nothing left to cancel")
        }
        // A finished run has nothing left to cancel — its item has already landed
        // (done, blocked, or waiting at its human gate, which is `approve`'s job).
        guard runState(run: run, entry: entry) != "finished" else {
            return .error("Run \(runId) has already finished", status: 409)
        }
        let autopilot = entry.autopilot
        let orchestrator = entry.session.orchestrator
        if let agentID = await activeAgent(entry: entry, runId: runId) {
            orchestrator.interrupt(agentID: agentID)
        }
        await orchestrator.cancelWorkflow(executionID: runId)
        // Only halt the queue when this run is the one in flight: a stale runId must
        // not stop the item that has since taken its place.
        if autopilot.currentExecutionID == runId { autopilot.stop() }
        return .json([
            "runId": runId,
            "item": run.itemId,
            "title": run.title,
            "state": "cancelling",
            "autopilot": Self.statusLabel(autopilot.status)
        ], status: 202)
    }

    /// The agent actually holding this run's turn — worker or reviewer, depending on
    /// the node the execution sits on. `nil` once it reaches a terminal node (nothing
    /// is streaming) or if the execution is already gone.
    private func activeAgent(entry: ControlSessionRegistry.Entry, runId: String) async -> String? {
        guard let exec = await entry.session.orchestrator.workflowEngine.execution(id: runId) else { return nil }
        switch exec.currentNode {
        case "worker": return entry.autopilot.workerAgentID
        case "reviewer": return entry.autopilot.reviewerAgentID
        default: return nil
        }
    }

    // MARK: - Steering

    /// Hands the live run's worker a short note, delivered at its next turn
    /// boundary — the third option beside cancelling and waiting, which until now
    /// only the Autopilot tab's note field could reach.
    ///
    /// Everything the tab's control does is `BacklogAutopilot.steerWorker`, so
    /// that is what this calls: the sanitizing, the gate on there being a worker
    /// to reach, and the recording — run log, phase log and the item's `## Notes`
    /// — are the same for a note typed in the app and one posted here, and a
    /// second implementation of any of them would be a second set of rules to
    /// keep in step.
    ///
    /// Refusals are 409 rather than 400: the body was fine, the run was not in a
    /// state that could take it, and both of the states that refuse — the
    /// reviewer holding the run, the run being over — are things the caller can
    /// see change.
    func steerRun(runId: String, body: Data) -> HTTPServer.Response {
        guard let run = runs[runId], let entry = registry.entries[run.projectID] else {
            return notLive(runId, "a note can only be handed to a worker that is still running")
        }
        // The autopilot steers whatever it is executing, so a run that is no
        // longer the one in flight has to be refused here rather than there:
        // one project runs one item at a time, and a stale runId would otherwise
        // hand the note to whichever item has since taken its place.
        guard isWorking(entry: entry, runId: runId) else {
            return .error("Run \(runId) is no longer the run in flight for its project"
                          + " — it has no worker to hand a note to", status: 409)
        }
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let note = json["note"] as? String else {
            return .error("Body must include \"note\"", status: 400)
        }
        switch entry.autopilot.steerWorker(note) {
        case .sent(let delivered):
            return .json([
                "runId": runId,
                "item": run.itemId,
                "title": run.title,
                "state": "sent",
                // What was queued, not what was posted: an overlong note is
                // truncated rather than refused, and a caller that pasted 1,500
                // characters would otherwise have no way to tell.
                "note": delivered
            ])
        case .refused(let reason):
            return .error(reason, status: 409)
        }
    }

    // MARK: - Approval

    func approveRun(runId: String, body: Data) async -> HTTPServer.Response {
        guard let run = runs[runId], let entry = registry.entries[run.projectID] else {
            return gateLeftBehind(runId)
        }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        // An omitted verdict means yes, which is exactly why junk cannot fall
        // through to the default: `{"approve": "no"}` would approve the run its
        // sender meant to reject.
        let approved: Bool
        switch Self.boolField(json, "approve", alias: "approved") {
        case .absent: approved = true
        case .invalid(let key): return Self.invalidBool(key)
        case .value(let value): approved = value
        }
        let note = json["note"] as? String
        // A mid-workflow human-approval node takes priority.
        if let resolved = Self.resolveWorkflowGate(runId, approved: approved, note: note, in: entry) {
            return resolved
        }
        // Otherwise the backlog-item gate: autopilot finished, item awaiting sign-off.
        guard itemFor(entry: entry, itemId: run.itemId)?.status == .awaitingApproval else {
            return .error("Run \(runId) has no pending approval (workflow node or backlog item)", status: 409)
        }
        return await approveItem(entry: entry, itemId: run.itemId, approve: approved, reason: note, runId: runId)
    }

    /// The answer for a run no process is driving. A gate the run left behind
    /// is still resolvable — but through the item, not the run: this endpoint
    /// resolves whichever gate the *run* is holding, and such a run holds
    /// none. The item id is in the record, so name it.
    private func gateLeftBehind(_ runId: String) -> HTTPServer.Response {
        let item = runRecords?.record(runId: runId)?.itemID
        return notLive(runId, item.map {
            "resolve the item's gate with POST /v1/backlog/approve for item '\($0)'"
        } ?? "there is no gate left to resolve")
    }

    /// Answers the run's human-approval node when it is waiting at one; nil
    /// when the workflow holds no approval open for this run.
    private static func resolveWorkflowGate(_ runId: String, approved: Bool, note: String?,
                                            in entry: ControlSessionRegistry.Entry) -> HTTPServer.Response? {
        let orchestrator = entry.session.orchestrator
        guard orchestrator.pendingWorkflowApprovals.contains(where: { $0.executionID == runId }) else { return nil }
        orchestrator.resolveWorkflowApproval(executionID: runId, approved: approved, reason: note)
        return .json(["runId": runId, "gate": "workflow", "resolved": approved ? "approved" : "rejected"])
    }
}
