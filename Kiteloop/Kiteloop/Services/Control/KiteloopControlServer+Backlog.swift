import Foundation
import KiteloopCore
import os.log

/// The backlog area of the control API: which handler answers each route.
@MainActor
struct BacklogEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .listBacklog, .backlogItemDetail, .backlogItemDiff, .listTemplates:
            return await read(route, req)
        case .approveBacklogItem, .landBacklogItem:
            return await BacklogGateEndpoints(server: server).answer(route, req)
        case .stampTemplate, .fileBacklogItem:
            return await BacklogFilingEndpoints(server: server).answer(route, req)
        case .listMetrics, .listEstimates, .listGrooming, .portfolioReport:
            return await MetricsEndpoints(server: server).answer(route, req)
        default:
            return await write(route, req)
        }
    }

    private func read(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .listBacklog: return await server.listBacklog(project: req.query["project"])
        case .backlogItemDetail: return server.backlogItemDetail(query: req.query)
        case .backlogItemDiff: return await server.backlogItemDiff(query: req.query)
        case .listTemplates: return server.listTemplates(project: req.query["project"])
        default: return KiteloopControlServer.notThisArea(route)
        }
    }

    private func write(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .releaseBacklogItem: return server.releaseBacklogItem(body: req.body)
        case .refreshBacklogItem: return await server.refreshBacklogItem(body: req.body)
        case .groomBacklogItem: return server.groomBacklogItem(body: req.body)
        case .moveBacklogItem: return server.moveBacklogItem(body: req.body)
        case .setBacklogItemLane: return server.setBacklogItemLane(body: req.body)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }
}

/// Reading a project's backlog and moving its items.
extension KiteloopControlServer {
    /// One backlog item with the Definition-of-Ready verdict on it, and the epic
    /// it sits under.
    struct JudgedItem {
        let epic: String
        let item: BacklogItem
        /// Nil for anything that isn't `ready` — see `judgedBacklog`.
        let verdict: DefinitionOfReady.Verdict?
        /// The groomed detail the verdict was read from, kept rather than
        /// discarded so the retry ceiling can fingerprint the item's spec
        /// without parsing the same file off disk a second time. Nil for the
        /// same items `verdict` is, and for a `ready` item with no detail file.
        var detail: BacklogItemDetail?
    }

