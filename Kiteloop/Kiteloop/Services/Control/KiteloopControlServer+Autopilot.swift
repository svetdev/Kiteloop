import Foundation
import KiteloopCore
import os.log

/// The autopilot area of the control API: which handler answers each route.
@MainActor
struct AutopilotEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .getAutopilot: return await server.getAutopilot(project: req.query["project"])
        case .setAutopilot: return server.setAutopilot(body: req.body)
        case .resetAutopilot: return server.resetAutopilot(body: req.body)
        case .pauseAutopilot: return server.pauseAutopilot(body: req.body)
        case .resumeAutopilot: return server.resumeAutopilot(body: req.body)
        case .sittingSummary: return server.sittingSummary(project: req.query["project"])
        default: return KiteloopControlServer.notThisArea(route)
        }
    }
}

/// A project's autopilot: its settings, its state, pause and resume.
extension KiteloopControlServer {
    /// A sitting of runs in a project has ended: read it back off the run
    /// records, keep the summary for `GET /v1/autopilot/sitting-summary` and
    /// file it in the project's inbox. A sitting that landed nothing and
    /// stalled nothing files nothing and leaves the previous summary standing.
    ///
    /// The finalization pass comes first because a run started from the app
    /// or over `POST /v1/runs` is closed by that pass, not by its caller, and
    /// an open record has no outcome to report.
    func reportSitting(projectID: String, from: Date, to: Date) async {
        await finalizeEndedRuns()
        guard let runRecords, let entry = registry.entries[projectID] else { return }
        let summary = SittingSummary.build(records: runRecords.records, projectID: projectID, from: from, to: to)
        guard let notice = summary.notice else { return }
        sittingSummaries[projectID] = summary
        entry.session.orchestrator.notify(
            agentID: "", type: notice.type, title: notice.title, body: notice.body,
            projectPath: entry.session.project.rootURL.path(percentEncoded: false))
    }

    /// `GET /v1/autopilot/sitting-summary`: the project's last sitting summary.
    func sittingSummary(project: String?) -> HTTPServer.Response {
        guard let project else { return .error("Missing ?project=", status: 400) }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        guard let summary = sittingSummaries[entry.session.project.id] else {
            return .error("No sitting has ended in \(project) since Kiteloop launched", status: 404)
        }
        return .json(summary.payload)
    }

    func getAutopilot(project: String?) async -> HTTPServer.Response {
        guard let project else { return .error("Missing ?project=", status: 400) }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        var body = Self.autopilotConfig(entry)
        // Configuration plus what it is doing with it. Only on `GET`: `PUT` and
        // `reset` answer with what they wrote, and a run state in a write
        // response is a value the write never set.
        body["run"] = await Self.runState(entry.autopilot)
        // A running job is not an agent's run; this is where it shows.
        body["jobs"] = JobEndpoints.running(entry.session.jobRunner)
        await Self.clearReportedInconsistency(body["run"] as? [String: Any], autopilot: entry.autopilot,
                                              via: "GET /v1/autopilot")
        // (`GET /v1/projects` does the same through `runState(_:clearingInconsistencyVia:)`.)
        // The figure `budgetUSD` is measured against — the whole session's
        // spend, every run of it, including the item in flight. Reported for the
        // same reason the cap is: a driver deciding whether to start another item
        // needs the accumulated number, and it is not derivable from any run's own
        // cost now that a session outlives a run.
        body["sessionSpendUSD"] = entry.autopilot.costReadout.sessionSpendUSD
        // Whether the project is held, from the one reading `GET /v1/projects`
        // and `POST /v1/runs` take (`isPaused`). On the read only, for the same
        // reason `run` is: a write never sets it. A pause taken over an item in
        // flight reports `true` between items as well as during one — the hold
        // outlives the run it interrupted.
        body["paused"] = Self.isPaused(entry)
        return .json(body)
    }

