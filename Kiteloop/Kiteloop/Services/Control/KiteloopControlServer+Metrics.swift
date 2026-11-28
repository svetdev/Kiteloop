import Foundation
import KiteloopCore
import os.log

/// Run history and the portfolio report in the control API: which handler answers each route.
@MainActor
struct MetricsEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .listMetrics:
            return await server.listMetrics(project: req.query["project"], limit: req.query["limit"],
                                            aggregate: req.query["aggregate"])
        case .listEstimates:
            return server.listEstimates(project: req.query["project"], limit: req.query["limit"])
        case .listGrooming:
            return server.listGrooming(project: req.query["project"], limit: req.query["limit"])
        case .portfolioReport:
            return server.portfolioReport(hours: req.query["hours"])
        default:
            return KiteloopControlServer.notThisArea(route)
        }
    }
}

/// Run metrics, estimates, grooming history and the portfolio report.
extension KiteloopControlServer {
    /// Recent measured runs, newest first — the durable counterpart to
    /// `GET /v1/runs`, which only knows the runs this process started and forgets
    /// them on restart. One record is appended to `~/.kiteloop/task-metrics.jsonl`
    /// every time an item finishes, carrying what the SLO scorecard is scored on:
    /// duration, cost, rework loops, outcome and the advisory quality score.
    ///
    /// `?project=` narrows to one project (which must be open, as elsewhere);
    /// without it the records span every project the app has ever run.
    ///
    /// `?aggregate=` answers with a `GROUP BY` over the whole history instead of
    /// a page of records — see `aggregateMetrics`. The `limit` cap exists to stop
    /// a poller dragging a growing log through the socket every tick, and an
    /// aggregate returns a handful of groups however many runs went into them, so
    /// it is not capped at all.
    func listMetrics(project: String?, limit: String?,
                             aggregate: String?) async -> HTTPServer.Response {
        guard let metricStore else {
            return .error("Metrics are unavailable — no metric store attached", status: 503)
        }
        guard let limit = Self.parseHistoryLimit(limit) else {
            return .error("\"limit\" must be an integer in \(Self.historyLimitRange)", status: 400)
        }
        var projectName: String?
        var projectID: String?
        if let project {
            guard let entry = registry.entry(forProject: project) else {
                return .error("Project not open in Kiteloop: \(project)", status: 409)
            }
            // Records store the raw root path; the registry keys on the canonical one.
            projectID = entry.session.project.id
            projectName = entry.session.project.rootURL.lastPathComponent
        }

        if let aggregate, !aggregate.isEmpty {
            return await aggregateMetrics(aggregate, projectID: projectID, projectName: projectName)
        }

        let page = await listedRuns(store: metricStore, projectID: projectID, limit: limit)
        var body: [String: Any] = [
            "count": page.records.count,
            "metrics": page.records.map(Self.metricJSON),
            // Whole-history, not limited to the records above: the rate is about
            // every approval this project ever made, not the last `limit` runs.
            "escapedDefects": Self.escapedDefectJSON(page.escapedDefects),
            // Whole-history for the same reason, over every run ever judged.
            "firstPassRate": Self.firstPassJSON(page.firstPass),
            // Over the records above and no further — unlike the two rates, this
            // is a distribution, and one taken over all history would answer for
            // a CLAUDE.md and a knowledge package that have since changed. Widen
            // or narrow the window with `?limit=`.
            "openingContextByRole": OpeningContextStats.byRole(page.records)
                .map(Self.openingContextStatsJSON)
        ]
        if let projectName { body["project"] = projectName }
        return .json(body)
    }

    /// The page of runs and the two whole-history quality rates behind it.
    ///
    /// Served from the SQLite projection when one is attached — an `ORDER BY …
    /// LIMIT` and a handful of `COUNT`s, rather than sorting and walking the
    /// whole history in memory. The in-memory log answers when it isn't, and when
    /// a query against the index fails: the index holds nothing the log doesn't,
    /// so losing it must cost an answer's speed and never the answer. It is all
    /// or nothing on purpose — a body half from the index and half from the log
    /// would be two answers about two different moments.
    private func listedRuns(
        store: TaskMetricStore, projectID: String?, limit: Int
    ) async -> (records: [TaskMetricRecord], escapedDefects: EscapedDefectRate, firstPass: FirstPassRate) {
        if let metricIndex,
           let indexed = try? await metricIndex.recentRuns(projectID: projectID, limit: limit),
           let escaped = try? await metricIndex.escapedDefectRate(projectID: projectID),
           let firstPass = try? await metricIndex.firstPassRate(projectID: projectID) {
            return (indexed, escaped, firstPass)
        }
        var records = store.records
        if let projectID {
            records = records.filter { KiteloopProject.canonicalPath($0.projectPath) == projectID }
        }
        // Sorted rather than trusting append order: the file is loaded as written,
        // and a poller wants the run that just finished at index 0.
        let recent = Array(records.sorted { $0.completedAt > $1.completedAt }.prefix(limit))
        return (recent,
                store.escapedDefectRate(projectPath: projectID),
                store.firstPassRate(projectPath: projectID))
    }