    /// The project's backlog, flattened across epics — and, for the items a run
    /// could actually be started on, whether autopilot would take them.
    ///
    /// An item triaged to `ready` but never groomed is indistinguishable from a
    /// runnable one by id/title/status alone, so a headless driver used to find
    /// out by posting a run and reading back the generic 422. `ready`/`notReady`
    /// answer that before anything is started, straight from
    /// `DefinitionOfReady` via `judgedBacklog` — the same gate `BacklogAutopilot`
    /// filters its queue with, and the same verdicts `GET /v1/projects` counts
    /// its `queue.runnable` off, so a rule change there shows up here without
    /// touching this handler and the two endpoints cannot come to disagree about
    /// what runnable means.
    ///
    /// Grooming is only half of what pickup asks, though, so `retired` reports
    /// the other half: `RetryCeiling`'s verdict on the item's recorded history.
    /// A groomed item whose last few attempts all produced nothing is refused at
    /// pickup exactly like an ungroomed one, and reporting it `"ready": true`
    /// left a headless driver posting runs autopilot silently declined — the
    /// same "find out by starting it" loop `ready`/`notReady` removed for
    /// grooming. Judged with the release and the spec fingerprint pickup judges
    /// it with (`BacklogAutopilot.retryCeilingVerdict`), so an item a human
    /// released, or one rewritten since its empty attempts, reads runnable here
    /// the moment it is runnable there.
    ///
    /// `strandedWork` answers the opposite end of the item's life: which `done`
    /// items never actually merged. See `StrandedWorkSweep` for why that costs a
    /// bounded number of git calls rather than one per done item, and why it
    /// reports rather than merges.
    func listBacklog(project: String?) async -> HTTPServer.Response {
        guard let project else { return .error("Missing ?project=", status: 400) }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        let backlogViewModel = entry.session.backlogViewModel
        let judged = Self.judgedBacklog(backlogViewModel)
        // The ledger the ceiling is counted from, read once for the whole
        // listing rather than per item. Nil without a metric store: nothing has
        // recorded an attempt this build can see, and counting an empty history
        // would answer "never retired" as if it had been asked.
        let projectPath = entry.session.project.rootURL.path(percentEncoded: false)
        let ceilingRecords = metricStore?.records
        let items = judged.map { judgedItem -> [String: Any] in
            var json = Self.listedJSON(judgedItem)
            // Whether this item's branch still merges onto the project's
            // current base — present only at the gate, where the question
            // means anything, and only once something has actually checked
            // (a live-tree project, or one whose gate item predates this
            // build, has nothing cached yet).
            json.merge(Self.gateFields(item: judgedItem.item, backlog: backlogViewModel)) { _, new in new }
            json.merge(readinessFields(judgedItem, projectPath: projectPath, records: ceilingRecords)) { _, new in new }
            return json
        }
        // The lines the parser refused, alongside the ones it accepted. Without
        // them a headless driver reads a backlog shorter than the file and takes
        // the difference for work that does not exist — the panel has shown this
        // as a banner since `BacklogParseIssue` landed. Always present, so an
        // empty array distinguishes a clean file from a build that never
        // reported them.
        let issues = backlogViewModel.parseIssues.map { issue -> [String: Any] in
            ["line": issue.line, "text": issue.text, "reason": issue.reason]
        }
        let strandedWork = await Self.strandedWork(among: judged, in: entry)
        return .json(["project": entry.session.project.rootURL.lastPathComponent,
                      "items": items, "issues": issues,
                      "strandedWork": Self.strandedWorkJSON(strandedWork)])
    }

    /// What the line itself says about an item, before any verdict on it.
    static func listedJSON(_ judged: JudgedItem) -> [String: Any] {
        let item = judged.item
        var json: [String: Any] = [
            "id": item.id,
            "title": item.title,
            "epic": judged.epic,
            "status": item.status.rawValue,
            "size": item.size?.rawValue as Any, "lane": item.lane.rawValue
        ]
        // Lineage, when the item records any: enough for a driver to
        // group children under the item they came out of without
        // re-reading BACKLOG.md itself.
        if let from = item.from { json["from"] = from }
        // Sequencing, as written on the line — reported for every item
        // rather than only the `ready` ones, because it is a fact about
        // the item and not a verdict on it.
        if !item.needs.isEmpty { json["needs"] = item.needs }
        return json
    }

    /// Whether pickup would take the item, and why not when it would not.
    /// Empty for an item the grooming gate does not judge: the retry ceiling
    /// is a verdict on attempts at picking the item up, which is a question
    /// only a `ready` item is asked.
    private func readinessFields(_ judged: JudgedItem, projectPath: String,
                                 records: [TaskMetricRecord]?) -> [String: Any] {
        guard let verdict = judged.verdict else { return [:] }
        let item = judged.item
        let ceiling = records.map { records in
            RetryCeiling.evaluate(
                itemID: item.id, projectPath: projectPath, records: records,
                releasedAt: groomingLedger?.latestRelease(itemID: item.id, projectPath: projectPath),
                specFingerprint: RetryCeiling.specFingerprint(item: item, detail: judged.detail))
        }
        return Self.readinessFields(verdict: verdict, ceiling: ceiling)
    }

    /// The grooming verdict and the retry ceiling as one answer.
    ///
    /// The ceiling's reason is named separately from the grooming clauses, and
    /// after them: an item can be both ungroomed and retired, and the two ask
    /// for different work — one is a section to write, the other a release or
    /// a rewrite. `retired` appears only when it is, like `notReady` — but the
    /// count whenever it is known, so a driver can see a streak building
    /// towards the ceiling rather than only the moment it lands.
    static func readinessFields(verdict: DefinitionOfReady.Verdict,
                                ceiling: RetryCeiling.Verdict?) -> [String: Any] {
        let isRetired = ceiling?.isRetired == true
        var fields: [String: Any] = ["ready": verdict.isReady && !isRetired]
        var reasons = verdict.reasons
        if let ceiling {
            fields["noWorkAttempts"] = ceiling.noWorkAttempts
            if isRetired {
                fields["retired"] = true
                reasons.append(ceiling.summary)
            }
        }
        if !reasons.isEmpty { fields["notReady"] = reasons }
        return fields
    }

