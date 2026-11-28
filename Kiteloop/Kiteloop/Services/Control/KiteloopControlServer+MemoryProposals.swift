import Foundation
import KiteloopCore
import os.log

/// Memory proposals in the control API: which handler answers each route.
@MainActor
struct MemoryProposalEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .listMemoryProposals: return await server.listMemoryProposals(project: req.query["project"])
        case .approveMemoryProposal: return await server.answerMemoryProposal(body: req.body, approve: true)
        case .rejectMemoryProposal: return await server.answerMemoryProposal(body: req.body, approve: false)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }
}

/// What a project's agents want remembered, and the answer to it.
extension KiteloopControlServer {
    /// A project's pending memory proposals — an agent's own `propose_memory`
    /// call, or a fact the librarian pass wants merged, deleted or archived.
    /// Before this, `MemoryManager.pendingProposals()` had exactly one reader,
    /// the Memory tab's view model, so a proposal filed during an unattended run
    /// sat invisible until someone opened a window. Read-only: nothing here
    /// approves, rejects or writes anything — the same accessor
    /// `ProjectSession` wires the Memory tab to.
    func listMemoryProposals(project: String?) async -> HTTPServer.Response {
        guard let project else { return .error("Missing ?project=", status: 400) }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        let proposals = await entry.session.orchestrator.memoryManager.pendingProposals()
        return .json([
            "project": entry.session.project.rootURL.lastPathComponent,
            "count": proposals.count,
            "proposals": proposals.map(Self.memoryProposalJSON)
        ])
    }

    /// Answers one pending memory proposal — the button on the Memory tab's card,
    /// pressed remotely. `MemoryManager.approve(proposalID:)` had exactly one
    /// non-test caller before this, so on a machine driven through the control API
    /// a proposal could be filed and never answered, and the index could never
    /// accumulate a fact.
    ///
    /// Membership is checked here rather than left to `MemoryManager`, which
    /// returns silently for an id it does not hold: over an API that reads as a
    /// write that happened. The check is against the *pending* set, so answering
    /// the same id twice is a 404 rather than a second write.
    ///
    /// A refusal stays a refusal. `approve` writes the fact before it marks the
    /// proposal approved, and rethrows ``MemoryWriteError/rejected(reason:)``
    /// having changed nothing — the cap was reached, or the fact is already
    /// covered — so the answer is 422 carrying that reason and the proposal is
    /// still pending, which is what `MemoryViewModel.lastWriteError` says in the
    /// UI. Nothing here approves anything on its own: this is an operator
    /// pressing the button from somewhere else.
    func answerMemoryProposal(body: Data, approve: Bool) async -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String,
              let id = json["id"] as? String else {
            return .error("Body must include \"project\" and \"id\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        let memory = entry.session.orchestrator.memoryManager
        guard let proposal = await memory.pendingProposals().first(where: { $0.id == id }) else {
            return .error("No pending memory proposal '\(id)' in this project", status: 404)
        }
        do {
            if approve {
                try await memory.approve(proposalID: id)
            } else {
                try await memory.reject(proposalID: id)
            }
        } catch {
            return .error(error.localizedDescription, status: 422)
        }
        return .json([
            "project": entry.session.project.rootURL.lastPathComponent,
            "id": id,
            "agent": proposal.agentID,
            "operation": Self.memoryOperationTag(proposal.operation),
            "status": approve ? MemoryProposal.Status.approved.rawValue : MemoryProposal.Status.rejected.rawValue
        ])
    }

    /// One proposal, as the API reports it. `operation` is the machine-readable
    /// tag (`add`/`merge`/`delete`/`archive`); `topics` carries the fact names a
    /// merge, delete or archive acts on and is omitted for `add`, which acts on
    /// none.
    private static func memoryProposalJSON(_ proposal: MemoryProposal) -> [String: Any] {
        var json: [String: Any] = [
            "id": proposal.id,
            "agent": proposal.agentID,
            "status": proposal.status.rawValue,
            "source": proposal.source.rawValue,
            "operation": Self.memoryOperationTag(proposal.operation),
            "content": proposal.proposedContent,
            "rationale": proposal.rationale as Any,
            "evidence": proposal.evidence as Any,
            "timestamp": iso.string(from: proposal.timestamp)
        ]
        if !proposal.operation.topics.isEmpty { json["topics"] = proposal.operation.topics }
        return json
    }

    private static func memoryOperationTag(_ operation: MemoryProposal.Operation) -> String {
        switch operation {
        case .add: return "add"
        case .merge: return "merge"
        case .delete: return "delete"
        case .archive: return "archive"
        }
    }
}