    /// What a project's autopilot is running, as JSON — the same block on
    /// `GET /v1/autopilot` and on every entry of `GET /v1/projects`, from the one
    /// call the busy guard makes.
    ///
    /// Encoded here rather than in `BacklogAutopilot` so the service keeps its own
    /// vocabulary, but there is no second derivation: everything below is read off
    /// `RunState`, and `state` is its phase verbatim.
    /// A read that found the autopilot claiming a run with none behind it
    /// clears the claim — after reporting it, so the read says what it found
    /// and the next one finds the slot free. Until 2026-09-20 only a run
    /// request or reopening the project cleared it, and a project driven
    /// unattended does neither: one held an item for a day at `review`,
    /// its watchdog gone with the run loop, while every read of it said so.
    private static func clearReportedInconsistency(_ run: [String: Any]?, autopilot: BacklogAutopilot,
                                                   via: String) async {
        guard run?["state"] as? String == "inconsistent" else { return }
        await autopilot.reconcileStatus(reason: "reported inconsistent to \(via)")
    }

    /// `runState`, and the claim it reports as inconsistent cleared after
    /// the reading — see `clearReportedInconsistency`.
    static func runState(_ autopilot: BacklogAutopilot, clearingInconsistencyVia via: String) async -> [String: Any] {
        let run = await runState(autopilot)
        await clearReportedInconsistency(run, autopilot: autopilot, via: via)
        return run
    }

    static func runState(_ autopilot: BacklogAutopilot) async -> [String: Any] {
        let state = await autopilot.runState()
        // `?? nil` flattens what the `map` nests: a `String??` bridges to JSON as
        // neither a value nor null.
        let startedAt = state.inFlight?.startedAt.map { iso.string(from: $0) } ?? nil
        let order = autopilot.runQueue.map(\.id)
        let rail = PortfolioSnapshot.phaseRail(
            currentRunPhase: autopilot.currentRunPhase, attempt: autopilot.currentRunAttempt,
            lastActivityAt: autopilot.lastActivityAt, stallTimeoutMinutes: autopilot.stallTimeoutMinutes)
        return [
            "state": state.phase.rawValue,
            "running": state.isRunning,
            "item": state.inFlight?.itemID as Any,
            "itemTitle": state.inFlight?.itemTitle as Any,
            "runId": state.inFlight?.executionID as Any,
            "startedAt": startedAt as Any,
            "status": state.statusLabel,
            "heldItems": state.heldItems,
            "detail": state.detail as Any,
            "phaseRail": rail.map(Self.phaseRailJSON) as Any,
            // The whole queue in the order it runs, and where the run is in it
            // — for a list handed to `POST /v1/runs`, the list and how far it
            // has got.
            "order": order,
            "orderIndex": RunRequest.position(of: state.inFlight?.itemID, in: order) as Any
        ]
    }

    /// Where inside the worker → verify → review → merge → gate pipeline a run
    /// is right now, as JSON — the same `PortfolioSnapshot.RunState.PhaseRail`
    /// the fleet board's state cell and the Autopilot tab's in-flight row draw.
    private static func phaseRailJSON(_ rail: PortfolioSnapshot.RunState.PhaseRail) -> [String: Any] {
        [
            "currentStep": rail.current.rawValue,
            "stepsDone": rail.stepsDone.map(\.rawValue),
            "attempt": rail.attempt,
            "lastOutputAgeSeconds": rail.lastOutputAge,
            "warnAtSeconds": rail.warnAtSeconds
        ]
    }

    /// One key of the autopilot configuration reply, and where its value comes
    /// from.
    private struct AutopilotConfigField: Sendable {
        let name: String
        /// Isolated, because everything it reads is: the payload is built on the
        /// main actor like the rest of this class. `@Sendable` so the table
        /// itself is a value the document's tests can read without it.
        let value: @MainActor @Sendable (ControlSessionRegistry.Entry) -> Any
    }