    /// Done items whose work never left a branch. Kiteloop has been able to
    /// tell for one item at a time since `ItemDisagreements` landed, in a view
    /// a person has to open — so the answer existed and nobody was given it,
    /// and two items were eventually found by walking the branch list by hand.
    /// Reported in the listing because that is where an unattended driver
    /// already looks.
    ///
    /// `statusByItemID` and `inFlightItemID` are for the sweep's other pass —
    /// a worktree dirty for an item nothing is coming back for — which needs
    /// to tell a run in flight and a `blocked` worktree kept for inspection
    /// (both normal) apart from every other stage (not).
    private static func strandedWork(among judged: [JudgedItem],
                                     in entry: ControlSessionRegistry.Entry) async -> StrandedWorkReport {
        await StrandedWorkSweep.read(
            projectRoot: entry.session.project.rootURL,
            doneItemIDs: judged.filter { $0.item.status == .done }.map(\.item.id),
            // Not `uniqueKeysWithValues`: a malformed backlog can parse two lines
            // to the same id (`issues` reports the line, but the item still
            // reaches here) — last one wins rather than crashing the listing.
            statusByItemID: Dictionary(judged.map { ($0.item.id, $0.item.status) }, uniquingKeysWith: { _, new in new }),
            inFlightItemID: await entry.autopilot.inFlightRun()?.itemID)
    }

    /// The sweep as the API reports it. Never an action — the finding is put in
    /// front of a person, and merging a branch this old is exactly the decision
    /// that needs one.
    private static func strandedWorkJSON(_ report: StrandedWorkReport) -> [String: Any] {
        var json: [String: Any] = [
            "count": report.count,
            // Always present, so "asked, and nothing is stranded" cannot be read
            // off a response that means "could not ask".
            "unreadable": report.unreadable,
            "doneItemsConsidered": report.doneItemsConsidered,
            "branchesExamined": report.branchesExamined,
            // The second pass: done items the branch listing did not name, whose
            // ref the sweep read to tell a branch tidied away after a merge from
            // one teardown dropped over unmerged work.
            "danglingCandidatesExamined": report.danglingCandidatesExamined,
            "items": report.stranded.map { item -> [String: Any] in
                var itemJSON: [String: Any] = [
                    "id": item.itemID, "branch": item.branch, "commitsAhead": item.commitsAhead,
                    "ledgerSays": item.ledgerSays, "gitSays": item.gitSays
                ]
                // Only the dirty-worktree finding carries these — the branch and
                // dangling-commit findings above are about a ref, not a directory.
                if let worktreePath = item.worktreePath { itemJSON["worktreePath"] = worktreePath }
                if let uncommittedFiles = item.uncommittedFiles {
                    itemJSON["uncommittedFiles"] = uncommittedFiles
                }
                return itemJSON
            }
        ]
        if report.unreadable { json["reason"] = StrandedWorkReport.unreadableReason }
        // Only when a budget actually bit. A sweep that stopped early must not
        // read like one that finished — either pass.
        if report.branchesNotExamined > 0 { json["branchesNotExamined"] = report.branchesNotExamined }
        if report.danglingCandidatesNotExamined > 0 {
            json["danglingCandidatesNotExamined"] = report.danglingCandidatesNotExamined
        }
        return json
    }

