import Foundation
import KiteloopCore
import os.log

/// What a run's durable record says, in the fields the API reports: the
/// answers that need no live project, only the record.
enum RunRecordReport {
    /// `interrupted` for a run the app stopped under, `finished` for one that
    /// reached an ending, and `unknown` for a run still open in a record this
    /// process wrote — its project was closed out from under it, which is what
    /// `GET /v1/runs` has always called such a run.
    static func historicalState(_ record: PersistedRunRecord) -> String {
        switch record.outcome {
        case .interrupted: return "interrupted"
        case .some: return "finished"
        case nil: return "unknown"
        }
    }

    /// The outcome to report, which an interrupted run does not have: it was cut
    /// off before reaching one, and `state` already says so. Calling the
    /// interruption an outcome would put it in the same column as `blocked` for a
    /// driver counting how its queue went.
    static func reportedOutcome(_ record: PersistedRunRecord) -> String? {
        guard let outcome = record.outcome, reportableOutcomes.contains(outcome.rawValue) else { return nil }
        return outcome.rawValue
    }

    /// Every value `reportedOutcome` can return, for whoever declares the
    /// schemas — the run outcomes minus `interrupted`, which is withheld above.
    /// A schema listing fewer describes a body a driver can be handed and
    /// cannot validate; `did_not_run` was missing from three of them.
    nonisolated static let reportableOutcomes: [String] =
        PersistedRunRecord.Outcome.allCases.filter { $0 != .interrupted }.map(\.rawValue)

    /// What a run's record says it spent, and against what — the durable half of
    /// `costFields`. The one emitter for both readouts answered off a record, so
    /// the listing and a historical `/result` cannot come to disagree. Absent,
    /// never null, when the record holds none.
    /// Whether the run's own merge landed, as the wire says it: `merged`
    /// present only when a merge was attempted — true with the commit it
    /// became, false for one refused — and absent when this run attempted
    /// none, which is not the same as unmerged. A live reading and a
    /// historical one say it the same way.
    nonisolated static func mergeFields(merged: Bool?, commit: String?) -> [String: Any] {
        guard let merged else { return [:] }
        var fields: [String: Any] = ["merged": merged]
        if let commit { fields["mergeCommit"] = commit }
        return fields
    }

    static func recordCostFields(_ record: PersistedRunRecord) -> [String: Any] {
        var fields: [String: Any] = [:]
        if let cost = record.costUSD { fields["costUSD"] = cost }
        if let cap = record.costCapUSD { fields["costCapUSD"] = cap }
        if let source = record.predictionSource { fields["predictionSource"] = source }
        return fields
    }

    /// Writes the run's verify verdict onto its durable record — all five facts
    /// the verdict carries, or none, so the record cannot end up holding a
    /// command with no status or a status with nothing saying whether the
    /// deadline is what produced it.
    ///
    /// Flat fields rather than the verdict itself: `RunVerifyVerdict` is
    /// app-side and `PersistedRunRecord` is in the package.
    static func copyVerdict(_ verdict: RunVerifyVerdict?, onto record: inout PersistedRunRecord) {
        record.verifyExitStatus = verdict?.exitStatus
        record.verifyCommand = verdict?.command
        record.verifyOutputTail = verdict?.outputTail
        record.verifyTimedOut = verdict?.timedOut
        record.verifyDirectory = verdict?.directory
    }

    /// The verify verdict a run's record kept, in the same keys the live
    /// `metricFields` emits — so a run reads the same whether the metric row is
    /// still reachable or only the record survives.
    ///
    /// The first three all or none, and absent rather than null: a `0` exit
    /// status would read as a verify that passed, and no verdict was taken is
    /// not that. A record written before these fields existed holds none, which
    /// is the third case the documentation names.
    ///
    /// `verifyTimedOut` and `verifyDirectory` are emitted beside them rather
    /// than gating them: they are the newer pair, so a record that kept a
    /// verdict before they existed has the three and not these two, and holding
    /// the three back over that would lose a verdict that was measured.
    static func verifyFields(_ record: PersistedRunRecord) -> [String: Any] {
        guard let exitStatus = record.verifyExitStatus,
              let command = record.verifyCommand,
              let tail = record.verifyOutputTail else { return [:] }
        var fields: [String: Any] = [
            "verifyExitStatus": Int(exitStatus), "verifyCommand": command, "verifyOutputTail": tail
        ]
        if let timedOut = record.verifyTimedOut { fields["verifyTimedOut"] = timedOut }
        if let directory = record.verifyDirectory { fields["verifyDirectory"] = directory }
        return fields
    }
}