    /// A table rather than a dictionary literal for the reason the refill policy
    /// is one: the names below are what the OpenAPI document is checked against,
    /// so a key added here and nowhere else fails that check instead of being
    /// served by an endpoint whose schema never mentions it.
    nonisolated private static let autopilotConfigFields: [AutopilotConfigField] = [
        AutopilotConfigField(name: "project") { $0.session.project.rootURL.lastPathComponent },
        AutopilotConfigField(name: "worker") { $0.autopilot.workerAgentID as Any },
        AutopilotConfigField(name: "reviewer") { $0.autopilot.reviewerAgentID as Any },
        // How far this project may go on its own — one dial over
        // `autonomousWorkEnabled` and `approvalGate`.
        AutopilotConfigField(name: "autonomy") { $0.autopilot.autonomy.rawValue },
        // What happens to a review-passed run: `propose` waits for a person,
        // `land` approves and merges it.
        AutopilotConfigField(name: "approvalGate") { $0.autopilot.approvalGate.rawValue },
        AutopilotConfigField(name: "maxRetries") { $0.autopilot.maxRetries },
        // How a project's `flow:job` items share it: one long, one short.
        AutopilotConfigField(name: "shortJobMaxMinutes") { $0.autopilot.shortJobMaxMinutes },
        // What always waits for a person, even when review passed.
        AutopilotConfigField(name: "approvalPaths") { $0.autopilot.approvalPaths },
        // Read-only, and derived: the worker node's clock is this project's own
        // p95 worker phase plus half again, the gate's the same over its own
        // phase, each counting only that phase's runs (`RunTimeouts`). Both are
        // still reported, because a caller
        // watching a run needs to know what it is being timed against; a `PUT`
        // naming either is tolerated and answered with the derived value.
        AutopilotConfigField(name: "stallTimeoutMinutes") { $0.autopilot.stallTimeoutMinutes },
        // The project's one budget — a daily ceiling that also bounds a
        // sitting; nil defers to the portfolio's own ceiling
        // (`GET /v1/coordinator/scheduling`). Replaces `perItemCostCapUSD`,
        // `sessionCostCapUSD`, `costCapMargin` and `dailyBudgetUSD`: the
        // per-item ceiling is no longer a setting at all — see
        // `CostGovernor.effectiveItemCap(for:)`.
        AutopilotConfigField(name: "budgetUSD") { $0.autopilot.budgetUSD as Any },
        AutopilotConfigField(name: "autoMergeOnApproval") { $0.autopilot.autoMergeOnApproval },
        AutopilotConfigField(name: "autoMergeVerifyTimeoutMinutes") { $0.autopilot.autoMergeVerifyTimeoutMinutes },
        // Where each derived clock came from — "derived" once this project has
        // enough runs carrying that phase's duration, "default" until then.
        // Without it the two numbers are indistinguishable from settings, and a
        // caller cannot tell a measured 20 from an unmeasured one. One answer
        // per clock, because the two are measured separately: a project whose
        // runs stop at the approval gate has a measured worker deadline beside
        // a default gate one.
        AutopilotConfigField(name: "runTimeoutSource") {
            ["worker": $0.autopilot.runTimeouts.worker.source.rawValue,
             "gate": $0.autopilot.runTimeouts.gate.source.rawValue]
        },
        // The worker's turn budget, derived the same way from the turn counts
        // this project's runs recorded, and where it came from.
        AutopilotConfigField(name: "workerMaxTurns") { $0.autopilot.workerMaxTurns },
        AutopilotConfigField(name: "workerMaxTurnsSource") { $0.autopilot.runTimeouts.workerTurns.source.rawValue },
        // The per-item cost cap this project's runs imply — their p95 cost plus
        // half again, null until five carry a cost (each item's prediction
        // plus the same headroom then) — and where it came from.
        AutopilotConfigField(name: "itemCostCapUSD") { $0.autopilot.runTimeouts.itemCost.usd as Any },
        AutopilotConfigField(name: "itemCostCapSource") { $0.autopilot.runTimeouts.itemCost.source.rawValue },
        AutopilotConfigField(name: "worktreeSetupCommand") { $0.autopilot.worktreeSetupCommand as Any },
        // What the gate and a fresh worktree actually run, and where each came
        // from — "configured", or the file or rule the repository implied it
        // from when nothing was set (`RepoConventions`). The setup setting
        // above stays as written so a read matches the last write; the gate's
        // is the verify map's, with no setting of its own.
        AutopilotConfigField(name: "effectiveAutoMergeVerifyCommand") { $0.autopilot.effectiveMergeVerify.command as Any },
        AutopilotConfigField(name: "autoMergeVerifyCommandSource") { $0.autopilot.effectiveMergeVerify.source },
        AutopilotConfigField(name: "effectiveWorktreeSetupCommand") { $0.autopilot.effectiveWorktreeSetup.command as Any },
        AutopilotConfigField(name: "worktreeSetupCommandSource") { $0.autopilot.effectiveWorktreeSetup.source },
        // The branch runs fork from and land on. Null is the checkout's own
        // `HEAD` — `GET /v1/projects` resolves that to a name; this payload
        // reports the setting as written, so a read matches the last write.
        AutopilotConfigField(name: "baseBranch") { $0.autopilot.baseBranch as Any },
        AutopilotConfigField(name: "openPullRequest") { $0.autopilot.openPullRequest },
        // Deprecated — read off `approvalGate`. `GET` still reports it; a `PUT`
        // naming it still works, mapped the same way loading an old config
        // file does.
        AutopilotConfigField(name: "approveReviewPassedRuns") { $0.autopilot.approveReviewPassedRuns },
        AutopilotConfigField(name: "autonomousWorkEnabled") { $0.autopilot.autonomousWorkEnabled }
    ]

