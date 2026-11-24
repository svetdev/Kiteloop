import Foundation

package struct AutopilotItemResult: Identifiable {
    package let id: String
    package let title: String
    /// Mutable because the gate can still move it after the item's workflow
    /// has ended: an auto-merge, or an automatic approval, turns an
    /// `awaiting-approval` ending into `done` without rebuilding the result
    /// around it and dropping the fields filled in on the way here.
    package var outcome: Outcome
    package let duration: TimeInterval
    /// The workflow execution that produced this result. `id` is the *item*
    /// id, and an item run twice in one session appears twice under it — this
    /// is what tells the two entries apart, so a control-API run record is
    /// closed with the ending of the run it names rather than with whichever
    /// attempt finished last. Nil where no execution was ever started (the
    /// error path below `startWorkflow`), and on a result a test staged.
    package var executionID: String?
    package var branch: String?
    /// The judge's advisory overall score (0–1), filled in after the run when
    /// the judge is enabled and answered. Nil = not scored, which is not the
    /// same as a bad score and must never render as one.
    package var qualityScore: Double?
    /// Why there is no score, when the judge was asked and didn't deliver
    /// one. Nil when it did — or when nobody asked.
    package var judgeUnavailable: JudgeUnavailability?
    /// The worker's last words, on a run that produced no work — either its
    /// closing message or `RunClosingMessage.noOutput` when it said nothing.
    /// Nil on every other run: a run that delivered explains itself with its
    /// diff, and quoting the worker there would be noise.
    ///
    /// A field of its own rather than more text in `outcome`, because the
    /// outcome string is a `GROUP BY` column in the metric index
    /// (`MetricGrouping.outcome`) and free-form prose in it would shatter
    /// the largest bucket into one group per run.
    package var closingMessage: String?
    /// The pull request this run's branch was published as, when
    /// `openPullRequest` is on and one could be opened. Nil otherwise —
    /// including when the attempt was skipped, which is recorded in the
    /// item's Notes rather than here: there is no URL to link to.
    package var pullRequestURL: String?
    /// Who resolved this item's approval gate, when the run resolved it
    /// rather than parking it. Nil is the ordinary case and means "nobody
    /// did, here" — an item still at the gate, one that never reached it,
    /// or one a person approved later, which happens long after this
    /// result is written.
    package var approval: Approval?
    /// Where the item was left, for whoever asks that rather than how the
    /// run is filed: `outcome`, except that a claim the reviewer verified
    /// (`ClaimReview`) left its item done, not at the gate.
    package var settledOutcome: Outcome {
        if case .alreadyImplemented = outcome, approval == .automatic { return .done }
        return outcome
    }
    /// Whether this run's own merge landed the branch — true, false when
    /// one was attempted and refused, nil when none was attempted: a gate
    /// that waits for a person, or a project that never merges. A merge a
    /// person triggers later at the gate happens after this result is
    /// written, so nil says "not by this run", not "not merged".
    package var merged: Bool?
    /// The commit the branch became on the base when `merged` is true.
    package var mergeCommit: String?

    package init(id: String, title: String, outcome: Outcome, duration: TimeInterval, executionID: String? = nil, branch: String? = nil, qualityScore: Double? = nil, judgeUnavailable: JudgeUnavailability? = nil, closingMessage: String? = nil, pullRequestURL: String? = nil, approval: Approval? = nil, merged: Bool? = nil, mergeCommit: String? = nil) {
        self.id = id
        self.title = title
        self.outcome = outcome
        self.duration = duration
        self.executionID = executionID
        self.branch = branch
        self.qualityScore = qualityScore
        self.judgeUnavailable = judgeUnavailable
        self.closingMessage = closingMessage
        self.pullRequestURL = pullRequestURL
        self.approval = approval
        self.merged = merged
        self.mergeCommit = mergeCommit
    }
    package enum Outcome {
        case done
        case awaitingApproval
        case blocked(String)
        case cancelled
        /// The run changed no files and said why, with evidence: the worker
        /// believes the item is already built. A third ending, neither
        /// work-produced nor a failed attempt — the item is parked at the
        /// human gate carrying the claim, and `RetryCeiling` counts the run
        /// neither for nor against it. See
        /// `RunWorkEvidence.AlreadyImplementedClaim`.
        ///
        /// The claim's own words ride on `closingMessage`, and its evidence
        /// is written to the item's Notes, where the human at the gate will
        /// read it. Nothing is carried in the case itself, because the
        /// outcome is a `GROUP BY` column in the metric index and prose in
        /// it would shatter the bucket — the same reason `closingMessage`
        /// exists.
        case alreadyImplemented
        /// The run changed no files because the worker checked the item's
        /// `## Premise` against the tree and refuted it — the fourth ending,
        /// and the other answer *about* an item beside the claim above. It
        /// carries the worker's report (`PremiseReport.text`): the
        /// measurement is the result, and it is what the judge scores and
        /// the reviewer reads. `outcomeString` still files it under one
        /// word, so the metric index's `GROUP BY` bucket stays whole.
        ///
        /// 2026-09-03: an item asserted four functions qualified for a
        /// change; the run that measured, found one did and refused the
        /// other three was scored 0.55 as a diff that added no tests. The
        /// item is parked at the human gate with the report in its Notes,
        /// the worktree is kept, and `RetryCeiling` counts the run neither
        /// for nor against the item.
        case investigation(String)
        /// The account's usage limit stopped the run, not anything about
        /// the item: it goes back to `ready`, the run pauses until `until`,
        /// and `RetryCeiling` counts it neither for nor against the item.
        case usageLimitParked(until: Date)
    }
    /// The vocabulary the run record and the control API report an approval
    /// in. One case today: a human approval is not recorded here at all,
    /// and adding a `.human` case would claim a run knew something it never
    /// sees.
    package enum Approval: String, Codable { case automatic }
}