/// What a run that is over, or that this process is not running, answers with.
extension KiteloopControlServer {
    /// The backlog is the live truth about where the item stands, and it outlives
    /// the run — so when the project is open, read it there and fall back to what
    /// the record froze only when the item (or the project) can't be read.
    func historicalItemStatus(_ record: PersistedRunRecord) -> String {
        if let entry = registry.entries[record.projectID] {
            let live = itemStatus(entry: entry, itemId: record.itemID)
            if live != "unknown" { return live }
        }
        return record.itemStatus ?? "unknown"
    }

    /// The refusal for an endpoint that only means something for a live run. A
    /// run that is merely over is a **409** naming its state, not a 404: the id
    /// is real, and telling a driver its run never existed is how a restart used
    /// to read. An id with no record at all is still unknown.
    func notLive(_ runId: String, _ because: String) -> HTTPServer.Response {
        guard let record = runRecords?.record(runId: runId) else {
            return .error("Unknown run: \(runId)", status: 404)
        }
        return .error("Run \(runId) is \(RunRecordReport.historicalState(record)) and not live — \(because)", status: 409)
    }

    /// Whether the autopilot is still holding this run — it is the execution in
    /// flight and the queue hasn't gone idle. A paused queue counts: it can resume.
    func isWorking(entry: ControlSessionRegistry.Entry, runId: String) -> Bool {
        // A run this server didn't start is driven from outside it, and its id is
        // not an execution id — there is nothing here to ask how it is going. It is
        // working until its opener closes it, which is what stops the finalization
        // pass guessing an ending from an item the run is in the middle of: the
        // status moves to `done` or `blocked` well before the run around it has
        // torn down, opened its PR and recorded its result.
        if let run = runs[runId], !run.startedHere { return runEndings[runId] == nil }
        return entry.autopilot.currentExecutionID == runId && entry.autopilot.status != .idle
    }

    // MARK: - What a run is costing

    /// Copies the governor's live cost figures onto every run that currently owns
    /// its project's autopilot. Called once per request, alongside
    /// `finalizeEndedRuns`, so both run surfaces report the same readout the
    /// Autopilot panel is showing at that moment.
    ///
    /// Only while there is something in flight to record: the governor clears an
    /// item's figures as the run unwinds around it (teardown, the PR, the quality
    /// judge all happen after), and a request landing in that window would
    /// otherwise wipe the ceiling the run was actually measured against.
    func snapshotLiveCosts() {
        for (runId, run) in runs {
            guard let entry = registry.entries[run.projectID],
                  isWorking(entry: entry, runId: runId) else { continue }
            let live = entry.autopilot.costReadout
            guard live.itemCapUSD != nil || live.itemSpendUSD > 0 else { continue }
            runs[runId]?.cost = live
        }
    }

    /// What a run is costing, for the two surfaces that report it: spend so far,
    /// the ceiling that spend is measured against, and the rung of the prediction
    /// chain that set the ceiling.
    ///
    /// Every field is **absent rather than zero** when it can't be established. A
    /// run nothing could be attributed to did not cost $0 — nobody could tell what
    /// it cost, and a driver deciding whether tonight's queue is affordable reads
    /// those two very differently.
    func costFields(run: RunInfo, entry: ControlSessionRegistry.Entry?) -> [String: Any] {
        // The record this run wrote is the last word on what it spent: the
        // in-flight figure trails the live turn by up to one watchdog sample
        // (~16s), and the item is charged after the final one. Addressed by
        // execution id, so an earlier attempt at the same item is never mistaken
        // for this run's spend — for an autonomous run that is the execution its
        // opener reported, since its own id was minted before one existed.
        let recorded = entry?.autopilot.metric(executionID: run.executionID ?? run.runId)

        var fields: [String: Any] = [:]
        if let spent = recorded?.costUSD ?? run.cost?.itemSpendUSD, spent > 0 {
            fields["costUSD"] = spent
        }
        if let cap = run.cost?.itemCapUSD {
            fields["costCapUSD"] = cap
        }
        if let source = recorded?.predictionSource ?? run.cost?.itemPredictionSource?.rawValue {
            fields["predictionSource"] = source
        }
        return fields
    }