    /// Every key the configuration reply carries, for whoever declares the
    /// endpoint. There is no `coordinator` here: the per-project persona picker
    /// retired, and a `PUT` tolerates the field without the reply ever answering
    /// with it.
    nonisolated static let autopilotConfigFieldNames = autopilotConfigFields.map(\.name)

    /// The full autopilot configuration for a project — the shared shape returned by
    /// both `GET` and `PUT /v1/autopilot`, so a read always matches the last write.
    private static func autopilotConfig(_ entry: ControlSessionRegistry.Entry) -> [String: Any] {
        Dictionary(uniqueKeysWithValues: autopilotConfigFields.map { ($0.name, $0.value(entry)) })
    }

    /// What a body said about a nullable daily ceiling. A ceiling is the one
    /// number where "I couldn't read that, so I'll treat it as unbounded" is the
    /// worst possible reading, so junk is a case here rather than a nil that
    /// looks like an intentional clear.
    ///
    /// The middle case is `ceiling`, not `set`: `lizard`'s Swift reader takes a
    /// bare `set` token for a property setter and swallows braces until the next
    /// `{`, which made `case .set(let usd)` measure this handler — and the one
    /// on `PUT /v1/coordinator/scheduling` — as running to the end of the file,
    /// hiding every function after it from the complexity gate.
    enum BudgetField {
        case cleared
        case ceiling(Double)
        case invalid
    }

