import Foundation
import KiteloopCore
import os.log

/// The approval gate in the control API: which handler answers each route.
@MainActor
struct BacklogGateEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .approveBacklogItem: return await server.approveBacklogItem(body: req.body)
        case .landBacklogItem: return await server.landBacklogItem(body: req.body)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }
}

/// The approval gate: approving, landing and what an item at the gate reports.
extension KiteloopControlServer {
    func approveBacklogItem(body: Data) async -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String,
              let itemId = (json["item"] as? String) ?? (json["itemId"] as? String) else {
            return .error("Body must include \"project\" and \"item\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        let approve: Bool?
        switch Self.boolField(json, "approve", alias: "approved") {
        case .absent: approve = nil
        case .invalid(let key): return Self.invalidBool(key)
        case .value(let value): approve = value
        }
        let reason = json["reason"] as? String
        // Asked for by name, never inferred from the item's status: an approval
        // sent to an item that is not at its gate stays the 409 it always was.
        switch Self.boolField(json, DoneOutsideARun.field) {
        case .invalid(let key): return Self.invalidBool(key)
        case .value(true): return await markDoneOutsideARun(entry: entry, itemId: itemId, approve: approve, reason: reason)
        default: return await approveItem(entry: entry, itemId: itemId, approve: approve ?? true, reason: reason)
        }
    }

    /// Marks a `draft`, `ready` or `blocked` item done on the person's word
    /// that it was built outside a run — `DoneOutsideARun` decides, and names
    /// what it refuses. Nothing is merged and no verify runs: the reason goes
    /// to the item's Notes and the status changes, and the answer says that is
    /// all that happened.
    private func markDoneOutsideARun(entry: ControlSessionRegistry.Entry, itemId: String,
                                     approve: Bool?, reason: String?) async -> HTTPServer.Response {
        guard let item = itemFor(entry: entry, itemId: itemId) else {
            return .error("No backlog item '\(itemId)' in this project", status: 404)
        }
        func verdict(unmergedBranch: String?) -> DoneOutsideARun.Verdict {
            DoneOutsideARun.decide(itemID: itemId, status: item.status, approve: approve, reason: reason,
                                   unmergedBranch: unmergedBranch)
        }
        // Everything the request and the item's status can refuse is refused
        // before git is asked anything.
        if case .refused(let status, let why) = verdict(unmergedBranch: nil) {
            return .error(why, status: status)
        }
        let manager = WorktreeManager(projectRoot: entry.session.project.rootURL)
        let unmerged = await manager.hasUnmergedCommits(for: itemId, base: entry.autopilot.baseBranch)
        switch verdict(unmergedBranch: unmerged ? WorktreeSession.branchName(for: itemId, projectRoot: entry.session.project.rootURL) : nil) {
        case .refused(let status, let why):
            return .error(why, status: status)
        case .allowed(let note):
            let backlog = entry.session.backlogViewModel
            // The note first, as `unblock` does: it is the record of why, and
            // the status is what makes the item stop being looked at.
            let recorded = backlog.appendNote(itemID: itemId, note)
            backlog.markDone(itemID: itemId, queries: item.queries, cost: item.cost)
            return .json([
                "item": itemId, "was": item.status.rawValue, "status": BacklogItemStatus.done.rawValue,
                "resolved": "marked done", "merged": false, "verified": false,
                "noteRecorded": recorded, "detail": DoneOutsideARun.detail
            ])
        }
    }

    /// Merges a `done` item's branch that never landed — the merge half of an
    /// approval, taken later. An item reads `done` with its work still on a
    /// branch when the gate cleared with `autoMergeOnApproval` off (thirty of
    /// them on 2026-09-18, under a half-set dial), and until now nothing could
    /// land it: `approve` refuses a done item, and the sweep only reports.
    /// The same gate as an approval's merge — clean merge, green verify of
    /// the merged tree, on the configured base — and the item's status does
    /// not change: it was done; what changes is that the work is in main.
    func landBacklogItem(body: Data) async -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String,
              let itemId = (json["item"] as? String) ?? (json["itemId"] as? String) else {
            return .error("Body must include \"project\" and \"item\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        guard let item = itemFor(entry: entry, itemId: itemId) else {
            return .error("No backlog item '\(itemId)' in this project", status: 404)
        }
        guard item.status == .done else {
            return .error("Item '\(itemId)' is not done (status: \(item.status.rawValue)) — "
                          + "an item at its gate lands through POST /v1/backlog/approve", status: 409)
        }
        return await landDoneItem(entry: entry, item: item)
    }

    private func landDoneItem(entry: ControlSessionRegistry.Entry, item: BacklogItem) async -> HTTPServer.Response {
        let plan = Self.mergeVerify(autopilot: entry.autopilot, item: item)
        var payload: [String: Any] = ["item": item.id, "branch": WorktreeSession.branchName(for: item.id, projectRoot: entry.session.project.rootURL),
                                      "status": BacklogItemStatus.done.rawValue]
        let outcome = await entry.session.backlogViewModel.landDoneItem(
            itemID: item.id, verify: plan,
            projectRoot: entry.session.project.rootURL,
            base: entry.autopilot.baseBranch, setupCommand: entry.autopilot.effectiveWorktreeSetup.command,
            timeout: TimeInterval(entry.autopilot.autoMergeVerifyTimeoutMinutes) * 60)
        switch outcome {
        case .landed(let commit):
            payload["merged"] = true
            if let commit { payload["commit"] = commit }
            payload["verify"] = plan.labels
            return .json(payload)
        case .nothingToLand(let why):
            payload["merged"] = false
            payload["reason"] = why
            return .json(payload, status: 409)
        case .refused(let why, let verifyOutput):
            payload["merged"] = false
            payload["reason"] = why
            if let verifyOutput, !verifyOutput.isEmpty { payload["verifyOutput"] = verifyOutput }
            return .json(payload, status: 409)
        }
    }

    /// Resolves a backlog item's human gate: approve → merge the item's branch
    /// (when the project auto-merges) and then `done`; reject → back to `ready`
    /// with feedback. Only valid from `awaiting-approval`.
    ///
    /// Approving used to stamp `done` and stop there. The run-based path merges;
    /// this one silently did not, so an item read as delivered while its commits
    /// sat on a branch `main` had never seen — and this is the only path that
    /// survives a restart, because run records don't. On 2026-08-09 five items
    /// were approved this way and had to be merged by hand, with the backlog
    /// claiming `done` the whole time. `done` here now means the work landed.
    func approveItem(entry: ControlSessionRegistry.Entry, itemId: String, approve: Bool, reason: String?, runId: String? = nil) async -> HTTPServer.Response {
        guard let item = itemFor(entry: entry, itemId: itemId) else {
            return .error("No backlog item '\(itemId)' in this project", status: 404)
        }
        guard item.status == .awaitingApproval else {
            return .error("Item '\(itemId)' is not awaiting approval (status: \(item.status.rawValue))", status: 409)
        }
        var payload: [String: Any] = ["item": itemId]
        if let runId { payload["runId"] = runId }
        guard approve else {
            await entry.session.backlogViewModel.rejectAtGate(
                itemID: itemId, reason: reason ?? "", projectRoot: entry.session.project.rootURL)
            payload["resolved"] = "rejected"
            payload["status"] = BacklogItemStatus.ready.rawValue
            return .json(payload)
        }
        payload["branch"] = WorktreeSession.branchName(for: itemId, projectRoot: entry.session.project.rootURL)
        let answer = await approvalAnswer(entry: entry, item: item)
        payload.merge(answer.fields) { _, new in new }
        return .json(payload, status: answer.status)
    }

    /// What approving an item at the gate came to: the fields the answer
    /// carries beyond the item's own, and the status they are sent with.
    struct GateAnswer {
        var fields: [String: Any]
        var status: Int
    }

    /// Approves `item`: the merge and its verify when the project auto-merges,
    /// then `done` — or the refusal that left it at the gate.
    private func approvalAnswer(entry: ControlSessionRegistry.Entry, item: BacklogItem) async -> GateAnswer {
        let backlog = entry.session.backlogViewModel
        // Already known to be stale from a sibling's merge — answered here,
        // before a merge or verify runs, rather than only once the fast-forward
        // itself refuses minutes later. See `staleGateRefusal` for when the
        // cache is trusted and when it is not.
        if let refusal = await Self.staleGateRefusal(
            itemId: item.id, freshness: backlog.freshnessByItemID, projectRoot: entry.session.project.rootURL
        ) {
            return GateAnswer(fields: refusal, status: 409)
        }
        let plan = Self.mergeVerify(autopilot: entry.autopilot, item: item)
        let outcome = await backlog.resolveGate(
            itemID: item.id, approve: true,
            autoMerge: entry.autopilot.autoMergeOnApproval,
            verify: plan,
            projectRoot: entry.session.project.rootURL, isolationExpected: entry.autopilot.useWorktree,
            base: entry.autopilot.baseBranch, setupCommand: entry.autopilot.effectiveWorktreeSetup.command,
            timeout: TimeInterval(entry.autopilot.autoMergeVerifyTimeoutMinutes) * 60,
            closure: .approvedViaAPI)
        return Self.gateAnswer(outcome, verify: plan.labels)
    }

    /// The work has not landed, so the item does not become `done` and stays
    /// at the gate for a person: a driver that reads only `resolved` must not
    /// see this as delivery. The refusal rolled the merged tree back, so the
    /// verify output is the only evidence left of what failed.
    static func notApproved(_ why: String, verifyOutput: String?) -> GateAnswer {
        var fields: [String: Any] = [
            "merged": false, "resolved": "not approved",
            "status": BacklogItemStatus.awaitingApproval.rawValue, "reason": why
        ]
        if let verifyOutput, !verifyOutput.isEmpty { fields["verifyOutput"] = verifyOutput }
        return GateAnswer(fields: fields, status: 409)
    }

    /// The payload for a 409 the cache alone can answer, or `nil` when the
    /// merge attempt below has to settle it: `freshnessByItemID` is refreshed
    /// whenever an item reaches the gate and after every merge into the base
    /// since, so an item the cache never got a verdict for (a live-tree
    /// project, or one that reached the gate before this build) falls through
    /// exactly as before — and so does a cached conflict whose branch has
    /// since moved (a gate refresh round rebases it without updating this
    /// cache), checked here against the branch's live tip.
    private static func staleGateRefusal(
        itemId: String, freshness: [String: WorktreeManager.BranchFreshness], projectRoot: URL
    ) async -> [String: Any]? {
        guard let freshness = freshness[itemId], !freshness.clean else { return nil }
        let manager = WorktreeManager(projectRoot: projectRoot)
        guard await manager.branchTip(for: itemId) == freshness.branchTip else { return nil }
        return [
            "merged": false,
            "resolved": "not approved",
            "status": BacklogItemStatus.awaitingApproval.rawValue,
            "reason": WorktreeManager.conflictRefusal(paths: freshness.conflicts)
        ]
    }

    /// The `gate` object for an item at the approval gate: verifying, waiting
    /// on a person, or refused with the reason — the three states one status
    /// used to hide.
    static func gateJSON(_ gate: GateState) -> [String: Any] {
        var json: [String: Any] = ["state": gate.kind.rawValue]
        if let since = gate.since { json["since"] = iso.string(from: since) }
        if let reason = gate.reason { json["reason"] = reason }
        return json
    }

    /// The `freshness` object for one backlog item's `GET /v1/backlog` entry —
    /// nil for anything but a gate item something has actually checked (a
    /// live-tree project, or a gate item that predates this build, has
    /// nothing cached).
    static func freshnessJSON(
        item: BacklogItem, cache: [String: WorktreeManager.BranchFreshness]
    ) -> [String: Any]? {
        guard item.status == .awaitingApproval, let freshness = cache[item.id] else { return nil }
        return [
            "clean": freshness.clean,
            "conflicts": freshness.conflicts,
            "checkedAt": iso.string(from: freshness.checkedAt)
        ]
    }

    /// What must pass on the merged tree: the item's own `verify:` *and* the
    /// project's merge-verify command — the same plan the run-based path builds,
    /// so approving through the API can't clear a lower bar.
    private static func mergeVerify(autopilot: BacklogAutopilot, item: BacklogItem) -> MergeVerifyPlan {
        MergeVerifyPlan.resolve(projectCommand: autopilot.effectiveMergeVerify.command,
                                itemVerify: item.verify)
    }

    func itemFor(entry: ControlSessionRegistry.Entry, itemId: String) -> BacklogItem? {
        entry.session.backlogViewModel.backlogFile?
            .sections.flatMap(\.items)
            .first { $0.id == itemId }
    }
}