    // MARK: - Which run an adoption turns out to be

    /// Records an adopted run — unless it is a run already open under another
    /// name, which claims `info.runId` as its execution instead of being tracked
    /// a second time under it.
    ///
    /// Three surfaces can notice one run start, and two of them arrive holding
    /// the workflow's execution id; `track` dedupes those two against each other,
    /// because the id they hold is the same. The third cannot be caught that way.
    /// The autonomous scheduler opens its run through `openRun` before any
    /// workflow exists, under a minted `auto-…` id, and the adoption hook — which
    /// cannot tell who pressed start — arrives with the execution moments later.
    /// Tracking that was a second `RunInfo` and a second record for one run: `GET
    /// /v1/runs` listing an unattended night twice, /health counting it twice, and
    /// both records finalized from a single `ItemResult`.
    ///
    /// Claiming is also the only way an `auto-…` record learns its execution at
    /// all. `closeRun` is handed nil — `currentExecutionID` is cleared per item
    /// before the scheduler reads it — so the field `PersistedRunRecord` documents
    /// as what ties an unattended night's record to its transcript and its metric
    /// was written empty every time. `reportedExecutionID` reads the claimed id
    /// first, so the record closes carrying it, and the run's charge is
    /// addressable while it is still in flight rather than only once it has ended.
    func adopt(_ info: RunInfo) {
        guard let opened = schedulerRunAwaitingExecution(projectID: info.projectID,
                                                         itemID: info.itemId) else {
            track(info)
            return
        }
        runs[opened]?.executionID = info.runId
    }

    /// The run `openRun` opened for this item and that is still waiting to learn
    /// its execution, if there is one — the only run an adoption can turn out to
    /// be rather than begin.
    ///
    /// Deliberately narrow. `startedHere` false is exactly the scheduler's minted
    /// runs; no ending means the run is still in flight; no `executionID` means it
    /// has not already claimed one, so a second run of the same item cannot take
    /// the first's name. The oldest match wins, so the answer does not depend on
    /// how `runs` happens to enumerate.
    private func schedulerRunAwaitingExecution(projectID: String, itemID: String) -> String? {
        runs.values
            .filter { $0.projectID == projectID && $0.itemId == itemID
                && !$0.startedHere && $0.executionID == nil && runEndings[$0.runId] == nil }
            .min { $0.startedAt < $1.startedAt }?
            .runId
    }

    // MARK: - What a finished result reads off the metric row

    /// The metric row **this run** wrote, addressed by execution id the way
    /// `costFields` addresses the charge.
    ///
    /// Deliberately not `latestMetric(itemID:)`: an item that runs twice in one
    /// session — rejected, returned to `ready`, run again — leaves two rows
    /// under the same item id, and matching on that alone filled the first
    /// run's result body and its durable record from the second run's row. A
    /// driver reading the earlier run then saw a score and a verify verdict
    /// measured on a tree that run never produced.
    ///
    /// Nil when no execution can be established — a scheduler-opened run before
    /// `closeRun` reports its execution, or one the pickup gates refused. Saying
    /// nothing is the answer there: the fields are documented as absent when the
    /// fact was not measured, and another run's row is not this run's reading.
    static func metric(
        of run: RunInfo, entry: ControlSessionRegistry.Entry
    ) -> TaskMetricRecord? {
        guard let execution = run.reportedExecutionID else { return nil }
        return entry.autopilot.metric(executionID: execution)
    }

    /// What the run's metric row adds to a finished result: the advisory quality
    /// score (or why there is none) and the verify verdict the app measured
    /// before the reviewer read the diff.
    ///
    /// Every key is absent when the fact behind it was never measured — a
    /// `null` would tell a driver nothing it could act on, and a `0` exit
    /// status would read as a verify that passed. Empty when this run wrote no
    /// metric row `metric(of:entry:)` can address.
    func metricFields(run: RunInfo, entry: ControlSessionRegistry.Entry) -> [String: Any] {
        guard let metric = Self.metric(of: run, entry: entry) else { return [:] }
        var fields: [String: Any] = [:]
        if let verify = metric.verify {
            fields["verifyExitStatus"] = Int(verify.exitStatus)
            fields["verifyCommand"] = verify.command
            fields["verifyOutputTail"] = verify.outputTail
            // The two that make the status readable: a negative exit status is a
            // command that returned none, and only `verifyTimedOut` says whether
            // the deadline is what took it — a killed command judged nothing
            // about the tree `verifyDirectory` names.
            fields["verifyTimedOut"] = verify.timedOut
            fields["verifyDirectory"] = verify.directory
        }
        if let score = metric.qualityScore {
            fields["qualityScore"] = score
            if let dims = metric.judgeDimensions { fields["judgeDimensions"] = dims }
        } else if let reason = metric.judgeUnavailableReason {
            // No score *and* why not: a driver polling this endpoint would
            // otherwise read a dead judge as an unremarkable unscored run.
            fields["judgeUnavailable"] = reason
        }
        return fields
    }

