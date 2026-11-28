import Foundation
import KiteloopAgents

/// What an aggregate over the metric index is grouped by.
///
/// A closed set rather than a caller-supplied column, because the value is
/// interpolated into the `GROUP BY` — the enum *is* the whitelist.
package enum MetricGrouping: String, Sendable, CaseIterable {
    /// One group per declared item size (`S`, `M`, …).
    case size
    case epic
    case outcome
    /// One group per project, keyed by its canonical root path.
    case project
    /// One group per calendar day the run *finished*, in the machine's own time
    /// zone — the day a human asking "what did last night cost" means.
    case day
    /// One group per model the run's turns ran on, as the CLI reported it.
    case model
    /// The whole selection as a single group. `GET /v1/metrics?aggregate=total`.
    case total
    /// One group per workflow role — `worker`, `reviewer`. Unlike every case
    /// above this aggregates **turns**, not runs: a role is a property of the
    /// turn that incurred the spend, and a run has several.
    case role

    /// Whether this dimension groups turns rather than runs — the two answer
    /// with different shapes, since a turn has no reviewer retries to count.
    package var isTurnDimension: Bool { self == .role }

    /// The indexed column it groups on. Nil for `total`, which has no column.
    package var column: String? {
        switch self {
        case .size: "declared_size"
        case .epic: "epic"
        case .outcome: "outcome"
        case .project: "project_id"
        case .day: "day"
        case .model: "model"
        case .role: "role"
        case .total: nil
        }
    }

    /// What a NULL in the grouped column is reported as. A run with no epic is a
    /// real group — dropping it would silently shrink the totals.
    package static let unknownKey = "unknown"
}

/// One group of an aggregate over indexed runs.
///
/// Sums and counts only. Every field that can be "not recorded" stays optional,
/// for the reason `TaskMetricRecord` gives: a run whose usage never arrived must
/// not read as a run that consumed nothing.
package struct RunAggregate: Sendable, Equatable {
    /// The grouped value — `MetricGrouping.unknownKey` when the column was NULL.
    package let key: String
    package let runs: Int
    /// Sum of the cost each run reported.
    package let costUSD: Double
    /// Sum of the cost re-derived from token counters, over the runs that had
    /// them. Nil when no run in the group did.
    package let derivedCostUSD: Double?
    package let durationSeconds: Double
    package let reviewerRetries: Int
    /// Runs whose work landed on main. `merged` is optional per record and an
    /// unknown counts as not merged, matching `PortfolioReport`.
    package let merged: Int
    /// Runs that left work behind — the denominator any cost-per-item worth
    /// quoting is taken over.
    package let producedWork: Int
    /// The four counters summed over the runs that recorded any. Nil when none did.
    package let usage: TokenUsage?
    /// How many runs contributed to `usage` — the honest denominator for it,
    /// which is not `runs` whenever some runs predate token capture.
    package let runsWithUsage: Int

    package var avgCostUSD: Double? { runs == 0 ? nil : costUSD / Double(runs) }
    package var avgDurationSeconds: Double? { runs == 0 ? nil : durationSeconds / Double(runs) }
    package var avgReviewerRetries: Double? { runs == 0 ? nil : Double(reviewerRetries) / Double(runs) }

    /// Reported spend divided by the runs that actually produced work — the
    /// number "cost per item" means. Nil when nothing in the group produced any,
    /// because dividing by the runs that built nothing answers a different
    /// question than the one asked.
    package var costPerProducedRunUSD: Double? {
        producedWork == 0 ? nil : costUSD / Double(producedWork)
    }

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(key: String, runs: Int, costUSD: Double, derivedCostUSD: Double?, durationSeconds: Double, reviewerRetries: Int, merged: Int, producedWork: Int, usage: TokenUsage?, runsWithUsage: Int) {
        self.key = key
        self.runs = runs
        self.costUSD = costUSD
        self.derivedCostUSD = derivedCostUSD
        self.durationSeconds = durationSeconds
        self.reviewerRetries = reviewerRetries
        self.merged = merged
        self.producedWork = producedWork
        self.usage = usage
        self.runsWithUsage = runsWithUsage
    }
}

/// One group of an aggregate over indexed turns — the level spend is actually
/// incurred at, and the only level at which "what share of this went to review"
/// can be answered.
package struct TurnAggregate: Sendable, Equatable {
    package let key: String
    package let turns: Int
    package let costUSD: Double
    package let derivedCostUSD: Double?
    package let durationSeconds: Double
    package let usage: TokenUsage?
    package let turnsWithUsage: Int

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(key: String, turns: Int, costUSD: Double, derivedCostUSD: Double?, durationSeconds: Double, usage: TokenUsage?, turnsWithUsage: Int) {
        self.key = key
        self.turns = turns
        self.costUSD = costUSD
        self.derivedCostUSD = derivedCostUSD
        self.durationSeconds = durationSeconds
        self.usage = usage
        self.turnsWithUsage = turnsWithUsage
    }
}

