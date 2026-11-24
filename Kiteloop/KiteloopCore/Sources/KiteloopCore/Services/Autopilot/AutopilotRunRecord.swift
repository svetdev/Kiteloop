import Foundation

package struct ExecutionSpan: Identifiable {
    package let id = UUID()
    package let nodeID: String
    package let agentName: String
    package let startedAt: Date
    package var completedAt: Date?
    package var outcome: SpanOutcome?

    package init(nodeID: String, agentName: String, startedAt: Date, completedAt: Date? = nil, outcome: SpanOutcome? = nil) {
        self.nodeID = nodeID
        self.agentName = agentName
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.outcome = outcome
    }

    package enum SpanOutcome {
        case success
        case failed(String)
        case running
    }

    package var isRunning: Bool { completedAt == nil }
    package var duration: TimeInterval {
        (completedAt ?? Date()).timeIntervalSince(startedAt)
    }
}

package struct AutopilotRunRecord: Codable, Identifiable {
    package let id: String
    package let startedAt: Date
    package var completedAt: Date?
    package var items: [ItemRecord]
    package var workerAgentName: String
    package var reviewerAgentName: String

    package init(id: String, startedAt: Date, completedAt: Date? = nil, items: [ItemRecord], workerAgentName: String, reviewerAgentName: String) {
        self.id = id
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.items = items
        self.workerAgentName = workerAgentName
        self.reviewerAgentName = reviewerAgentName
    }

    /// The run's headline quality figure: the mean of the items the judge
    /// actually scored. Nil when none were (judge off, all cancelled, or a
    /// record written before scores were kept).
    package var qualityBadge: QualityBadge? { QualityBadge.average(of: items.map(\.qualityScore)) }

    /// Why the run has no badge, when the judge was asked and failed. Only
    /// reported for a run where *nothing* was scored: one scored item is
    /// enough for a badge, and that badge — averaged over what was actually
    /// judged — is the honest figure to show.
    package var judgeUnavailable: JudgeUnavailability? {
        guard qualityBadge == nil else { return nil }
        return items.compactMap(\.judgeUnavailable).first { $0.isFailure }
    }

    package struct ItemRecord: Codable, Identifiable {
        package let id: String
        package let title: String
        package let outcome: String
        package let duration: TimeInterval
        package let executionID: String?
        /// Judge's overall score (0–1). Optional so history written before the
        /// judge existed still decodes; nil means unscored, not zero.
        package var qualityScore: Double?
        /// The branch the item's work landed on, when the run was isolated and
        /// the branch outlived it. Optional for the same reason as the score:
        /// history written before this existed still decodes.
        package var branch: String?
        /// Why the item has no score — a `JudgeUnavailability`
        /// raw value, set when the judge was asked and didn't deliver. Kept
        /// as a string rather than the enum so a reason written by a newer
        /// build can't fail the whole history file's decode.
        package var judgeUnavailableReason: String?
        /// What the worker said as it finished, on a run that produced no
        /// work — see `ItemResult.closingMessage`. Optional for the same
        /// reason as the fields above: history written before this existed
        /// still decodes.
        package var closingMessage: String?
        /// `automatic` when the run itself resolved the item's approval
        /// gate (`approveReviewPassedRuns`), absent when it did not — which
        /// includes every item a person accepted, since that happens after
        /// this row is written. A string rather than the enum for the same
        /// reason as `judgeUnavailableReason`: a word written by a newer
        /// build must not fail the whole history file's decode.
        package var approval: String?
        /// Whether the run's own merge landed the branch, and the commit it
        /// became — see `ItemResult.merged`. Absent when the run attempted
        /// no merge, and on history written before the field existed.
        package var merged: Bool?
        package var mergeCommit: String?

        package init(id: String, title: String, outcome: String, duration: TimeInterval, executionID: String?, qualityScore: Double? = nil, branch: String? = nil, judgeUnavailableReason: String? = nil, closingMessage: String? = nil, approval: String? = nil, merged: Bool? = nil, mergeCommit: String? = nil) {
            self.id = id
            self.title = title
            self.outcome = outcome
            self.duration = duration
            self.executionID = executionID
            self.qualityScore = qualityScore
            self.branch = branch
            self.judgeUnavailableReason = judgeUnavailableReason
            self.closingMessage = closingMessage
            self.approval = approval
            self.merged = merged
            self.mergeCommit = mergeCommit
        }

        /// `judgeUnavailableReason` as the enum, when it is one this build
        /// knows about. Computed, so it stays off the wire.
        package var judgeUnavailable: JudgeUnavailability? {
            judgeUnavailableReason.flatMap(JudgeUnavailability.init(rawValue:))
        }
    }
}

/// A finished item's branch as the history rows present it: the ref to show,
/// plus the worktree path when one is still on disk to open. Worktrees only
/// survive a blocked item (kept for inspection) — after a successful run the
/// branch itself is all there is left to point at, which is why the path is
/// optional rather than the whole link being.
package struct BranchLink: Equatable, Sendable {
    /// Full ref, e.g. `kiteloop/ui-branch-link` — what you'd type at git.
    package let branch: String
    /// The ref without the `kiteloop/` prefix every autopilot branch carries.
    /// Rows are narrow and the prefix is the same on all of them.
    package let shortName: String
    /// Non-nil only while the item's worktree directory still exists.
    package let worktreePath: URL?

    package init(branch: String, shortName: String, worktreePath: URL?) {
        self.branch = branch
        self.shortName = shortName
        self.worktreePath = worktreePath
    }
}

/// The judge's advisory score as the run list shows it — a 0–100 figure plus
/// the band that colours it. Advisory only: a low score never blocked
/// anything, so the badge informs, it doesn't accuse.
package struct QualityBadge: Equatable, Sendable {
    /// Clamped to 0…1 on the way in — a judge that answers 1.4 shouldn't
    /// render as "140".
    package let score: Double

    package init(score: Double) { self.score = min(max(score, 0), 1) }

    package enum Band { case good, fair, poor }

    /// Rounded percentage, e.g. 0.925 → "93". No "%" — the badge is labelled
    /// "Q" and a percent sign reads like a pass rate.
    package var text: String { "\(Int((score * 100).rounded()))" }

    /// The rubric wants four dimensions broadly satisfied, so ≥ 0.8 is the
    /// bar for "as asked". Below half means the judge found the work wrong,
    /// not merely rough — worth looking at even though nothing was blocked.
    package var band: Band {
        if score >= 0.8 { return .good }
        if score >= 0.5 { return .fair }
        return .poor
    }

    /// Mean of the scores that exist. Unscored items are skipped rather than
    /// counted as zero, which would drag a run down for the judge being off.
    package static func average(of scores: [Double?]) -> QualityBadge? {
        let scored = scores.compactMap { $0 }
        guard !scored.isEmpty else { return nil }
        return QualityBadge(score: scored.reduce(0, +) / Double(scored.count))
    }
}