    /// What a live `/result` body says about the run itself rather than about its
    /// ending: the meter `costFields` reads, plus the workflow execution the run
    /// turned out to be.
    ///
    /// The execution id is here and not only in `historicalBody` because it is
    /// what a run's transcript directory and its metric row are keyed by, and a
    /// driver holding a runId polls this endpoint, not the listing — waiting for
    /// a restart to learn which execution last night's `auto-…` run was is no
    /// answer at all. Absent, never null, on a run that never got an execution.
    func liveRunFields(run: RunInfo, entry: ControlSessionRegistry.Entry?) -> [String: Any] {
        var fields = costFields(run: run, entry: entry)
        if let execution = run.reportedExecutionID { fields["executionId"] = execution }
        return fields
    }

    // MARK: - Run log

    /// The autopilot's own narration for this run — the lines the Autopilot tab
    /// prints ("Executing: …", "→ Reviewer (attempt 2)", "Blocked: … — review did
    /// not pass"), for a caller that has no tab. `events` (SSE, or the last 20 on
    /// `GET /v1/runs/{id}`) says what the machine did; this says why a run ended
    /// the way it did, which is what a driver needs when a result comes back
    /// `blocked` and the reason alone doesn't explain it.
    ///
    /// The autopilot keeps one project-wide, rolling log rather than a log per
    /// run, so a run's share is the slice from when it started until the next run
    /// in the same project began (one run at a time per project, so the slice is
    /// exact). Two things can leave it incomplete, and both set `truncated`: the
    /// rolling buffer having already evicted the run's earlier lines, and `limit`
    /// asking for fewer than the slice holds.
    func runLog(runId: String, limit: String?) -> HTTPServer.Response {
        guard let run = runs[runId], let entry = registry.entries[run.projectID] else {
            return notLive(runId, "autopilot's log buffer holds only the current process's lines")
        }
        guard let limit = Self.parseLogLimit(limit) else {
            return .error("\"limit\" must be an integer in \(Self.logLimitRange)", status: 400)
        }
        let log = entry.autopilot.log
        // The next run this server started for the same project closes the window;
        // without one it stays open, so a live run's newest lines are included.
        let nextStart = runs.values
            .filter { $0.projectID == run.projectID && $0.startedAt > run.startedAt }
            .map(\.startedAt)
            .min()
        let window = log.filter { entry in
            entry.timestamp >= run.startedAt && nextStart.map { entry.timestamp < $0 } ?? true
        }
        // A full buffer whose oldest surviving line postdates the run means lines
        // from the window are already gone — the count alone can't show that.
        let evicted = log.count >= BacklogAutopilot.logCapacity
            && (log.first.map { $0.timestamp > run.startedAt } ?? false)
        let lines = window.suffix(limit)
        return .json([
            "runId": runId,
            "item": run.itemId,
            "title": run.title,
            "project": entry.session.project.rootURL.lastPathComponent,
            "count": lines.count,
            "truncated": evicted || lines.count < window.count,
            "lines": lines.map { ["ts": Self.iso.string(from: $0.timestamp), "message": $0.message] }
        ])
    }

    /// The log buffer holds 50 lines, so that is also the most one call can ask
    /// for. Unlike `/v1/metrics` the default is everything: a log truncated by a
    /// default nobody chose is a log that hides the line you were looking for.
    private static let logLimitRange: ClosedRange<Int> = 1...BacklogAutopilot.logCapacity

    /// `nil` = the caller sent a `limit` that isn't a number in range (→ 400);
    /// an absent or empty one means the whole window.
    private static func parseLogLimit(_ raw: String?) -> Int? {
        guard let raw, !raw.isEmpty else { return BacklogAutopilot.logCapacity }
        guard let value = Int(raw), logLimitRange.contains(value) else { return nil }
        return value
    }
}