/// One indexed line of a run's transcript.
///
/// The projection `MetricIndex` keeps of a `RunTranscriptStore.Record`: enough
/// to say what the record was, who produced it and when, without holding the
/// payload. `text` is the record's own words for the two kinds a diagnostic
/// query reads — an agent's message and an error — and nil for every other kind,
/// whose payload stays in the JSONL line the row was read from.
package struct TranscriptEntry: Sendable, Equatable {
    /// The recorded message's own id, which is what makes replay idempotent.
    package let id: String
    package let projectID: String
    /// The run this record belongs to.
    package let executionID: String
    /// The workflow node that produced it — `worker`, `reviewer`.
    package let role: String
    package let agentID: String
    package let sender: Sender
    package let kind: Kind
    /// The tool a call, an approval or a permission prompt names. Nil otherwise.
    package let toolName: String?
    package let recordedAt: Date
    /// The record's words, for the kinds that are indexed with them.
    package let text: String?
    /// The size of the line in the log — what the payload left there costs.
    package let byteCount: Int

    /// Who produced the record. The prompt that opened a run sits in the same
    /// file as the answer to it, and "the worker said nothing" is a statement
    /// about the answers only.
    package enum Sender: String, Sendable, CaseIterable {
        case human
        case agent
        case system
    }

    /// The `Message.Content` case the record carried, flattened to a column so a
    /// query can filter on it without decoding the message.
    package enum Kind: String, Sendable, CaseIterable {
        case text
        case thinking
        case toolCall
        case toolResult
        case approval
        case permissionPrompt
        case mcpAuthRequest
        case image
        case error
        case systemEvent
    }

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(id: String, projectID: String, executionID: String, role: String, agentID: String, sender: Sender, kind: Kind, toolName: String?, recordedAt: Date, text: String?, byteCount: Int) {
        self.id = id
        self.projectID = projectID
        self.executionID = executionID
        self.role = role
        self.agentID = agentID
        self.sender = sender
        self.kind = kind
        self.toolName = toolName
        self.recordedAt = recordedAt
        self.text = text
        self.byteCount = byteCount
    }
}

/// A measured run joined to what its transcript says about it.
///
/// The shape both transcript-against-run questions answer in: "which runs this
/// week produced nothing, and what did the worker say as it finished" and "which
/// runs had a worker that said nothing at all". The counts are what separate
/// those two — a nil `closingMessage` with records behind it is a worker that
/// worked and never summed up, and a nil one with `agentRecordCount == 0` is a
/// session that died.
package struct RunTranscriptSummary: Sendable, Equatable {
    package let runID: String
    package let projectID: String
    package let itemID: String
    package let title: String
    package let executionID: String?
    package let completedAt: Date
    package let outcome: String
    /// `TaskMetricRecord.producedWork` as it was derived at ingest.
    package let producedWork: Bool
    /// Indexed records for the run, across every role.
    package let recordCount: Int
    /// Indexed records for the queried role.
    package let roleRecordCount: Int
    /// Records the queried role's *agent* produced — its own output, not the
    /// prompt it was given.
    package let agentRecordCount: Int
    /// The last thing the role's agent said, in full. `RunClosingMessage.condensed`
    /// is the one-line form a log or a note quotes it in.
    package let closingMessage: String?
    package let closingMessageAt: Date?

    /// Whether anything at all was indexed for this run. False means the
    /// transcript was never written or has been pruned — `RunTranscriptStore`
    /// is what tells those apart.
    package var hasTranscript: Bool { recordCount > 0 }

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(runID: String, projectID: String, itemID: String, title: String, executionID: String?, completedAt: Date, outcome: String, producedWork: Bool, recordCount: Int, roleRecordCount: Int, agentRecordCount: Int, closingMessage: String?, closingMessageAt: Date?) {
        self.runID = runID
        self.projectID = projectID
        self.itemID = itemID
        self.title = title
        self.executionID = executionID
        self.completedAt = completedAt
        self.outcome = outcome
        self.producedWork = producedWork
        self.recordCount = recordCount
        self.roleRecordCount = roleRecordCount
        self.agentRecordCount = agentRecordCount
        self.closingMessage = closingMessage
        self.closingMessageAt = closingMessageAt
    }
}
