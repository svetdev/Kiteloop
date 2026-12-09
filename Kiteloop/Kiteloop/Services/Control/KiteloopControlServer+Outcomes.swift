import Foundation
import KiteloopCore

/// Outcomes in the control API: what a project exists to deliver, the
/// evidence posted against it, and the proposals that move a judged status.
/// Everything is read and written through `OutcomeStore`, under the
/// project's `.kiteloop/`; the rules — which fields a kind takes, what the
/// status is, when a proposal may move it — are `OutcomeBook`'s.
@MainActor
struct OutcomeEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: OutcomeRoute, _ req: HTTPServer.Request) -> HTTPServer.Response {
        do {
            switch route {
            case .listOutcomes, .outcomeHistory, .listOutcomeProposals:
                return try read(route, req.query)
            case .createOutcome, .updateOutcome, .deleteOutcome, .addOutcomeEvidence:
                return try write(route, req)
            case .fileOutcomeProposal, .approveOutcomeProposal, .rejectOutcomeProposal:
                return try propose(route, req)
            }
        } catch let refusal as OutcomeError {
            return .error(refusal.message, status: refusal.status)
        } catch let refusal as ControlRefusal {
            return .error(refusal.message, status: refusal.status)
        } catch {
            return .error(error.localizedDescription, status: 500)
        }
    }

    // MARK: - Reads

    private func read(_ route: OutcomeRoute, _ query: [String: String]) throws -> HTTPServer.Response {
        let entry = try project(query["project"])
        let store = Self.store(entry)
        switch route {
        case .listOutcomes:
            let book = try store.load()
            return .json(listing(entry).merging([
                "count": book.outcomes.count, "pendingProposals": book.proposals.count,
                "outcomes": OutcomeReport.json(book, backlogStatuses: Self.backlogStatuses(entry))
            ]) { _, new in new })
        case .outcomeHistory:
            let records = store.history(outcome: query["outcome"], limit: try Self.limit(query["limit"]))
            return .json(listing(entry).merging(["count": records.count, "history": records.map(OutcomeReport.historyJSON)]) { _, new in new })
        default:
            let proposals = try store.load().proposals
            return .json(listing(entry).merging(["count": proposals.count, "proposals": proposals.map(OutcomeReport.proposalJSON)]) { _, new in new })
        }
    }

    // MARK: - Writes

    private func write(_ route: OutcomeRoute, _ req: HTTPServer.Request) throws -> HTTPServer.Response {
        if route == .deleteOutcome { return try delete(req) }
        let fields = KiteloopControlServer.jsonBody(req.body)
        let entry = try server.openProject(fields["project"])
        let store = Self.store(entry), by = server.credentialName(req), now = Date()
        switch route {
        case .createOutcome:
            let (outcome, book) = try store.update { book in (try book.create(OutcomeFields(fields), by: by, at: now), book) }
            return .json(["outcome": outcomeJSON(outcome, book, entry)], status: 201)
        case .updateOutcome:
            let id = try server.text(fields, "outcome")
            let ((outcome, changed), book) = try store.update { book in
                (try book.update(id, OutcomeFields(fields), by: by, at: now), book)
            }
            return .json(["outcome": outcomeJSON(outcome, book, entry), "changed": changed])
        default:
            let id = try server.text(fields, "outcome")
            let (evidence, book) = try store.update { book in
                (try book.addEvidence(id, OutcomeFields(fields), by: by, at: now), book)
            }
            return .json(["evidence": OutcomeReport.evidenceJSON(evidence),
                          "status": OutcomeStatus.status(of: try book.outcome(id))], status: 201)
        }
    }

    private func delete(_ req: HTTPServer.Request) throws -> HTTPServer.Response {
        let entry = try project(req.query["project"])
        guard let id = req.query["outcome"], !id.isEmpty else { throw ControlRefusal("Missing ?outcome=", status: 400) }
        let by = server.credentialName(req)
        try Self.store(entry).update { try $0.delete(id, by: by, at: Date()) }
        return .json(["deleted": id])
    }

    // MARK: - Proposals

    private func propose(_ route: OutcomeRoute, _ req: HTTPServer.Request) throws -> HTTPServer.Response {
        let fields = KiteloopControlServer.jsonBody(req.body)
        let by = server.credentialName(req)
        guard route != .fileOutcomeProposal else {
            let entry = try server.openProject(fields["project"])
            let proposal = try Self.store(entry).update { try $0.fileProposal(OutcomeFields(fields), by: by, at: Date()) }
            return .json(["proposal": OutcomeReport.proposalJSON(proposal)], status: 201)
        }
        guard fields["project"] is String, let id = fields["id"] as? String else {
            throw ControlRefusal("Body must include \"project\" and \"id\"", status: 400)
        }
        let approve = route == .approveOutcomeProposal
        let entry = try server.openProject(fields["project"])
        let proposal = try Self.store(entry).update { try $0.answer(id, approve: approve, by: by, at: Date()) }
        return .json(["proposal": OutcomeReport.proposalJSON(proposal), "answer": approve ? "approved" : "rejected"])
    }

    // MARK: - Pieces

    /// The open project a query names, refused the way the other `GET`s refuse it.
    private func project(_ name: String?) throws -> ControlSessionRegistry.Entry {
        guard let name, !name.isEmpty else { throw ControlRefusal("Missing ?project=", status: 400) }
        return try server.openProject(name)
    }

    private func listing(_ entry: ControlSessionRegistry.Entry) -> [String: Any] {
        ["project": entry.session.project.rootURL.lastPathComponent]
    }

    private func outcomeJSON(_ outcome: Outcome, _ book: OutcomeBook, _ entry: ControlSessionRegistry.Entry) -> [String: Any] {
        OutcomeReport.json(outcome, in: book, backlogStatuses: Self.backlogStatuses(entry))
    }

    private static func store(_ entry: ControlSessionRegistry.Entry) -> OutcomeStore {
        OutcomeStore(projectRoot: entry.session.project.rootURL)
    }

    /// Every backlog item's status, by id — the same parsed file `GET /v1/backlog` lists.
    private static func backlogStatuses(_ entry: ControlSessionRegistry.Entry) -> [String: String] {
        let items = entry.session.backlogViewModel.backlogFile?.sections.flatMap(\.items) ?? []
        return Dictionary(items.map { ($0.id, $0.status.rawValue) }) { first, _ in first }
    }

    private static func limit(_ text: String?) throws -> Int {
        guard let text else { return 100 }
        guard let limit = Int(text), (1...1000).contains(limit) else {
            throw ControlRefusal("\"limit\" must be a whole number from 1 to 1000", status: 400)
        }
        return limit
    }
}
