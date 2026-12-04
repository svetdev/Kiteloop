import Foundation
import KiteloopCore
import os.log

/// The coordinator area of the control API: which handler answers each route.
@MainActor
struct CoordinatorEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) -> HTTPServer.Response {
        switch route {
        case .getCoordinatorRefill: return server.coordinatorRefill(limit: req.query["limit"])
        case .setCoordinatorRefill: return server.setCoordinatorRefill(body: req.body)
        case .getCoordinatorScheduling: return server.coordinatorScheduling(limit: req.query["limit"])
        case .setCoordinatorScheduling: return server.setCoordinatorScheduling(body: req.body)
        case .listProposals, .approveProposal, .dismissProposal: return KiteloopControlServer.proposalsGone
        default: return KiteloopControlServer.notThisArea(route)
        }
    }
}

/// The coordinator: queue refill and autonomous run scheduling.
extension KiteloopControlServer {
    /// Set any field. Each is optional and an omitted one is left alone; the
    /// defaults (off, uncapped) are what a caller gets by never sending
    /// anything, and only an explicit `enabled: true` starts the loop.
    ///
    /// `mode` — advisory mode's retired knob — is tolerated and ignored, so a
    /// driver still sending it keeps working; it is documented as deprecated.
    func setCoordinatorRefill(body: Data) -> HTTPServer.Response {
        guard let queueRefill else { return Self.refillUnavailable }
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return .error("Body must be a JSON object", status: 400)
        }
        // In this order, each applied before the next is read: the ceilings
        // first, and `enabled` last, so switching on starts the loop against
        // the ceiling sent with it rather than the previous one.
        let refusal = setRefillDailyBudget(json, on: queueRefill)
            ?? setRefillPasses(json, on: queueRefill)
            ?? setRefillInterval(json, on: queueRefill)
            ?? setRefillPolicy(json, on: queueRefill)
            ?? setRefillEnabled(json, on: queueRefill)
        return refusal ?? .json(Self.refillPayload(queueRefill))
    }

    /// `dailyBudgetUSD`: nullable, so an explicit null is how a caller clears
    /// it — distinct from omitting the field, which leaves it as it was.
    /// Deprecated alias since the ceilings merged: this writes the one shared
    /// daily number (the portfolio's), same as the scheduling PUT. Kept for
    /// contract stability; docs point callers there.
    private func setRefillDailyBudget(_ json: [String: Any], on queueRefill: CoordinatorQueueRefill) -> HTTPServer.Response? {
        guard let raw = json["dailyBudgetUSD"] else { return nil }
        let capUSD = raw as? Double
        guard raw is NSNull || (capUSD ?? 0) > 0 else {
            return .error("\"dailyBudgetUSD\" must be a positive number or null", status: 400)
        }
        queueRefill.setBudgetLimits(capUSD: .some(capUSD))
        queueRefill.globalConfigStoreForBudgetAlias?.setDailyBudgetUSD(capUSD)
        return nil
    }

    /// `maxPasses`: how many grooming passes the day allows. Nothing could set
    /// this before, so a portfolio that groomed twelve times went quiet for the
    /// rest of the day with its cost ceiling untouched — on 2026-08-10 the
    /// passes ran out at $0.00 of $125 and every queue drained behind it.
    private func setRefillPasses(_ json: [String: Any], on queueRefill: CoordinatorQueueRefill) -> HTTPServer.Response? {
        guard let raw = json["maxPasses"] else { return nil }
        guard let passes = raw as? Int, passes > 0 else {
            return .error("\"maxPasses\" must be a positive integer", status: 400)
        }
        queueRefill.setBudgetLimits(maxPasses: .some(passes))
        return nil
    }

    /// `checkIntervalSeconds`: how fast an emptied queue gets refilled. On
    /// 2026-08-11 two projects sat idle with empty queues having spent 2 of 60
    /// passes and $2.46 of $125: neither ceiling was binding, the constant
    /// interval was. Assigning it restarts the timer, so the next pass comes
    /// on the new cadence.
    private func setRefillInterval(_ json: [String: Any], on queueRefill: CoordinatorQueueRefill) -> HTTPServer.Response? {
        guard let raw = json["checkIntervalSeconds"] else { return nil }
        guard let seconds = raw as? Int, Self.refillIntervalRange.contains(TimeInterval(seconds)) else {
            return .error(Self.badRefillInterval, status: 400)
        }
        queueRefill.checkInterval = TimeInterval(seconds)
        return nil
    }

    /// The selection policy — how empty is empty, how full is full enough, and
    /// how much of the fleet one pass serves. Read into one copy and assigned
    /// once, so a body that gets one field wrong leaves the whole policy as it
    /// found it.
    private func setRefillPolicy(_ json: [String: Any], on queueRefill: CoordinatorQueueRefill) -> HTTPServer.Response? {
        var policy = queueRefill.policy
        for field in Self.refillPolicyFields {
            guard let raw = json[field.name] else { continue }
            guard let value = raw as? Int, field.range.contains(value) else {
                return .error(Self.badRefillPolicyField(field), status: 400)
            }
            policy[keyPath: field.field] = value
        }
        queueRefill.policy = policy
        return nil
    }

    /// `enabled`. Arming is gated on the ceiling it will spend against — read
    /// after the budget writes, so one call can set both. Already-armed state
    /// is not re-judged (`AutonomyArming`); the same words show on the panel's
    /// toggle.
    private func setRefillEnabled(_ json: [String: Any], on queueRefill: CoordinatorQueueRefill) -> HTTPServer.Response? {
        switch Self.boolField(json, "enabled") {
        case .absent:
            return nil
        case .invalid(let key):
            return Self.invalidBool(key)
        case .value(let enabled):
            if enabled, !queueRefill.enabled,
               let refusal = AutonomyArming.armGrooming(dailyBudgetUSD: queueRefill.sharedDailyCeilingUSD) {
                return .error(refusal.message, status: 422)
            }
            queueRefill.enabled = enabled
            return nil
        }
    }

    private static var refillUnavailable: HTTPServer.Response {
        .error("Queue refill is unavailable — no refill loop attached", status: 503)
    }

    private static let refillIntervalRange = CoordinatorQueueRefill.Defaults.checkIntervalRange

    /// Names the range, so a rejected value tells the caller what would be taken
    /// instead of only that this wasn't. A fraction, a negative and a zero all
    /// land here: none of them is an integer in the range.
    private static var badRefillInterval: String {
        "\"checkIntervalSeconds\" must be an integer in "
            + "\(Int(refillIntervalRange.lowerBound))…\(Int(refillIntervalRange.upperBound))"
    }

    /// One writable field of `QueueRefill.Policy`: its name on the wire, what it
    /// may be set to, and where it lands. A table rather than four near-identical
    /// blocks, so the reply, the validation and the document are all read off the
    /// same list and cannot describe different endpoints.
    private struct RefillPolicyField: Sendable {
        let name: String
        let range: ClosedRange<Int>
        /// Where the value lands. A key path rather than a closure so the table
        /// is a value the document's tests can read without the main actor.
        let field: any WritableKeyPath<QueueRefill.Policy, Int> & Sendable
    }

    /// The upper bounds are a sanity ceiling rather than a considered depth: a
    /// driver should not be able to ask one pass for a thousand specs, or to
    /// fan a pass out across a fleet it cannot finish before the deadline ends
    /// it. `threshold` starts at zero — "only refill a queue that is completely
    /// empty" is a policy someone may want; the rest start at one, since a target
    /// of nothing, a pass that files nothing and a pass that serves no project
    /// are all ways of switching the loop off without saying so.
    nonisolated private static let refillPolicyFields: [RefillPolicyField] = [
        RefillPolicyField(name: "threshold", range: 0...50, field: \.threshold),
        RefillPolicyField(name: "targetDepth", range: 1...50, field: \.targetDepth),
        RefillPolicyField(name: "maxItemsPerPass", range: 1...50, field: \.maxItemsPerPass),
        RefillPolicyField(name: "maxProjectsPerPass", range: 1...50, field: \.maxProjectsPerPass)
    ]

    /// Every writable policy field's name, for whoever declares the endpoint.
    nonisolated static let refillPolicyFieldNames = refillPolicyFields.map(\.name)

    /// Names the range the way `badRefillInterval` does, so a rejected value says
    /// what would have been taken instead of only that this wasn't.
    nonisolated private static func badRefillPolicyField(_ field: RefillPolicyField) -> String {
        "\"\(field.name)\" must be an integer in "
            + "\(field.range.lowerBound)…\(field.range.upperBound)"
    }

    /// Both ceilings, not just the money one. `maxPasses` was the only writable
    /// field this reply left out, so an operator who raised it got a 200 that
    /// looked exactly like a 200 for a body the endpoint had ignored — and the
    /// ceiling that stops grooming first is the one worth being able to read back.
    private static func refillPayload(_ refill: CoordinatorQueueRefill) -> [String: Any] {
        [
            "enabled": refill.enabled,
            // The shared ceiling — one number bounds grooming and running
            // alike; "groomingSpentTodayUSD" is this loop's own draw from it.
            "dailyBudgetUSD": refill.sharedDailyCeilingUSD ?? NSNull(),
            "groomingSpentTodayUSD": refill.budget.spentUSD,
            "maxPasses": refill.budget.maxPasses ?? NSNull(),
            "checkIntervalSeconds": Int(refill.checkInterval),
            // Sanitized, like GET's: a caller that set a target below the
            // threshold has to read back the policy a pass will actually apply,
            // not the one it sent.
            "policy": policyPayload(refill.policy.sanitized)
        ]
    }

    /// The selection policy, in the one shape both `GET` and `PUT` answer with.
    private static func policyPayload(_ policy: QueueRefill.Policy) -> [String: Any] {
        [
            "threshold": policy.threshold,
            "targetDepth": policy.targetDepth,
            "maxItemsPerPass": policy.maxItemsPerPass,
            "maxProjectsPerPass": policy.maxProjectsPerPass
        ]
    }

    /// What the portfolio-level queue-refill loop has been doing: its current
    /// settings, the day's budget, and the most recent passes newest first.
    ///
    /// This is the answer to the failure it was built for — a loop that ran for
    /// minutes filing nothing, with every input verifiably fine, and no way to
    /// tell whether it held, drafted nothing, or fell over in the model call.
    /// A hold is reported like any other pass, with the reason it held.
    ///
    /// The history is in memory and bounded (`maxPassHistory`), so it starts empty
    /// after a restart and only reaches back so far; the durable record of what
    /// was groomed is the ledger and the portfolio report.
    func coordinatorRefill(limit: String?) -> HTTPServer.Response {
        guard let refill = queueRefill else { return Self.refillUnavailable }
        guard let limit = Self.parseHistoryLimit(limit) else {
            return .error("\"limit\" must be an integer in \(Self.historyLimitRange)", status: 400)
        }
        let budget = refill.budget
        // Sanitized, because that's the policy a pass actually applies —
        // reporting the raw one would explain a decision it didn't make.
        let policy = refill.policy.sanitized
        let recent = refill.passHistory.suffix(limit).reversed()
        let inFlight = refill.inFlightPass
        return .json([
            "enabled": refill.enabled,
            "passInFlight": refill.isPassing,
            // Since when, and how long a pass may run before it is ended. The
            // bare flag was the whole answer once, and on 2026-08-12 it read
            // `true` for 2h22m beside a healthy budget and a healthy pass count:
            // nothing in this reply said the loop had stopped, because nothing
            // in it could be compared against anything.
            "passInFlightSince": inFlight.map { Self.iso.string(from: $0.startedAt) } as Any,
            "passStage": inFlight?.stage.rawValue as Any,
            "passStalled": refill.stallNotice() != nil,
            "passDeadlineSeconds": Int(refill.passDeadline),
            "checkIntervalSeconds": Int(refill.checkInterval),
            "policy": Self.policyPayload(policy),
            "budget": [
                "spentUSD": budget.spentUSD,
                "capUSD": budget.capUSD as Any,
                "passesUsed": budget.passes,
                "maxPasses": budget.maxPasses as Any,
                // Beside the passes rather than inside them: `passStalled`
                // above answers "right now" and goes back to false as soon as
                // the deadline ends a stuck pass, so this is the standing
                // reading — how much of today's grooming was scheduled, spent
                // a pass and filed nothing. Always present, `0` included.
                "abandonedPasses": budget.abandonedPasses,
                // The local calendar day these counters describe, not the
                // instant `budget.day` happens to store — `Budget.rolled`
                // zeroes at local midnight, so the date must agree with that.
                "day": DayKey.string(for: budget.day),
                "exhausted": budget.isExhausted,
                // Null while there's budget left — the same phrasing a refusal
                // would record.
                "exhaustionReason": budget.exhaustionReason as Any
            ],
            "historyLimit": CoordinatorQueueRefill.maxPassHistory,
            "count": recent.count,
            "passes": recent.map(Self.refillPassJSON)
        ])
    }

    /// One pass. `outcome` is the tag to switch on; `detail` is the same line the
    /// log and the Activity feed carry. The count fields are present only for the
    /// outcome that has them, so a `filed` pass is never confused with a `held` one
    /// reporting zeroes.
    private static func refillPassJSON(_ record: CoordinatorQueueRefill.PassRecord) -> [String: Any] {
        var json: [String: Any] = [
            "at": iso.string(from: record.at),
            "outcome": record.outcome.kind,
            "detail": record.summary,
            "project": record.project as Any
        ]
        if let hold = record.outcome.hold {
            json["hold"] = hold.kind
            json["reason"] = hold.reason
        }
        switch record.outcome {
        case .filed(_, let ready, let drafts, let refused):
            json["ready"] = ready
            json["drafts"] = drafts
            // Always, including zero: a reader comparing what a pass groomed
            // with what it filed needs the third number to be present rather
            // than inferred from its absence.
            json["refused"] = refused
        case .triaged(_, let tally):
            json["retry"] = tally.retry
            json["regroom"] = tally.regroom
            json["escalate"] = tally.escalate
        case .abandoned(_, let stage, let ranFor, let why):
            // A pass that was ended rather than finished. `stage` is the
            // diagnostic — an unattended night that lost a pass needs to know
            // which call it was in, not only that it lost one.
            json["stage"] = stage.rawValue
            json["ranForSeconds"] = Int(ranFor.rounded())
            json["abandonedBecause"] = why.rawValue
        case .disabled, .held, .noDrafts:
            break
        }
        return json
    }

    // MARK: - Autonomous run scheduling

    /// What the scheduler is doing and what it has started: the kill switch,
    /// the day's ceiling, the breaker, and the recent starts newest first.
    ///
    /// This is how a night is read back — every autonomous start says which
    /// project and item it chose, why it chose them, what the budget was at the
    /// time and how the run ended. The list is bounded (`maxStartHistory`) but
    /// not lost to a restart: it is read back at launch from
    /// `~/.kiteloop/coordinator-starts.jsonl`, with a start whose process died
    /// mid-run reported as `interrupted`.
    func coordinatorScheduling(limit: String?) -> HTTPServer.Response {
        guard let runScheduler else { return Self.schedulingUnavailable }
        guard let limit = Self.parseHistoryLimit(limit) else {
            return .error("\"limit\" must be an integer in \(Self.historyLimitRange)", status: 400)
        }
        let budget = runScheduler.dailyBudget
        let recent = runScheduler.startHistory.suffix(limit).reversed()
        let active = runScheduler.holds.active
        // Null rather than "" when nothing is held: the field says whether there
        // is a reason, and an empty string is a reason nobody wrote down.
        let heldReason: String? = active.isEmpty
            ? nil : active.map(\.reason).joined(separator: "; ")
        let json: [String: Any] = [
            "enabled": runScheduler.enabled,
            "checkIntervalSeconds": Int(runScheduler.checkInterval),
            "startInFlight": runScheduler.isStarting,
            "startsInFlight": runScheduler.startsInFlight.count,
            "maxConcurrentRuns": runScheduler.maxConcurrentRuns,
            // How often the watchdog rebuilt a loop that had stopped looking
            // since launch — zero on a healthy app.
            "rearms": runScheduler.rearmCount,
            // Still keyed `breaker`, because `resetBreaker` is still the lever
            // that clears it and a reader has to be able to find the two
            // together. What it reports is no longer a fleet-wide latch: `holds`
            // is one entry per project that is withholding starts, and `open`
            // is simply whether there are any.
            "breaker": [
                "open": !active.isEmpty,
                "reason": heldReason as Any,
                "holds": active.map(Self.holdJSON)
            ],
            "budget": [
                "budgetUSD": budget.budgetUSD as Any,
                "spentTodayUSD": budget.spentUSD,
                "remainingUSD": budget.remainingUSD as Any,
                "exhausted": budget.isExhausted
            ],
            "lastDecision": runScheduler.lastDecision.map {
                ["kind": $0.kind, "detail": $0.summary]
            } as Any,
            "historyLimit": CoordinatorRunScheduler.maxStartHistory,
            "count": recent.count,
            "starts": recent.map(Self.startJSON)
        ]
        return .json(json)
    }

    /// The kill switch, the portfolio's daily ceiling, and the way to clear
    /// every autonomous hold. Every field is optional; sending none reports the
    /// state unchanged, and only an explicit `enabled: true` ever starts runs.
    /// The two booleans a scheduling write may carry, each absent, present or
    /// malformed — one refusal names the first malformed one.
    private static func schedulingSwitches(_ json: [String: Any])
        -> (reset: Bool?, enabled: Bool?, refusal: HTTPServer.Response?) {
        var reset: Bool?
        switch boolField(json, "resetBreaker") {
        case .absent: reset = nil
        case .invalid(let key): return (nil, nil, invalidBool(key))
        case .value(let value): reset = value
        }
        switch boolField(json, "enabled") {
        case .absent: return (reset, nil, nil)
        case .invalid(let key): return (nil, nil, invalidBool(key))
        case .value(let value): return (reset, value, nil)
        }
    }

    func setCoordinatorScheduling(body: Data) -> HTTPServer.Response {
        guard let runScheduler else { return Self.schedulingUnavailable }
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return .error("Body must be a JSON object", status: 400)
        }
        // Both switches are read before either is applied: clearing the holds
        // on the way to refusing the rest of the body would be the one write a
        // caller most wants back.
        let switches = Self.schedulingSwitches(json)
        if let refusal = switches.refusal { return refusal }
        let reset = switches.reset
        let enabled = switches.enabled
        if let refusal = Self.applySchedulingLimits(json, to: runScheduler) { return refusal }
        if reset == true { runScheduler.resetBreaker() }
        // Last, so switching on starts against holds this call may just have
        // cleared. (Flipping the switch clears them too — turning it back on is
        // a human saying they've seen the failures.)
        if let enabled, let refusal = Self.applySchedulingSwitch(enabled, to: runScheduler) { return refusal }
        return coordinatorScheduling(limit: nil)
    }

    /// Arming is gated on the ceiling it will spend against — read after the
    /// budget write, so one call can set both; already-armed state is not
    /// re-judged. Answers with the refusal, or `nil` when the switch landed.
    private static func applySchedulingSwitch(_ enabled: Bool,
                                              to runScheduler: CoordinatorRunScheduler) -> HTTPServer.Response? {
        if enabled, !runScheduler.enabled,
           let refusal = AutonomyArming.armScheduling(dailyBudgetUSD: runScheduler.portfolioDailyBudgetUSD) {
            return .error(refusal.message, status: 422)
        }
        runScheduler.enabled = enabled
        return nil
    }

    /// The portfolio ceiling and the concurrency cap a scheduling write may
    /// carry, applied in that order: a bad ceiling stops the write there, a bad
    /// cap stops it after the ceiling landed. Answers with the refusal, or `nil`
    /// when both landed.
    ///
    /// The portfolio ceiling, which until now had no route at all: raising it
    /// meant stopping the app and hand-editing global-config.json. Written
    /// before the switch, so one call can raise the budget and switch back on.
    private static func applySchedulingLimits(_ json: [String: Any],
                                              to runScheduler: CoordinatorRunScheduler) -> HTTPServer.Response? {
        if let raw = json["dailyBudgetUSD"] {
            switch parseNullableBudget(raw) {
            case .invalid: return invalidBudget()
            case .cleared: runScheduler.portfolioDailyBudgetUSD = nil
            case .ceiling(let usd): runScheduler.portfolioDailyBudgetUSD = usd
            }
        }
        if let raw = json["maxConcurrentRuns"] {
            guard let count = raw as? Int, CoordinatorRunScheduler.concurrentRunsRange.contains(count) else {
                return .error("\"maxConcurrentRuns\" must be an integer in \(CoordinatorRunScheduler.concurrentRunsRange)", status: 400)
            }
            runScheduler.maxConcurrentRuns = count
        }
        return nil
    }

    private static var schedulingUnavailable: HTTPServer.Response {
        .error("Run scheduling is unavailable — no scheduler attached", status: 503)
    }

    /// One autonomous start. `why` is the choice, not a restatement of the
    /// outcome: a night that picked the wrong project reads as a bad reason
    /// rather than as a mystery.
    private static func startJSON(_ record: CoordinatorRunScheduler.StartRecord) -> [String: Any] {
        [
            "at": iso.string(from: record.at),
            "project": record.project,
            "item": record.itemID,
            "title": record.itemTitle,
            "why": record.why,
            "budget": record.budgetText,
            "outcome": record.outcome,
            "finishedAt": record.finishedAt.map(iso.string(from:)) as Any
        ]
    }

    // MARK: - Coordinator proposals (retired)

    /// Advisory mode retired, and its inbox with it: grooming either files
    /// (switch on, within the gates and the shared ceiling) or doesn't (switch
    /// off), so there is nothing to list, approve or dismiss. The three routes
    /// stay registered to answer **410 Gone** with this note — a named,
    /// permanent ending — rather than vanishing into a 404 a driver would read
    /// as its own typo.
    static let proposalsRetiredNote = "Advisory mode retired: the proposals inbox is gone. "
        + "Grooming files gated drafts directly while it is on — read what passes filed "
        + "via GET /v1/coordinator/refill."

    static var proposalsGone: HTTPServer.Response {
        .error(proposalsRetiredNote, status: 410)
    }
}
