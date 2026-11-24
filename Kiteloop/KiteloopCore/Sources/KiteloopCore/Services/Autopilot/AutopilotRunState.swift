import Foundation

package enum AutopilotStatus: Equatable {
    case idle
    case running(itemIndex: Int, total: Int)
    case reviewing(itemIndex: Int, total: Int, attempt: Int)
    case paused

    /// The one word for this status — what the control API reports and what a
    /// refusal names. One mapping, so the API and the run log can't drift.
    package var label: String {
        switch self {
        case .idle: return "idle"
        case .running: return "running"
        case .reviewing: return "reviewing"
        case .paused: return "paused"
        }
    }
}

/// A run actually in flight, and what it is — the answer to "what do you
/// think you're running?".
///
/// `status` alone cannot answer that: it is a flag the run loop sets and
/// clears, and every path that leaves it set with nothing behind it turns
/// into a project that refuses work forever. This is derived from the two
/// things that can only be true while something is running, so it cannot go
/// stale on its own.
package struct InFlightRun: Equatable {
    package var itemID: String?
    package var itemTitle: String?
    /// The workflow execution driving it, once one exists. Nil in the gap
    /// between the loop picking an item up and the workflow spinning up.
    package var executionID: String?
    /// When this item became the one in flight — the "since when" half of
    /// "what are you running?". Nil only when the run was staged rather than
    /// started (a test seam), since a real pickup always stamps it.
    package var startedAt: Date?

    /// How a refusal names it. A 409 that can't say what it is running is
    /// unfalsifiable from the outside — naming it is what makes a stale
    /// claim obvious immediately.
    package var summary: String {
        let what: String
        switch (itemID, itemTitle) {
        case (let id?, let title?): what = "\(id) (\(title))"
        case (let id?, nil): what = id
        default: what = "an item"
        }
        guard let executionID else { return "running \(what)" }
        return "running \(what) as run \(executionID)"
    }

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(itemID: String? = nil, itemTitle: String? = nil, executionID: String? = nil, startedAt: Date? = nil) {
        self.itemID = itemID
        self.itemTitle = itemTitle
        self.executionID = executionID
        self.startedAt = startedAt
    }
}

/// What this autopilot is doing right now, in the form an operator asks for
/// it: is a run in flight, on what, since when — and does the autopilot's own
/// `status` agree with the answer.
///
/// Derived from `inFlightRun()`, the same call the busy guard makes, so a
/// project that reports `running` here is exactly a project that would refuse
/// the next run request. Two answers that can disagree is the failure this
/// exists to prevent, not a second view of it.
package struct AutopilotRunState: Equatable {
    /// The four states a project can be in, as one word.
    ///
    /// `held` and `inconsistent` are both "not running with a non-idle
    /// status", and telling them apart is the whole point: a `held` queue has
    /// items and a `resume` that picks them up, while an `inconsistent` one
    /// is a claim with nothing behind it — the state that had a project
    /// refusing every item with no run to wait for.
    ///
    /// `starting` is the fifth: a start that was accepted and is still
    /// checking before its first item runs. It read as `idle` with one
    /// held item and no reason — for seven minutes on 2026-11-10, while
    /// the base was put through the merge-verify.
    package enum Phase: String {
        case idle, starting, running, held, inconsistent
    }

    package var phase: Phase
    /// The run itself, present exactly when `phase == .running`.
    package var inFlight: InFlightRun?
    /// What `status` reads, so a caller can compare the claim against the
    /// fact rather than take either on trust.
    package var statusLabel: String
    /// Items still queued from the current index on, the one in flight
    /// included — so for a `held` queue this is exactly what a resume would
    /// pick up, and it is the same count `reconcileStatus` reports abandoning.
    package var heldItems: Int
    /// Why the phase is what it is, when that isn't self-evident — set for
    /// `held` and `inconsistent`, nil for the two states that need no
    /// explanation.
    package var detail: String?

    /// Whether a run is actually in flight. The busy guard refuses a new run
    /// on exactly this condition.
    package var isRunning: Bool { phase == .running }

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(phase: Phase, inFlight: InFlightRun? = nil, statusLabel: String, heldItems: Int, detail: String? = nil) {
        self.phase = phase
        self.inFlight = inFlight
        self.statusLabel = statusLabel
        self.heldItems = heldItems
        self.detail = detail
    }
}