    /// `GET /v1/metrics?aggregate=size` and friends: one row per group over every
    /// run the index holds, so throughput, spend per size and cost per merged item
    /// are questions the API answers rather than ones a caller pulls records to
    /// compute. `aggregate=role` groups **turns** instead, which is the only level
    /// at which "what share of the night went to review" exists.
    ///
    /// Aggregating is the one thing the JSONL log cannot do without loading
    /// itself, so — unlike listing — this has no fallback and says so.
    private func aggregateMetrics(_ raw: String, projectID: String?,
                                  projectName: String?) async -> HTTPServer.Response {
        guard let grouping = MetricGrouping(rawValue: raw) else {
            return .error("\"aggregate\" must be one of \(Self.aggregateOptions)", status: 400)
        }
        guard let metricIndex else {
            return .error("Aggregates are unavailable — no metric index attached", status: 503)
        }
        do {
            var body: [String: Any] = ["aggregate": grouping.rawValue]
            if grouping.isTurnDimension {
                body["unit"] = "turns"
                body["groups"] = try await metricIndex
                    .turnAggregates(projectID: projectID, groupedBy: grouping)
                    .map(Self.turnAggregateJSON)
            } else {
                body["unit"] = "runs"
                body["groups"] = try await metricIndex
                    .runAggregates(projectID: projectID, groupedBy: grouping)
                    .map(Self.runAggregateJSON)
            }
            body["escapedDefects"] = Self.escapedDefectJSON(
                try await metricIndex.escapedDefectRate(projectID: projectID))
            body["firstPassRate"] = Self.firstPassJSON(
                try await metricIndex.firstPassRate(projectID: projectID))
            if let projectName { body["project"] = projectName }
            return .json(body)
        } catch {
            return .error("Metric index query failed: \(error)", status: 500)
        }
    }

    /// The dimensions `?aggregate=` accepts, for the 400 that rejects the rest.
    private static var aggregateOptions: String {
        MetricGrouping.allCases.map(\.rawValue).sorted().joined(separator: ", ")
    }

    private static func runAggregateJSON(_ group: RunAggregate) -> [String: Any] {
        [
            "key": group.key,
            "runs": group.runs,
            "costUSD": group.costUSD,
            "avgCostUSD": group.avgCostUSD as Any,
            // The cost re-derived from token counters, over the runs that had
            // them — `null` when none did, which is not the same as $0.
            "derivedCostUSD": group.derivedCostUSD as Any,
            "durationSec": Int(group.durationSeconds),
            "avgDurationSec": group.avgDurationSeconds as Any,
            "reviewerRetries": group.reviewerRetries,
            "avgReviewerRetries": group.avgReviewerRetries as Any,
            "merged": group.merged,
            "producedWork": group.producedWork,
            // Spend over the runs that left work behind — what "cost per item"
            // means. `null` when the group produced none.
            "costPerProducedRunUSD": group.costPerProducedRunUSD as Any,
            "tokens": Self.tokenJSON(group.usage) as Any,
            // The denominator behind `tokens`, which is not `runs` whenever some
            // of the group predates token capture.
            "runsWithUsage": group.runsWithUsage
        ]
    }

    private static func turnAggregateJSON(_ group: TurnAggregate) -> [String: Any] {
        [
            "key": group.key,
            "turns": group.turns,
            "costUSD": group.costUSD,
            "derivedCostUSD": group.derivedCostUSD as Any,
            "durationSec": Int(group.durationSeconds),
            "tokens": Self.tokenJSON(group.usage) as Any,
            "turnsWithUsage": group.turnsWithUsage
        ]
    }

    /// `null` rather than four zeros when nothing in the group recorded usage —
    /// a group that was never measured must not read as one that consumed nothing.
    private static func tokenJSON(_ usage: TokenUsage?) -> [String: Any]? {
        guard let usage else { return nil }
        return [
            "input": usage.inputTokens,
            "output": usage.outputTokens,
            "cacheWrite": usage.cacheCreationTokens,
            "cacheRead": usage.cacheReadTokens,
            "cacheHitRate": usage.cacheHitRate as Any
        ]
    }