    /// Promote a groomed `draft` to `ready`, send a `ready` item back to
    /// `draft`, or lift a `blocked` item to either — the transition the app had
    /// no headless equivalent for.
    ///
    /// It was the one busy move with no verb: 92 drafts sat in this repo's
    /// backlog, most already carrying What/How/Validation, a `verify:` and a
    /// size, and the only way to advance one was the app's own list. A driver
    /// grooming a night's work had to edit `BACKLOG.md` on the shared branch by
    /// hand and rely on the file watcher.
    ///
    /// Deliberately only from `draft`, `ready` or `blocked`, and only to `ready`
    /// or `draft`. Every other transition belongs to something that already
    /// owns it — a run moves an item to `active`, a review to
    /// `awaiting-approval`, an approval to `done` — and a general status setter
    /// here would be a way to stamp any of those from outside the machinery
    /// that earns them.
    ///
    /// A promotion — `draft` to `ready` — is refused (422) when the item fails
    /// the Definition-of-Ready, with the clauses named, unless the body says
    /// `force: true`. It used to promote anything and leave the refusal to the
    /// next pickup: on 2026-09-12 five items were promoted that way, three were
    /// selected within seconds and refused for "no groomed detail file", and
    /// the queue read as work. Lifting a `blocked` item is not a promotion —
    /// the item was ready once — and `draft` is always allowed.
    func groomBacklogItem(body: Data) -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String,
              let itemId = (json["item"] as? String) ?? (json["itemId"] as? String) else {
            return .error("Body must include \"project\" and \"item\"", status: 400)
        }
        guard let target = Self.groomTarget(json) else {
            return .error("\"status\" must be \"ready\" or \"draft\"", status: 400)
        }
        switch openItem(project: project, itemId: itemId) {
        case .failure(let refusal):
            return refusal
        case .value(let found):
            return Self.groom(found.item, to: target, force: json["force"] as? Bool == true, in: found.entry)
        }
    }

    /// The status a groom asks for. `ready` is the default because promoting
    /// is what this is for; `draft` is how a promotion is taken back. Nil for
    /// any other status.
    static func groomTarget(_ json: [String: Any]) -> BacklogItemStatus? {
        let wanted = (json["status"] as? String) ?? BacklogItemStatus.ready.rawValue
        guard let target = BacklogItemStatus(rawValue: wanted), target == .ready || target == .draft else {
            return nil
        }
        return target
    }

    /// An open project and one of its backlog items, or the refusal that says
    /// which of the two is not there.
    func openItem(project: String, itemId: String)
        -> StampStep<(entry: ControlSessionRegistry.Entry, item: BacklogItem)> {
        guard let entry = registry.entry(forProject: project) else {
            return .failure(.error("Project not open in Kiteloop: \(project)", status: 409))
        }
        guard let item = itemFor(entry: entry, itemId: itemId) else {
            return .failure(.error("No backlog item '\(itemId)' in this project", status: 404))
        }
        return .value((entry, item))
    }

    /// Moves `item` to `target`, when it is somewhere a groom may move it from.
    ///
    /// Only from the other side of the same pair, or out of `blocked`. An
    /// item that is running, in review, at a gate or done is somewhere this
    /// verb has no business moving it from, and saying so beats silently
    /// reopening it. `blocked` is the exception because nothing else lifted
    /// it: a block was cleared by hand-editing the backlog file, which lost
    /// the reason — the view model keeps it as a Notes line.
    private static func groom(_ item: BacklogItem, to target: BacklogItemStatus, force: Bool,
                              in entry: ControlSessionRegistry.Entry) -> HTTPServer.Response {
        guard [.draft, .ready, .blocked].contains(item.status) else {
            return .error("Item is '\(item.status.rawValue)' — groom moves between draft and ready, and lifts blocked",
                          status: 409)
        }
        let backlog = entry.session.backlogViewModel
        if item.status == .draft, target == .ready, !force,
           let refusal = promotionRefusal(item: item, backlogViewModel: backlog) {
            return refusal
        }
        return groom(item, to: target, in: backlog)
    }

    func backlogItemDetail(query: [String: String]) -> HTTPServer.Response {
        guard let project = query["project"] else { return .error("Missing ?project=", status: 400) }
        guard let itemId = query["item"] else { return .error("Missing ?item=", status: 400) }
        switch openItem(project: project, itemId: itemId) {
        case .failure(let refusal): return refusal
        case .value(let found): return .json(Self.detailJSON(found.item, in: found.entry))
        }
    }

    /// One item with its epic and whatever its groomed detail file holds.
    private static func detailJSON(_ item: BacklogItem, in entry: ControlSessionRegistry.Entry) -> [String: Any] {
        var json: [String: Any] = ["id": item.id, "title": item.title, "status": item.status.rawValue]
        if let size = item.size { json["size"] = size.rawValue }
        if let epic = judgedBacklog(entry.session.backlogViewModel)
            .first(where: { $0.item.id == item.id })?.epic { json["epic"] = epic }
        if let detail = entry.session.backlogViewModel.loadDetail(for: item) {
            json.merge(groomedSections(of: detail)) { current, _ in current }
        }
        return json
    }

    /// The groomed detail file's sections, keyed as the endpoint reports them.
    /// Absent sections stay absent — the phone renders what exists.
    private static func groomedSections(of detail: BacklogItemDetail) -> [String: Any] {
        var json: [String: Any] = ["verify": detail.verifyCommands.map(\.cmd).joined(separator: "\n")]
        if let what = detail.what { json["what"] = what }
        if let approach = detail.approach { json["approach"] = approach }
        if !detail.acceptanceCriteria.isEmpty { json["acceptanceCriteria"] = detail.acceptanceCriteria }
        if !detail.outOfScope.isEmpty { json["outOfScope"] = detail.outOfScope }
        if let notes = detail.notes { json["notes"] = notes }
        if let why = detail.why { json["why"] = why }
        return json
    }

    /// The diff a human at the gate is approving: the item's autopilot branch
    /// against the project's current HEAD. Three-dot, so only the branch's own
    /// work shows — commits that landed on HEAD since the fork don't.
    ///
    /// The three gits run inside `Task.detached`, off the main actor: this
    /// handler answers the control API's HTTP socket, and `SubprocessOutput`'s
    /// own documentation says its calls block until git exits. `runDiffGit`
    /// hands back plain data rather than a `Response` — the latter carries an
    /// SSE stream closure that isn't `Sendable`, so it is built back here, on
    /// the actor the socket already runs on.
    func backlogItemDiff(query: [String: String]) async -> HTTPServer.Response {
        guard let project = query["project"] else { return .error("Missing ?project=", status: 400) }
        guard let itemId = query["item"] else { return .error("Missing ?item=", status: 400) }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        guard itemFor(entry: entry, itemId: itemId) != nil else {
            return .error("No backlog item '\(itemId)' in this project", status: 404)
        }
        let rootURL = entry.session.project.rootURL
        let root = rootURL.path(percentEncoded: false)
        let branch = WorktreeSession.branchName(for: itemId, projectRoot: entry.session.project.rootURL)
        let companions = entry.session.backlogViewModel.companions(forItemID: itemId, projectRoot: rootURL)
        let (result, companionDiffs) = await Task.detached(priority: .userInitiated) {
            (Self.runDiffGit(branch: branch, root: root),
             CompanionCheckouts.diffs(companions, itemID: itemId, projectRoot: rootURL))
        }.value
        guard !result.timedOut else {
            return .error("git timed out reading the diff for '\(branch)'", status: 504)
        }
        guard result.branchExists || !companionDiffs.isEmpty else {
            return .error("No branch '\(branch)' — the item ran in the live tree, or its branch is already merged and gone", status: 404)
        }
        return .json(Self.diffBody(itemId: itemId, branch: branch, stat: result.stat, patch: result.patch,
                                   companions: companionDiffs))
    }

    /// Each of the three gits the gate diff needs is killed rather than
    /// waited on past this — a hung `git diff` must not hold the human at the
    /// gate, or the control API behind it, forever.
    private nonisolated static let diffGitTimeout: TimeInterval = 30

    private static let diffPatchCap = 200_000

    /// What the three gits `backlogItemDiff` needs answered, off the main
    /// actor. Plain data only — no `HTTPServer.Response` — so it crosses back
    /// out of `Task.detached` without needing to be `Sendable` itself.
    private struct DiffGitResult: Sendable {
        var branchExists = false
        var timedOut = false
        var stat = ""
        var patch = ""
    }

    /// Runs the verify/stat/diff sequence with a deadline on each git, killing
    /// (with its descendants) whichever one outlives `diffGitTimeout` instead
    /// of waiting on it. `discardStandardError` because each answer is parsed
    /// as the diff itself, not read as a log.
    ///
    /// `nonisolated`: without it this inherits the enclosing class's
    /// `@MainActor`, and calling it from inside `Task.detached` would either
    /// fail to compile or hop straight back onto the main actor to run it —
    /// defeating the reason this exists.
    private nonisolated static func runDiffGit(branch: String, root: String) -> DiffGitResult {
        func git(_ arguments: [String]) -> (status: Int32, output: String, timedOut: Bool) {
            SubprocessOutput.runWithDeadline(
                executable: "/usr/bin/git",
                arguments: arguments,
                timeout: diffGitTimeout,
                discardStandardError: true
            )
        }
        let verify = git(["-C", root, "rev-parse", "--verify", "--quiet", branch])
        guard !verify.timedOut else { return DiffGitResult(timedOut: true) }
        guard verify.status == 0 else { return DiffGitResult() }
        let stat = git(["-C", root, "diff", "--stat", "HEAD...\(branch)"])
        guard !stat.timedOut else { return DiffGitResult(branchExists: true, timedOut: true) }
        let patch = git(["-C", root, "diff", "HEAD...\(branch)"])
        guard !patch.timedOut else {
            return DiffGitResult(branchExists: true, timedOut: true, stat: stat.output)
        }
        return DiffGitResult(branchExists: true, stat: stat.output, patch: patch.output)
    }

    /// One diff for the person at the gate. An item that spans companion
    /// repositories (ADR-0005) carries each one's diff after the project's
    /// own, under a heading naming the repository, in the same `stat` and
    /// `patch` a single-repository item fills — so a reader of those two
    /// fields sees all of it — and again per repository under `repos`.
    static func diffBody(itemId: String, branch: String, stat: String, patch: String,
                         companions: [CompanionCheckouts.RepoDiff] = []) -> [String: Any] {
        var stat = stat
        if !companions.isEmpty {
            stat = [stat, CompanionCheckouts.combined(companions, \.stat)].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        // Cut in both parts when it is too long, never only at the end where
        // the companions are — the person approving sees every repository.
        let (patch, truncated) = CompanionCheckouts.fitted(
            own: patch, companions: CompanionCheckouts.combined(companions, \.patch), limit: diffPatchCap)
        var body: [String: Any] = ["item": itemId, "branch": branch, "stat": stat, "patch": patch, "truncated": truncated]
        if !companions.isEmpty {
            body["repos"] = companions.map {
                ["name": $0.name, "path": "\(CompanionRepo.directory)/\($0.name)", "branch": $0.branch,
                 "stat": $0.stat, "files": $0.files] as [String: Any]
            }
        }
        return body
    }

    func moveBacklogItem(body: Data) -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String,
              let itemId = (json["item"] as? String) ?? (json["itemId"] as? String) else {
            return .error("Body must include \"project\" and \"item\"", status: 400)
        }
        let before = json["before"] as? String
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        guard let item = itemFor(entry: entry, itemId: itemId) else {
            return .error("No backlog item '\(itemId)' in this project", status: 404)
        }
        // Reordering a finished item is meaningless, and moving one would only
        // rewrite history's order; everything still in play may be prioritised.
        guard item.status != .done else {
            return .error("Item is done — order only matters for work still in play", status: 409)
        }
        if let before, itemFor(entry: entry, itemId: before) == nil {
            return .error("No backlog item '\(before)' to move in front of", status: 404)
        }
        entry.session.backlogViewModel.moveItem(itemID: itemId, before: before)
        return .json([
            "item": itemId,
            "before": before as Any,
            "moved": true,
        ])
    }

    /// Puts an item in the `now` or `later` lane. Unlike a move, the item keeps
    /// its place in its epic: only the `lane:now` mark on its line changes.
    func setBacklogItemLane(body: Data) -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String,
              let itemId = (json["item"] as? String) ?? (json["itemId"] as? String),
              let laneName = json["lane"] as? String else {
            return .error("Body must include \"project\", \"item\" and \"lane\"", status: 400)
        }
        guard let lane = BacklogLane(rawValue: laneName) else {
            return .error("\"lane\" must be \"now\" or \"later\", not \"\(laneName)\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        guard let item = itemFor(entry: entry, itemId: itemId) else {
            return .error("No backlog item '\(itemId)' in this project", status: 404)
        }
        guard item.status != .done else {
            return .error("Item is done — the lane only matters for work still in play", status: 409)
        }
        if item.lane != lane {
            entry.session.backlogViewModel.updateItemLane(itemID: itemId, lane: lane)
        }
        return .json([
            "item": itemId,
            "was": item.lane.rawValue,
            "lane": lane.rawValue,
            "changed": item.lane != lane,
        ])
    }

    /// Lifts the retry ceiling's refusal on an item, on a human's say-so.
    ///
    /// The other half of `RetryCeiling` — without it, an item retired for
    /// producing nothing three times could never run again, because a retired
    /// item cannot run and only a run could clear the count. Re-grooming the item
    /// releases it by itself (its attempts were made against different wording);
    /// this is for the item a human wants re-attempted exactly as it stands.
    ///
    /// Deliberately not gated on the item being retired. Releasing a runnable
    /// item is a no-op the response reports as such (`wasRetired: false`), and a
    /// 409 there would mean a driver has to reproduce the ceiling's arithmetic to
    /// know whether it's allowed to ask.
    func releaseBacklogItem(body: Data) -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String,
              let itemId = (json["item"] as? String) ?? (json["itemId"] as? String) else {
            return .error("Body must include \"project\" and \"item\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        guard let groomingLedger else {
            return .error("Cannot release — no grooming ledger attached to record it", status: 503)
        }
        guard itemFor(entry: entry, itemId: itemId) != nil else {
            return .error("No backlog item '\(itemId)' in this project", status: 404)
        }
        let outcome = RetryCeilingRelease.apply(
            itemID: itemId,
            projectPath: entry.session.project.rootURL.path(percentEncoded: false),
            projectName: entry.session.project.rootURL.lastPathComponent,
            source: "control API", reason: json["reason"] as? String,
            ledger: groomingLedger, backlog: entry.session.backlogViewModel,
            records: metricStore?.records ?? [])
        return .json([
            "item": itemId,
            "released": Self.iso.string(from: outcome.at),
            "wasRetired": outcome.wasRetired,
            "noWorkAttemptsBefore": outcome.noWorkAttemptsBefore,
            "noWorkAttempts": outcome.noWorkAttemptsAfter,
            "ceiling": RetryCeiling.limit,
        ])
    }

    /// Rebases a stale item at the gate by hand — the same bounded round the
    /// autopilot runs on its own once the project goes idle. 409 covers every
    /// reason there was nothing to do (not at the gate, no branch, already
    /// fresh, or already retired); a round that ran is 200 whether it
    /// succeeded, failed, or retired the item on its third failure — the
    /// request was answered, and `result` says what happened.
    func refreshBacklogItem(body: Data) async -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String,
              let itemId = (json["item"] as? String) ?? (json["itemId"] as? String) else {
            return .error("Body must include \"project\" and \"item\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        guard itemFor(entry: entry, itemId: itemId) != nil else {
            return .error("No backlog item '\(itemId)' in this project", status: 404)
        }
        switch await entry.autopilot.refreshGateItem(itemID: itemId) {
        case .refreshed:
            return .json(["item": itemId, "result": "refreshed"])
        case .retired:
            return .json([
                "item": itemId, "result": "retired",
                "detail": "three refresh rounds failed in a row — the item stays at the gate, stale",
            ])
        case .failed(let detail):
            return .json(["item": itemId, "result": "failed", "detail": detail])
        case .nothingToRefresh(let detail):
            return .error(detail, status: 409)
        }
    }
}
