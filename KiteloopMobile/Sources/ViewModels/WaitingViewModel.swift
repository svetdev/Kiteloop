import Foundation
import Observation

/// Everything waiting on a person, on every project at once: the Mac's own
/// waiting list, and the memory proposals no notice is raised for. A row
/// that has a screen of its own opens it; a settings change and a memory
/// proposal are answered here.
@Observable @MainActor
final class WaitingViewModel {
    var rows: [AttentionRow] = []
    var proposals: [PendingProposal] = []
    var freshness = RefreshState(interval: 15)
    /// An answer the Mac refused, in its words — apart from a failed refresh.
    var error: String?
    var confirmation: String?

    /// The rows a person's answer is waited on, longest wait first.
    var asking: [AttentionRow] { rows.filter(\.needsAnswer) }
    /// Open items nothing has touched in a while.
    var quiet: [AttentionRow] { rows.filter { !$0.needsAnswer } }

    /// What the tab's badge counts: what is held up on an answer.
    var count: Int { asking.count + proposals.count }

    func refresh(_ client: ControlClient) async {
        freshness.begin()
        do {
            rows = (try await client.get("/v1/attention", as: AttentionReply.self).rows) ?? []
            let projects = (try await client.get("/v1/projects", as: ProjectsReply.self).projects) ?? []
            var found: [PendingProposal] = []
            for project in projects {
                let path = client.query("/v1/memory/proposals", [("project", project.name)])
                let listed = (try await client.get(path, as: MemoryProposalsReply.self).proposals) ?? []
                found += listed.map { PendingProposal(project: project.name, proposal: $0) }
            }
            proposals = found
            freshness.succeed(at: Date())
        } catch { freshness.fail(error, host: ProjectViewModel.host(of: client.baseURL)) }
    }

    /// Approves or declines a settings change an agent asked for, through the
    /// call the row itself names.
    func answer(_ client: ControlClient, change row: AttentionRow, approve: Bool) async {
        guard let id = row.changeID else { return }
        await send(client, "/v1/config-changes/\(id)/answer", ["approve": approve],
                   done: Self.changeConfirmation(title: row.title, approve: approve))
    }

    /// Clears a row that is cleared here: acknowledges an alarm, which stops
    /// its reminders, or marks a to-do done in its project's list.
    func clear(_ client: ControlClient, _ row: AttentionRow) async {
        guard let call = Self.clearing(row) else { return }
        await send(client, call.path, call.body, done: call.done)
    }

    /// The call that clears an alarm or a to-do, built from the row's own id
    /// and never from a path the row names; nil for any other row.
    nonisolated static func clearing(_ row: AttentionRow) -> (path: String, body: [String: String], done: String)? {
        if let id = row.alarmID {
            return ("/v1/notices/\(id)/acknowledge", [:], "\(row.title ?? "The alarm") — acknowledged")
        }
        if let id = row.todoID {
            return ("/v1/todos/\(id)/done", ["project": row.projectName], "\(row.title ?? "The to-do") — done")
        }
        return nil
    }

    /// Approves or rejects a memory proposal.
    func answer(_ client: ControlClient, proposal pending: PendingProposal, approve: Bool) async {
        await send(client, approve ? "/v1/memory/proposals/approve" : "/v1/memory/proposals/reject",
                   ["project": pending.project, "id": pending.proposal.id],
                   done: Self.proposalConfirmation(pending.proposal, approve: approve))
    }

    private func send(_ client: ControlClient, _ path: String, _ body: [String: Any], done: String) async {
        do {
            _ = try await client.post(path, body)
            error = nil
            confirmation = done
        } catch {
            confirmation = nil
            self.error = NowViewModel.refusalText(error)
        }
        await refresh(client)
    }

    nonisolated static func changeConfirmation(title: String?, approve: Bool) -> String {
        let what = title.flatMap { $0.isEmpty ? nil : $0 } ?? "The change"
        return approve ? "\(what) — approved and applied" : "\(what) — declined, nothing changed"
    }

    nonisolated static func proposalConfirmation(_ proposal: MemoryProposalInfo, approve: Bool) -> String {
        approve ? "\(proposal.effect) — done" : "Proposal rejected, memory unchanged"
    }
}

extension AttentionRow {
    /// Where a tap leads: the agent's chat for a card it holds open, the
    /// project for an item at its gate. Nil for a row answered here, and for
    /// one that names no project to open.
    var route: PushRoute? {
        guard !isAnsweredHere, !projectName.isEmpty else { return nil }
        var info: [String: String] = ["project": projectName]
        switch waitingKind {
        case .question, .plan, .prompt:
            info["kind"] = "question"
            info["agent"] = agentId ?? ""
        case .approval:
            info["kind"] = "approval"
            info["item"] = itemId ?? ""
        case .stale, .configChange, .alarm, .todo, .other:
            info["kind"] = "approval"
        }
        return PushRoute(userInfo: info)
    }
}
