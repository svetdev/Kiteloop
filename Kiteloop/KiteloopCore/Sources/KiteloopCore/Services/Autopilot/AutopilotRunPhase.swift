import Foundation

/// The boundaries a run crosses, one structured log line each. The in-memory
/// `log` buffer holds only the last `logCapacity` lines and dies with the
/// app; these go to the unified log, which is what's left to reconstruct an
/// unattended marathon from afterwards:
///
///     log stream --predicate 'subsystem == "ai.kasatkin.kiteloop"
///                             AND category == "backlog-autopilot"'
///
/// The raw values are the log's contract — anything grepping or parsing the
/// stream keys off them, so rename with the same care as a public API.
package enum AutopilotRunPhase: String, CaseIterable {
    case runStart = "run.start"
    case itemStart = "item.start"
    /// An item the retry ceiling had retired was picked up anyway, because a
    /// release discounted the attempts that retired it.
    case itemRelease = "item.release"
    case worker = "worker.start"
    /// The worker was told, once, that it had changed no files — before it
    /// handed off, while it could still act (`EmptyDiffHandoff`).
    case workerEmptyDiff = "worker.empty-diff"
    /// An operator handed the worker a note mid-run (`RunSteerNote`). Its own
    /// phase because a run someone steered and a run that ran unattended are
    /// different runs, and a merged diff can't be attributed without knowing
    /// which it was.
    case workerSteer = "worker.steer"
    /// The app is running the item's own `verify:` on the run's tree —
    /// the pre-review gate's measurement, and the salvage re-check, which
    /// are one command run one way (`measureVerify`). Its own phase
    /// because it is the one stretch of a run where nothing is talking to
    /// a model: a build that takes the whole of `verifyTimeout` used to
    /// leave the rail on `worker` with its clock ageing, so a run
    /// deliberately building read as a worker gone quiet.
    case verify = "verify.start"
    case reviewer = "reviewer.start"
    /// The reviewer answered without a machine-readable verdict and was asked
    /// once for one. Its own phase so an extraction failure is countable
    /// rather than inferred from a run that ended strangely.
    case reviewerClarify = "reviewer.clarify"
    /// The follow-up ask's own clock ran out before it restated a verdict
    /// — resolved rather than failed (`WorkflowNode.TimeoutFallback`), so
    /// this records that it happened without the item ever reaching
    /// `itemAbort`.
    case reviewerClarifyTimeout = "reviewer.clarify-timeout"
    /// The watchdog ended the item in flight (session cost cap, stall, or no
    /// work to review). Every line under this phase is an item that stopped
    /// here — counting them counts endings.
    case itemAbort = "item.abort"
    /// The item crossed its own cost cap and the run **continued** — the item
    /// cap is advisory by design, so this records an overrun, not an ending.
    /// Its own phase precisely so it isn't counted as one: a run that
    /// outgrew its estimate and then finished normally must not read as an
    /// aborted run to anything grepping the stream.
    case itemOverBudget = "item.over-budget"
    /// The item's spend crossed `CostGovernor.Readout.warnThreshold` of its
    /// effective cap while still under it — the first sign a run is heading
    /// for `itemAbort`/`itemOverBudget`, early enough that a person watching
    /// could raise the cap or cancel cheaply. Once per item.
    case itemNearCap = "item.near-cap"
    case itemEnd = "item.end"
    /// A worker/reviewer session restarted because the item it just ran
    /// produced nothing (`noWorkBlockLimit`).
    case agentRestart = "agent.restart"
    case merge = "merge"
    /// The merge gate is queued behind another merge on the same project
    /// (`WorktreeManager.MergeGateLock`) and has not started verifying
    /// anything yet. Its own phase because a merge that is waiting and a
    /// merge that is running cost different things and mean different
    /// things to whoever is watching: without it, a queued gate read as a
    /// gate already verifying.
    case mergeWaiting = "merge.waiting"
    /// A finished run's branch was published as a pull request — or wasn't,
    /// and why (`openPullRequest`).
    case pullRequest = "pull-request"
    /// How following that pull request's checks ended — green, given up on,
    /// timed out (`PullRequestChecks`). One line per terminal state, so a
    /// night's runs can be counted by how many reached the gate green.
    case pullRequestChecks = "pull-request.checks"
    /// One fix round: a failing check handed back to the worker.
    case pullRequestFix = "pull-request.fix"
    /// How the one pass over the pull request's unresolved review threads
    /// ended — the tally of what it fixed and what it answered, or why it
    /// didn't run (`PullRequestComments`).
    case pullRequestComments = "pull-request.comments"
    case runPause = "run.pause"
    /// A run the usage limit stopped, parked back to `ready` — its own
    /// phase, so the ledger never reads it as a failure.
    case itemParked = "item.parked"
    case runEnd = "run.end"
}