    /// Success metric #3b: the share of approved items reopened within 7 days.
    /// `rate` is `null` until something has been approved — 0/0 is "not measured
    /// yet", which a caller must not read as a perfect 0%.
    private static func escapedDefectJSON(_ rate: EscapedDefectRate) -> [String: Any] {
        [
            "windowDays": rate.windowDays,
            "approvals": rate.approvals,
            "reopened": rate.reopened,
            "lateReopened": rate.lateReopened,
            "rate": rate.rate as Any
        ]
    }

    /// Success metric #3a: the share of judged runs review passed on the first
    /// worker attempt. `rate` is `null` until something has been judged — 0/0 is
    /// "not measured yet", which a caller must not read as "nothing passes".
    private static func firstPassJSON(_ rate: FirstPassRate) -> [String: Any] {
        [
            "judged": rate.judged,
            "firstPass": rate.firstPass,
            "rate": rate.rate as Any
        ]
    }

    /// How much history one call may pull, shared by `/v1/metrics` and
    /// `/v1/estimates`. Capped so a driver polling in a loop can't drag a whole
    /// JSONL history through the socket on every tick.
    static let historyLimitRange: ClosedRange<Int> = 1...200

    /// Tests a project id against a `?project=` that may name a project nobody has
    /// open — the case `registry.entry(forProject:)` alone can't answer, and the
    /// one `GET /v1/runs` has to serve rather than refuse.
    ///
    /// An open project resolves through the registry, so every spelling it already
    /// accepts (canonical path, raw path, folder name) keeps working. A closed one
    /// is matched on the two things a record still carries: the canonical path, and
    /// the folder name derived from it. An absent or empty `project` matches
    /// everything.
    func projectMatcher(_ project: String?) -> (String) -> Bool {
        guard let project, !project.isEmpty else { return { _ in true } }
        if let entry = registry.entry(forProject: project) {
            let id = entry.session.project.id
            return { $0 == id }
        }
        let canonical = KiteloopProject.canonicalPath(project)
        return { $0 == canonical || URL(fileURLWithPath: $0).lastPathComponent == project }
    }

    /// `nil` = the caller sent a `limit` that isn't a number in range (→ 400);
    /// an absent or empty one is the default, not an error.
    static func parseHistoryLimit(_ raw: String?) -> Int? {
        guard let raw, !raw.isEmpty else { return 20 }
        guard let value = Int(raw), historyLimitRange.contains(value) else { return nil }
        return value
    }

    private static func metricJSON(_ record: TaskMetricRecord) -> [String: Any] {
        [
            // The workflow execution id — the same handle `GET /v1/runs` reports as
            // `runId`, so a run can be followed from its events into its metrics.
            "runId": record.executionID as Any,
            "item": record.itemID,
            "title": record.title,
            "project": record.projectName,
            "epic": record.epic as Any,
            "size": record.declaredSize as Any,
            "startedAt": iso.string(from: record.startedAt),
            "completedAt": iso.string(from: record.completedAt),
            "durationSec": Int(record.durationSeconds),
            "costUSD": record.costUSD,
            // What the run was forecast to cost, and whether it went past the
            // ceiling that forecast set. Reported together because neither
            // answers on its own: an overrun without the prediction it overran
            // says nothing about how far the estimate was out, and the item cap
            // is advisory, so an overrun is a measurement rather than a failure.
            // Both are `null` for a record written before they were captured.
            "predictedCostUSD": record.predictedCostUSD as Any,
            "overItemCap": record.overItemCap as Any,
            "reviewerRetries": record.reviewerRetries,
            "outcome": record.outcome,
            "worker": record.workerAgent as Any,
            "reviewer": record.reviewerAgent as Any,
            "qualityScore": record.qualityScore as Any,
            "judgeDimensions": record.judgeDimensions as Any,
            // Why there's no score, when the judge was asked and didn't answer.
            // A caller averaging `qualityScore` over a night needs to tell a
            // judge that died from work that scored badly; without this the two
            // are the same null.
            "judgeUnavailable": record.judgeUnavailableReason as Any,
            // Whether the diff the judge scored was cut short before it reached
            // the judge. `null` when the judge was never asked; `true`/`false`
            // otherwise, so a caller can filter a truncated score out of an
            // average rather than blend it in with the ones taken over the
            // whole diff.
            "qualityScoreDiffTruncated": record.qualityScoreDiffTruncated as Any,
            // What each role was sent before it had done anything. Absent —
            // rather than zero — on a run that recorded no opening call.
            "openingContext": record.openingContext.map { byRole in
                byRole.mapValues(Self.openingContextJSON)
            } as Any
        ]
    }