    /// `null` clears the ceiling; a positive number sets it; anything else — a
    /// string, a zero, a negative — is a 400. Shared by the project ceiling on
    /// `PUT /v1/autopilot` and the portfolio one on
    /// `PUT /v1/coordinator/scheduling`, so the two say the same thing.
    static func parseNullableBudget(_ raw: Any) -> BudgetField {
        if raw is NSNull { return .cleared }
        // `as? Double` bridges a JSON `true` to 1.0, which would set a $1
        // ceiling from an obvious mistake. Asked of the underlying CFBoolean
        // rather than with `is Bool`: JSONSerialization hands back NSNumber for
        // both, and `NSNumber(1) is Bool` is *true*, so the simpler test would
        // reject a perfectly legitimate $1 budget.
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return .invalid
        }
        guard let usd = raw as? Double, usd > 0 else { return .invalid }
        return .ceiling(usd)
    }

    static func invalidBudget(_ key: String = "dailyBudgetUSD") -> HTTPServer.Response {
        .error("\"\(key)\" must be a positive number or null", status: 400)
    }

    /// What a body said about a boolean field: absent, a real boolean, or junk
    /// (carrying the key it came under, so the message names what the caller
    /// actually sent rather than the field the alias resolves to).
    enum BoolField {
        case absent
        case value(Bool)
        case invalid(String)
    }

    /// The only reading of a JSON boolean this server trusts.
    ///
    /// `JSONSerialization` decodes a JSON boolean *and* a JSON number as
    /// `NSNumber`, and `NSNumber as? Bool` succeeds for both — `1` bridges to
    /// `true`, `0` to `false`. So a guard written as `raw as? Bool` reads like a
    /// validator while accepting `{"resetBreaker": 1}` and clearing the circuit
    /// breaker, with a 200 and no complaint. The underlying CoreFoundation type
    /// tells them apart: only a JSON `true`/`false` is a CFBoolean. (Same trick
    /// as `parseNullableBudget`, pointed the other way.)
    private static func parseBool(_ raw: Any) -> Bool? {
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// Reads one optional boolean field, and its alias if it has one. `key` wins
    /// when a body sends both.
    static func boolField(_ json: [String: Any], _ key: String,
                                  alias: String? = nil) -> BoolField {
        for name in [key, alias].compactMap({ $0 }) {
            guard let raw = json[name] else { continue }
            guard let value = parseBool(raw) else { return .invalid(name) }
            return .value(value)
        }
        return .absent
    }

    static func invalidBool(_ key: String) -> HTTPServer.Response {
        .error("\"\(key)\" must be true or false", status: 400)
    }

    /// What a `PUT /v1/autopilot` body said about one agent slot, once its id or
    /// name has been looked up. A failed lookup isn't a case here — it's `nil`
    /// from the resolver, which the handler turns into a 400.
    private enum AgentAssignment {
        case unchanged           // key absent from the body
        case cleared             // explicit null/"" — reviewer only
        case assigned(String)    // resolved agent id
    }

    /// Every behaviour flag `setAutopilot` reads, in one place for the same
    /// reason the config keys are: whoever declares the endpoint reads this,
    /// so a flag added to the loop below is a flag the document has to declare.
    nonisolated static let autopilotFlagFieldNames = [
        "autoMergeOnApproval",
        "openPullRequest", "approveReviewPassedRuns", "autonomousWorkEnabled"
    ]

    /// What a `PUT` body said about the behaviour flags. Read in one pass
    /// before anything is written: a JSON number is not a boolean (see
    /// `parseBool`), and a body with one bad flag leaves the config exactly as
    /// it was rather than half-applied.
    private enum AutopilotFlags {
        case invalid(String)     // the first flag that wasn't a boolean
        case read([String: Bool])
    }

    private static func readAutopilotFlags(_ json: [String: Any]) -> AutopilotFlags {
        var flags: [String: Bool] = [:]
        for key in autopilotFlagFieldNames {
            switch boolField(json, key) {
            case .absent: continue
            case .invalid(let key): return .invalid(key)
            case .value(let value): flags[key] = value
            }
        }
        return .read(flags)
    }

    func setAutopilot(body: Data) -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String else {
            return .error("Body must include \"project\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        let flags: [String: Bool]
        switch Self.readAutopilotFlags(json) {
        case .invalid(let key): return Self.invalidBool(key)
        case .read(let read): flags = read
        }
        if let refusal = assignAutopilotAgents(json, entry: entry) { return refusal }
        if let refusal = Self.applyAutopilotSettings(json, flags: flags, to: entry.autopilot) {
            return refusal
        }
        return .json(Self.autopilotConfig(entry))
    }

    /// Every agent slot is addressed by **id or name** — a driver that just
    /// hired "Builder" shouldn't have to carry its UUID around — and is
    /// resolved to an id before anything is written, so a body naming one
    /// known and one unknown agent leaves the pair as it was instead of
    /// half-assigned. Answers with the 400 to send, or `nil` when both slots
    /// are fine.
    private func assignAutopilotAgents(_ json: [String: Any],
                                       entry: ControlSessionRegistry.Entry) -> HTTPServer.Response? {
        let agents = entry.session.orchestrator.agents
        /// `clearable` is for a slot whose empty value is a working setting:
        /// null or "" for the reviewer means no separate reviewer — the run
        /// goes from the worker straight to the gates. The worker has no such
        /// meaning, so an empty value is a 400 for it.
        func resolve(_ key: String, clearable: Bool = false) -> AgentAssignment? {
            guard json.keys.contains(key) else { return .unchanged }
            let value = json[key]
            if value is NSNull || (value as? String)?.isEmpty == true {
                return clearable ? .cleared : nil
            }
            guard let value = value as? String,
                  let agent = agents.first(where: { $0.id == value || $0.name == value }) else { return nil }
            return .assigned(agent.id)
        }
        guard let worker = resolve("worker") else {
            return .error("No agent matching \"worker\" in this project", status: 400)
        }
        guard let reviewer = resolve("reviewer", clearable: true) else {
            return .error("No agent matching \"reviewer\" in this project", status: 400)
        }
        // "coordinator" is tolerated and ignored: the per-project persona
        // picker retired (the-run-supervisor-retires) and old callers keep
        // working. Documented as deprecated in control-api.md.
        if case .assigned(let id) = worker { entry.autopilot.workerAgentID = id }
        switch reviewer {
        case .assigned(let id): entry.autopilot.reviewerAgentID = id
        case .cleared: entry.autopilot.reviewerAgentID = nil
        case .unchanged: break
        }
        return nil
    }

    /// Everything a `PUT` body sets beyond the agent slots, applied in the
    /// order the two refusals fall in: a bad ceiling stops the write there, a
    /// bad `autonomy` stops it later, and whatever was applied before the
    /// refusal stays applied. Answers with the refusal, or `nil` when the whole
    /// body landed.
    private static func applyAutopilotSettings(_ json: [String: Any],
                                               flags: [String: Bool],
                                               to autopilot: BacklogAutopilot) -> HTTPServer.Response? {
        if let refusal = applyApprovalPaths(json, to: autopilot) { return refusal }
        applyAutopilotRunFlags(json, to: autopilot)
        if let refusal = applyAutopilotBudget(json, to: autopilot) { return refusal }
        applyAutopilotLandingFlags(json, flags: flags, to: autopilot)
        if let refusal = applyReviewGate(json, flags: flags, to: autopilot) { return refusal }
        // The dial, read last: it wins when a body sends it beside
        // `approvalGate` or `autonomousWorkEnabled`.
        if let raw = json["autonomy"] as? String {
            guard let autonomy = BacklogAutopilot.Autonomy(rawValue: raw) else {
                return .error("\"autonomy\" must be \"off\", \"propose\" or \"land\"", status: 400)
            }
            autopilot.autonomy = autonomy
        }
        // `protectedPaths` is tolerated and ignored: it is no longer a setting,
        // and the repository's own guards are where path rules live.
        return nil
    }

    /// How a run is set up, written before the ceiling is read — so a body
    /// carrying a bad ceiling keeps these, exactly as it did when this was one
    /// long handler.
    ///
    /// `useWorktree` is tolerated and ignored the same way: isolation is a fact
    /// about the checkout (ADR-0001), so a git project always isolates.
    ///
    /// `stallTimeoutMinutes` and `autoMergeVerifyTimeoutMinutes` are tolerated
    /// and ignored, the way `coordinator` is: neither is a setting any more —
    /// both are derived from this project's own phase durations (`RunTimeouts`)
    /// — and the reply answers with the derived value, so an old caller sending
    /// one is told what it will actually run under rather than handed a 400.
    /// `autoMergeVerifyCommand` is ignored the same way: the merge gate runs
    /// the verify map's rules, and a rule matching every path is the setting.
    /// The globs whose change always waits for a person (`ApprovalPaths`).
    /// Read first and refused whole, so a bad list changes nothing else.
    private static func applyApprovalPaths(_ json: [String: Any],
                                           to autopilot: BacklogAutopilot) -> HTTPServer.Response? {
        guard let raw = json["approvalPaths"] else { return nil }
        guard let globs = raw as? [String] else {
            return .error("\"approvalPaths\" must be an array of repo-relative glob strings", status: 400)
        }
        if let problem = ApprovalPaths.problem(with: globs) { return .error(problem, status: 400) }
        autopilot.approvalPaths = globs
        return nil
    }

    private static func applyAutopilotRunFlags(_ json: [String: Any], to autopilot: BacklogAutopilot) {
        if let rounds = json["maxRetries"] as? Int { autopilot.maxRetries = rounds }
        if let minutes = json["shortJobMaxMinutes"] as? Int { autopilot.shortJobMaxMinutes = minutes }
    }

    /// The project's one budget. Validated rather than coerced: a budget that
    /// silently reads a typo as "no ceiling" is the failure the ceiling exists
    /// to prevent. Same rule and wording as the refill loop's ceiling — null
    /// clears it, anything non-positive is a 400. Replaces `perItemCostCapUSD`,
    /// `sessionCostCapUSD` and `costCapMargin`, which a body naming is tolerated
    /// and ignored — the per-item ceiling is no longer a setting at all.
    private static func applyAutopilotBudget(_ json: [String: Any],
                                             to autopilot: BacklogAutopilot) -> HTTPServer.Response? {
        guard let raw = json["budgetUSD"] else { return nil }
        switch parseNullableBudget(raw) {
        case .invalid: return invalidBudget("budgetUSD")
        case .cleared: autopilot.budgetUSD = nil
        case .ceiling(let usd): autopilot.budgetUSD = usd
        }
        return nil
    }

    /// What happens to a run once it comes back — written after the ceiling and
    /// before `autonomy`, which is the order their refusals fall in.
    private static func applyAutopilotLandingFlags(_ json: [String: Any], flags: [String: Bool],
                                                   to autopilot: BacklogAutopilot) {
        for key in clearableStringFields where json.keys.contains(key) {
            applyClearableString(key, from: json, to: autopilot)
        }
        if let openPR = flags["openPullRequest"] { autopilot.openPullRequest = openPR }
        if let autonomous = flags["autonomousWorkEnabled"] { autopilot.autonomousWorkEnabled = autonomous }
    }

    /// What happens to a review-passed run. `approvalGate` sets it; the two
    /// switches it replaced are read for one release and mapped the way an old
    /// config file is (`ApprovalGate.fromLegacy`) — `land` only when both end up
    /// on, a switch the body leaves out keeping the value the gate gives it now.
    /// `approvalGate`, read after them, wins when a body sends both.
    private static func applyReviewGate(_ json: [String: Any], flags: [String: Bool],
                                        to autopilot: BacklogAutopilot) -> HTTPServer.Response? {
        let approve = flags["approveReviewPassedRuns"]
        let merge = flags["autoMergeOnApproval"]
        if approve != nil || merge != nil {
            autopilot.approvalGate = .fromLegacy(approveReviewPassedRuns: approve ?? autopilot.approveReviewPassedRuns,
                                               autoMergeOnApproval: merge ?? autopilot.autoMergeOnApproval)
        }
        guard let raw = json["approvalGate"] as? String else { return nil }
        guard let gate = ApprovalGate(rawValue: raw) else {
            return .error("\"approvalGate\" must be \"propose\" or \"land\"", status: 400)
        }
        autopilot.approvalGate = gate
        return nil
    }

    /// Put the project's caps, cost margin and behaviour flags back to their
    /// built-in defaults — the way out of a session where a driver tuned the knobs
    /// and can no longer tell what was changed. The worker/reviewer assignment
    /// survives, so autopilot stays runnable. Responds with the full config, same
    /// shape as `GET`/`PUT`.
    /// The optional strings a `PUT` may set or clear: a value sets one, `null`
    /// clears it, and an absent key leaves it alone like every other field.
    /// `baseBranch` also reads `""` as cleared — its setter trims and turns an
    /// empty name into nil — because a driver that built the body from a text
    /// field sends `""` where one built from JSON sends `null`, and neither
    /// means "run on a branch called nothing". Null puts the project back on
    /// the checkout's own `HEAD`, which is the default.
    nonisolated private static let clearableStringFields = [
        "worktreeSetupCommand", "baseBranch"
    ]

    private static func applyClearableString(_ key: String, from json: [String: Any], to autopilot: BacklogAutopilot) {
        let value = json[key] as? String
        switch key {
        case "baseBranch": autopilot.baseBranch = value
        default: autopilot.worktreeSetupCommand = value
        }
    }

    func resetAutopilot(body: Data) -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String else {
            return .error("Body must include \"project\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        // Mid-run the caps are actively enforced against the running item; clearing
        // them out from under it would silently unbound a run in flight.
        // And say what this verb is: an operator reaching for it to clear a
        // stuck run wiped a project's autonomy, budget and verify command on
        // 2026-09-19 and the run survived — the name invites exactly that.
        guard entry.autopilot.status == .idle else {
            return .error("Autopilot is running for this project — reset changes the configuration, not the run; "
                          + "end the run with POST /v1/runs/{runId}/cancel first, or wait for it to finish", status: 409)
        }
        entry.autopilot.resetConfigToDefaults()
        return .json(Self.autopilotConfig(entry))
    }

    /// Hold the queue after the item in flight finishes — the headless equivalent of
    /// the Autopilot tab's pause button, and the missing half of a driver's control
    /// loop: until now an external caller could start a run but only stop it from the
    /// UI. Pausing does not interrupt the current item; it lands at the next item
    /// boundary, so the run in flight still reaches its gate.
    func pauseAutopilot(body: Data) -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String else {
            return .error("Body must include \"project\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        guard entry.autopilot.status != .idle else {
            return .error("Autopilot is not running for this project", status: 409)
        }
        // Already paused is a no-op rather than a 409: a driver retrying after a
        // dropped connection must not have to distinguish "I paused it" from
        // "my first request got through".
        if !entry.autopilot.isHoldingQueue { entry.autopilot.pause() }
        return .json(["project": entry.session.project.rootURL.lastPathComponent, "autopilot": "paused"])
    }

    /// Pick the project back up, whichever way it was held. Pausing is one act —
    /// `isPaused` above reads the human's paused switch on the fleet board the
    /// same as `BacklogAutopilot.pause()` — so lifting it has to be one call too;
    /// otherwise a parked project has no remedy at all, and `startRun`'s own
    /// refusal, which names this endpoint, would be naming a call that fails.
    ///
    /// The autopilot's half is read as `isHoldingQueue` rather than off its
    /// `status`: a pause taken while an item was in flight outlives that item
    /// now (`BacklogAutopilot.queueHeld`), and a project held with its queue
    /// already finished still has to be resumable.
    ///
    /// A project paused only by that switch has no queue to pick back up, so it
    /// answers 200 once the flag is cleared. A project
    /// whose autopilot is paused (with or without the fleet board's pause alongside it)
    /// still answers 202 immediately, same as before: the remaining items run in
    /// the background — poll `GET /v1/runs/{runId}` (or start a run and watch its
    /// events) for the live status. `resumed` says which hold this call lifted.
    func resumeAutopilot(body: Data) -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String else {
            return .error("Body must include \"project\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        let autopilot = entry.autopilot
        let isAutopilotPaused = autopilot.isHoldingQueue
        let isProjectPaused = entry.session.project.isPaused
        guard isAutopilotPaused || isProjectPaused else {
            return .error(
                "Autopilot is not paused for this project (status: \(Self.statusLabel(autopilot.status)))",
                status: 409
            )
        }
        if isProjectPaused, let refusal = Self.liftProjectPause(entry) { return refusal }
        let name = entry.session.project.rootURL.lastPathComponent
        guard isAutopilotPaused else {
            return .json(["project": name, "autopilot": "idle", "resumed": "paused"], status: 200)
        }
        Task { await autopilot.resume() }
        let resumed = isProjectPaused ? "both" : "autopilot"
        return .json(["project": name, "autopilot": "resuming", "resumed": resumed], status: 202)
    }

    /// Clears the project's own pause, or answers with why its settings could
    /// not be written.
    private static func liftProjectPause(_ entry: ControlSessionRegistry.Entry) -> HTTPServer.Response? {
        do {
            try entry.session.project.setPaused(false, goal: entry.session.project.goal)
            return nil
        } catch {
            return .error(error.localizedDescription, status: 422)
        }
    }
}