/// What became of a `start()` — said by the gate that decided it, and kept as
/// a value so nobody has to infer it from the log.
///
/// `POST /v1/runs` used to infer it from `log.last`, which is a narration and
/// not a cause. Four seconds into a start the last line is the cost
/// governor's informational cap statement, so a run that was spinning up
/// perfectly normally was reported as `Run did not start: Cost cap: $8.00` —
/// with a 422, which a driver correctly reads as permanent, so the item was
/// dropped from its rotation while the run it named was executing.
package struct StartOutcome: Equatable {

    /// Which gate refused, or nil when the queue was accepted and the run
    /// began. The cases are the `reason` field `logPhase(.runStart, …)`
    /// already records, so the value and the log say the same word.
    package enum Refusal: String {
        /// A run is already executing for this project.
        case runInFlight = "run-in-flight"
        /// An autonomous start met a spent daily ceiling.
        case dailyBudget = "daily-budget"
        /// An autonomous start met the project's own day or month budget,
        /// or the worker's or the reviewer's, spent (`ProjectSpendBudgets`).
        case spendBudget = "spend-budget"
        /// The session's budget is spent, so the queue would be held before
        /// its first item began. Cleared by a resume, which opens a fresh
        /// session ledger — a condition of the moment, like the one above.
        case sessionCap = "session-cap"
        /// No orchestrator or backlog view model wired up.
        case notConfigured = "not-configured"
        case noWorkerOrReviewer = "no-worker-or-reviewer"
        case noBacklog = "no-backlog"
        /// The pickup gates took every selected item: wrong status, not
        /// ready, retired, or not grounded. The one refusal that is about
        /// the *item* rather than the moment.
        case noRunnableItems = "no-runnable-items"
        case noAgentSession = "no-agent-session"
        /// The fleet-wide hold is on — the same flag `POST /v1/runs`
        /// answers 409 over. Lifted by a resume, like the session cap
        /// above; unlike it, nothing here is project-specific.
        case fleetQuiesced = "fleet-quiesced"
        /// This project itself is paused — either a human parked it on the
        /// fleet board (`KiteloopProject.isPaused`) or its own queue is held
        /// (`pause()`, `POST /v1/autopilot/pause`). Project-specific,
        /// unlike the fleet-wide hold above; lifted the same way, by a
        /// resume.
        case paused = "paused"
        /// Every gate let the queue through and the run still ended with
        /// no workflow execution created — the item failed before its
        /// workflow began, or the queue was held at its first item. Not a
        /// gate's verdict but the absence of a run, said so that a caller
        /// waiting for an id is told there will not be one.
        case workflowDidNotStart = "workflow-did-not-start"
    }

    /// Which `start()` this answers. Monotonic per autopilot, so a caller
    /// that noted the count before it asked can tell this outcome from the
    /// one before it without consulting a clock.
    package let attempt: Int
    /// Nil when the run began.
    package let refusal: Refusal?
    /// The deciding gate's own words, written down at the moment it decided
    /// rather than whatever the log happens to say when someone reads it.
    package let detail: String

    package var isAccepted: Bool { refusal == nil }

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(attempt: Int, refusal: Refusal?, detail: String) {
        self.attempt = attempt
        self.refusal = refusal
        self.detail = detail
    }
}

/// What a `start()` came to, for a caller that has to answer for it: the
/// execution it created, or why there is none. Never "not yet" — a start
/// that is still deciding has no value of this type, and
/// `awaitStartDecision(afterAttempt:)` is suspended until it does.
package enum StartDecision: Equatable {
    /// The workflow exists; this is the id it is addressable by.
    case started(executionID: String)
    /// No execution was created, in the words of whatever decided that.
    case refused(StartOutcome)
}

package struct AutopilotLogEntry: Identifiable {
    package let id = UUID()
    package let timestamp: Date
    package let message: String

    package init(timestamp: Date, message: String) {
        self.timestamp = timestamp
        self.message = message
    }
}