    private static func openingContextJSON(_ context: OpeningContext) -> [String: Any] {
        [
            // How big it is, and what it cost to send. Both, because they differ
            // by an order of magnitude between a cold session and a warm one.
            "promptTokens": context.promptTokens,
            "billedTokens": context.billedTokens,
            "inputTokens": context.inputTokens,
            "cacheWriteTokens": context.cacheCreationTokens,
            "cacheReadTokens": context.cacheReadTokens
        ]
    }

    private static func openingContextStatsJSON(_ stats: OpeningContextStats) -> [String: Any] {
        [
            "role": stats.role,
            // Runs that measured one — not runs returned. History written before
            // the capture existed carries none, so the two differ for a while.
            "runs": stats.runs,
            "promptTokens": ["p50": stats.prompt.p50, "p90": stats.prompt.p90],
            "billedTokens": ["p50": stats.billed.p50, "p90": stats.billed.p90]
        ]
    }

    /// The current estimate for each scoped item, newest first — the forecast side
    /// of `GET /v1/metrics`. Scoping an item again appends rather than replaces, so
    /// only the newest estimate per item is reported: that is the one the run was
    /// actually planned against, and the one to score the actual against.
    ///
    /// `?project=` narrows to one project (which must be open, as elsewhere);
    /// without it the estimates span every project the app has ever scoped.
    func listEstimates(project: String?, limit: String?) -> HTTPServer.Response {
        guard let metricStore else {
            return .error("Estimates are unavailable — no metric store attached", status: 503)
        }
        guard let limit = Self.parseHistoryLimit(limit) else {
            return .error("\"limit\" must be an integer in \(Self.historyLimitRange)", status: 400)
        }
        var projectPath: String?
        var projectName: String?
        if let project {
            guard let entry = registry.entry(forProject: project) else {
                return .error("Project not open in Kiteloop: \(project)", status: 409)
            }
            projectPath = entry.session.project.id
            projectName = entry.session.project.rootURL.lastPathComponent
        }
        let latest = metricStore.latestEstimatesPerItem(projectPath: projectPath).prefix(limit)
        var body: [String: Any] = ["count": latest.count, "estimates": latest.map(Self.estimateJSON)]
        if let projectName { body["project"] = projectName }
        return .json(body)
    }

    private static func estimateJSON(_ estimate: TaskEstimate) -> [String: Any] {
        [
            "item": estimate.itemID,
            // Estimates carry only a path; report the folder name so the field
            // matches what `/v1/metrics` and `/v1/backlog` call a project.
            "project": URL(fileURLWithPath: estimate.projectPath).lastPathComponent,
            "createdAt": iso.string(from: estimate.createdAt),
            "size": estimate.estimatedSize,
            "predictedDurationSec": Int(estimate.predictedDurationSeconds),
            // Null when history was too thin to ground a cost — an unknown, not a free run.
            "predictedCostUSD": estimate.predictedCostUSD as Any,
            "predictedRetries": estimate.predictedRetries as Any,
            "confidence": estimate.confidence,
            "source": estimate.source,
            "rationale": estimate.rationale
        ]
    }

    /// Recent grooming records, newest first — what was filed, and what a pre-run
    /// check refused at pickup, with the clause that failed.
    ///
    /// This is the half of a night `GET /v1/metrics` cannot show: a run record
    /// only exists for an item that ran, so a queue that drained because four
    /// items were refused for a missing `verify:` and a queue that drained because
    /// the work is done look identical from the metrics alone. Read from
    /// `~/.kiteloop/grooming.jsonl`, so it survives restarts and spans every
    /// project unless narrowed with `?project=`.
    func listGrooming(project: String?, limit: String?) -> HTTPServer.Response {
        guard let groomingLedger else {
            return .error("Grooming records are unavailable — no grooming ledger attached", status: 503)
        }
        guard let limit = Self.parseHistoryLimit(limit) else {
            return .error("\"limit\" must be an integer in \(Self.historyLimitRange)", status: 400)
        }
        var projectID: String?
        var projectName: String?
        if let project {
            guard let entry = registry.entry(forProject: project) else {
                return .error("Project not open in Kiteloop: \(project)", status: 409)
            }
            // Records store the raw root path; the registry keys on the canonical one.
            projectID = entry.session.project.id
            projectName = entry.session.project.rootURL.lastPathComponent
        }
        var records = groomingLedger.records
        if let projectID {
            records = records.filter { KiteloopProject.canonicalPath($0.projectPath) == projectID }
        }
        // The ledger is append-only and appended in time order, so reversing it is
        // "newest first" — the ordering every other listing answers in.
        let recent = records.reversed().prefix(limit)
        var body: [String: Any] = ["count": recent.count, "grooming": recent.map(Self.groomingJSON)]
        if let projectName { body["project"] = projectName }
        return .json(body)
    }

    private static func groomingJSON(_ record: GroomingRecord) -> [String: Any] {
        [
            "at": iso.string(from: record.at),
            "item": record.itemID,
            "project": record.projectName,
            "event": record.event.rawValue,
            // Both null for a filing: only a refusal names a check and a clause.
            "check": record.check as Any,
            "reason": record.reason as Any
        ]
    }

    // MARK: - Portfolio report

    /// How long a window one call may report on — an hour at the least, a month at
    /// the most. The report walks both ledgers in memory, and a window longer than
    /// the history they hold reports the same thing as one that spans it.
    private static let reportHoursRange: ClosedRange<Int> = 1...720

    /// `nil` = the caller sent an `hours` that isn't a number in range (→ 400); an
    /// absent or empty one is a day, which is the question the report answers.
    private static func parseReportHours(_ raw: String?) -> Int? {
        guard let raw, !raw.isEmpty else { return 24 }
        guard let value = Int(raw), reportHoursRange.contains(value) else { return nil }
        return value
    }

    /// What a period of unattended work produced across every project: merged ÷
    /// filed, why the rejections were rejected, and what it cost — the same
    /// `PortfolioReport` the coordinator panel renders.
    ///
    /// Aggregated here rather than left to the caller because the rate has a rule
    /// that a re-derivation would have to repeat: nothing files items in a period
    /// where the coordinator did no grooming, so a period with runs but no filings
    /// falls back to merged ÷ **run**. Each rate carries its `basis`, so the
    /// fallback is never read as the headline.
    ///
    /// Both ledgers are required. The runs say what merged and the grooming ledger
    /// says what was filed, so with either missing the numerator and denominator
    /// would come from different questions — 503 naming the missing one, like the
    /// two endpoints that serve the raw records.
    func portfolioReport(hours: String?) -> HTTPServer.Response {
        guard let metricStore else {
            return .error("Metrics are unavailable — no metric store attached", status: 503)
        }
        guard let groomingLedger else {
            return .error("Grooming records are unavailable — no grooming ledger attached", status: 503)
        }
        guard let hours = Self.parseReportHours(hours) else {
            return .error("\"hours\" must be an integer in \(Self.reportHoursRange)", status: 400)
        }

        let period = PortfolioReport.Period.last(hours: hours, endingAt: Date())
        let report = PortfolioReport.make(runs: metricStore.records,
                                          grooming: groomingLedger.records,
                                          period: period)
        let periodJSON: [String: Any] = [
            "hours": hours,
            "label": period.label,
            "start": Self.iso.string(from: period.start),
            "end": Self.iso.string(from: period.end)
        ]
        let body: [String: Any] = [
            "period": periodJSON,
            "summary": report.summaryLine,
            "empty": report.isEmpty,
            "rows": report.rows.map(Self.reportRowJSON),
            // Every project in the period, including the ones `rows` left out.
            "total": Self.reportRowJSON(report.total),
            "omittedProjects": report.omittedProjects
        ]
        return .json(body)
    }

    /// One project's period — and, in the same shape, the portfolio total, so a
    /// driver reads the summary line and a project line with the same code.
    private static func reportRowJSON(_ row: PortfolioReport.Row) -> [String: Any] {
        let mergeRate: [String: Any] = [
            "merged": row.mergeRate.merged,
            "of": row.mergeRate.of,
            // Which question the rate answers: `filed` judges the grooming, `run`
            // is the fallback when nothing was filed.
            "basis": row.mergeRate.basis.rawValue,
            // null with nothing to divide by — 0/0 is "not measured", not 0%.
            "fraction": row.mergeRate.fraction as Any
        ]
        let causes: [[String: Any]] = row.causes.map { cause in
            ["label": cause.label, "count": cause.count, "example": cause.example as Any]
        }
        return [
            "project": row.projectName,
            "filed": row.filed,
            "ready": row.ready,
            "draft": row.draft,
            "run": row.run,
            "merged": row.merged,
            "rejected": row.rejected,
            "awaitingApproval": row.awaitingApproval,
            "skippedByCheck": row.skippedByCheck,
            "spendUSD": row.spendUSD,
            // Period time with no item running. A project that ran nothing is idle
            // for the whole period.
            "idleSeconds": Int(row.idle.rounded()),
            "quiet": row.isQuiet,
            "mergeRate": mergeRate,
            "causes": causes,
            "text": row.text
        ]
    }
}
