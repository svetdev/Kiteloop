import Foundation
import KiteloopOutcomes

/// The `/v1/outcomes…` endpoints: what a project exists to deliver, the
/// evidence posted against it, and the proposals that move a judged status.
/// One case of `ControlRoute` carries them all, as `ManagementRoute` does.
package enum OutcomeRoute: Equatable, Sendable {
    case listOutcomes
    case createOutcome
    case updateOutcome
    case deleteOutcome
    case addOutcomeEvidence
    case outcomeHistory
    case listOutcomeProposals
    case fileOutcomeProposal
    case approveOutcomeProposal
    case rejectOutcomeProposal

    /// Reads are `read`; filing — an outcome, evidence, a proposal — and
    /// answering a proposal are `operate`, as filing a backlog item is; a
    /// change to or removal of an outcome is `configure`, as it is for a
    /// backlog item.
    package var scope: ControlScope {
        switch self {
        case .listOutcomes, .outcomeHistory, .listOutcomeProposals:
            return .read
        case .createOutcome, .addOutcomeEvidence, .fileOutcomeProposal,
             .approveOutcomeProposal, .rejectOutcomeProposal:
            return .operate
        case .updateOutcome, .deleteOutcome:
            return .configure
        }
    }

    /// Answering a proposal is the person's call, as answering a memory
    /// proposal is: an agent that could approve its own proposal would be
    /// judging its own work.
    package var answersForThePerson: Bool {
        switch self {
        case .approveOutcomeProposal, .rejectOutcomeProposal: return true
        case .listOutcomes, .createOutcome, .updateOutcome, .deleteOutcome, .addOutcomeEvidence,
             .outcomeHistory, .listOutcomeProposals, .fileOutcomeProposal:
            return false
        }
    }
}

/// What each `OutcomeRoute` accepts and returns.
extension ControlAPISpec {
    static func outcomeDetail(for route: OutcomeRoute) -> Detail {
        switch route {
        case .listOutcomes, .outcomeHistory, .listOutcomeProposals:
            return outcomeReadDetail(for: route)
        case .createOutcome, .updateOutcome, .deleteOutcome, .addOutcomeEvidence:
            return outcomeWriteDetail(for: route)
        case .fileOutcomeProposal, .approveOutcomeProposal, .rejectOutcomeProposal:
            return outcomeProposalDetail(for: route)
        }
    }

    // MARK: - Shared pieces

    private static var dateTime: [String: Any] { ["type": "string", "format": "date-time"] }
    private static var notOpenOutcomes: Status { errorStatus(409, "Project not open in Kiteloop.") }
    private static var anyObject: [String: Any] { ["type": "object"] }

    private static var outcomeSchema: [String: Any] {
        object([
            "id": string, "kind": enumOf(OutcomeKind.allCases.map(\.rawValue)), "title": string, "detail": nullable(string),
            "status": described(string, "The kind's status: judged for a hypothesis or deliverable, computed for a test case or metric."),
            "servedBy": array(of: string), "blockedBy": array(of: string), "evidence": array(of: anyObject),
            "pendingProposals": integer,
            "backlog": described(anyObject, "The servedBy items: total, counts by backlog status, ids the backlog no longer has."),
            "createdAt": dateTime, "updatedAt": dateTime
        ], required: ["id", "kind", "title", "status", "servedBy", "blockedBy", "evidence", "pendingProposals",
                      "backlog", "createdAt", "updatedAt"],
           description: "Also the kind's own fields: claim, positiveWhen, locked; definitionOfDone, steps, due; scenario, axes, cells; unit, start, target, direction, guard, latest.")
    }

    private static var proposalSchema: [String: Any] {
        object([
            "id": string, "outcome": string, "status": described(string, "The status it would move the outcome to."),
            "reason": string, "files": array(of: string), "run": nullable(string), "by": string, "at": dateTime
        ], required: ["id", "outcome", "status", "reason", "files", "run", "by", "at"])
    }

    private static var outcomeQuery: QueryParameter {
        QueryParameter(name: "outcome", required: true, schema: string, description: "The outcome's id.")
    }

    private static func outcomeBody(_ properties: [String: Any], required: [String]) -> [String: Any] {
        object(properties.merging(["project": described(string, "Project identifier.")]) { own, _ in own },
               required: ["project"] + required)
    }

    // MARK: - Reads

    private static func outcomeReadDetail(for route: OutcomeRoute) -> Detail {
        switch route {
        case .listOutcomes: return listOutcomesDetail()
        case .outcomeHistory: return outcomeHistoryDetail()
        default: return listOutcomeProposalsDetail()
        }
    }

    private static func listOutcomesDetail() -> Detail {
        Detail(
            id: "listOutcomes",
            summary: "List a project's outcomes with their status",
            description: """
            Every outcome — hypothesis, deliverable, test case, metric — with its status: a \
            judgement for the first two, read off the evidence for the others. A test case \
            carries each cell's status, a metric its latest reading, and every outcome how \
            the backlog items serving it stand and how many proposals wait on it.
            """,
            query: [projectQuery(required: true)],
            responses: [
                Status(code: 200, description: "The outcomes, in the order they were created.", schema: object([
                    "project": string, "count": integer, "pendingProposals": integer, "outcomes": array(of: outcomeSchema)
                ], required: ["project", "count", "pendingProposals", "outcomes"])),
                errorStatus(400, "Missing ?project=."), notOpenOutcomes,
                errorStatus(500, "outcomes.json could not be read; it has been moved aside.")
            ])
    }

    private static func outcomeHistoryDetail() -> Detail {
        Detail(
            id: "outcomeHistory",
            summary: "Read the change feed of a project's outcomes, newest first",
            description: """
            One record per change: created, edited, deleted, evidenceAdded, proposalFiled, \
            proposalApproved, proposalRejected, and statusChanged for every status that \
            moved, judged or computed.
            """,
            query: [projectQuery(required: true),
                    QueryParameter(name: "outcome", required: false, schema: string, description: "Narrow to one outcome."),
                    QueryParameter(name: "limit", required: false, schema: integer,
                                   description: "How many records, 1…1000. Defaults to 100.")],
            responses: [
                Status(code: 200, description: "The records.", schema: object([
                    "project": string, "count": integer, "history": array(of: anyObject)
                ], required: ["project", "count", "history"])),
                errorStatus(400, "Missing ?project=, or a limit that is not 1…1000."), notOpenOutcomes
            ])
    }

    private static func listOutcomeProposalsDetail() -> Detail {
        Detail(
            id: "listOutcomeProposals",
            summary: "List a project's pending outcome proposals",
            query: [projectQuery(required: true)],
            responses: [
                Status(code: 200, description: "Pending proposals, oldest first.", schema: object([
                    "project": string, "count": integer, "proposals": array(of: proposalSchema)
                ], required: ["project", "count", "proposals"])),
                errorStatus(400, "Missing ?project=."), notOpenOutcomes
            ])
    }

    // MARK: - Writes

    private static func outcomeWriteDetail(for route: OutcomeRoute) -> Detail {
        switch route {
        case .createOutcome: return createOutcomeDetail()
        case .updateOutcome: return updateOutcomeDetail()
        case .deleteOutcome: return deleteOutcomeDetail()
        default: return addOutcomeEvidenceDetail()
        }
    }

    private static var shapeFields: [String: Any] {
        [
            "title": string, "detail": nullable(string), "servedBy": array(of: string), "blockedBy": array(of: string),
            "claim": string, "positiveWhen": string,
            "definitionOfDone": string, "steps": array(of: anyObject), "due": described(nullable(string), "YYYY-MM-DD."),
            "scenario": string, "axes": described(anyObject, "Axis name → its values, e.g. {\"platform\": [\"ios\", \"android\"]}."),
            "unit": string, "start": nullable(number), "target": number, "direction": enumOf(["down", "up"]), "guard": bool
        ]
    }

    private static func createOutcomeDetail() -> Detail {
        Detail(
            id: "createOutcome",
            summary: "Create an outcome",
            description: """
            `kind` and `title` are required, and each kind's own: a hypothesis's claim and \
            positiveWhen, a deliverable's definitionOfDone, a test case's scenario, a metric's \
            unit, target and direction. `id` is slugged from the title when not given. \
            `status` is refused: a judged status moves through a proposal, a computed one \
            through evidence.
            """,
            requestBody: outcomeBody(shapeFields.merging([
                "kind": enumOf(OutcomeKind.allCases.map(\.rawValue)), "id": described(string, "Slugged; defaults to the title's slug.")
            ]) { own, _ in own }, required: ["kind", "title"]),
            responses: [
                Status(code: 201, description: "Created.", schema: object(["outcome": outcomeSchema], required: ["outcome"])),
                errorStatus(400, "A missing or malformed field, or one the kind does not have."),
                errorStatus(409, "Project not open, an outcome with that id exists, or the body names a judged status."),
                errorStatus(500, "The outcomes could not be written.")
            ])
    }

    private static func updateOutcomeDetail() -> Detail {
        Detail(
            id: "updateOutcome",
            summary: "Change an outcome's fields",
            description: """
            Changes the fields named; the kind cannot change. `status` on a hypothesis or \
            deliverable is 409 naming POST /v1/outcomes/proposals; on a test case or metric \
            it is 400, the status being computed. A hypothesis's positiveWhen is locked once \
            it has left open: changing it is 409.
            """,
            requestBody: outcomeBody(shapeFields.merging(["outcome": described(string, "The outcome's id.")]) { own, _ in own },
                                     required: ["outcome"]),
            responses: [
                Status(code: 200, description: "Changed.", schema: object([
                    "outcome": outcomeSchema, "changed": array(of: string)
                ], required: ["outcome", "changed"])),
                errorStatus(400, "A malformed field, one the kind does not have, nothing to change, or status on a computed kind."),
                errorStatus(404, "No outcome with that id."),
                errorStatus(409, "Project not open, status on a judged kind, or positiveWhen on a hypothesis that left open."),
                errorStatus(500, "The outcomes could not be written.")
            ])
    }

    private static func deleteOutcomeDetail() -> Detail {
        Detail(
            id: "deleteOutcome",
            summary: "Delete an outcome and its pending proposals",
            query: [projectQuery(required: true), outcomeQuery],
            responses: [
                Status(code: 200, description: "Deleted.", schema: object(["deleted": string], required: ["deleted"])),
                errorStatus(400, "Missing ?project= or ?outcome=."),
                errorStatus(404, "No outcome with that id."),
                errorStatus(409, "Project not open, or another outcome lists it in blockedBy."),
                errorStatus(500, "The outcomes could not be written.")
            ])
    }

    private static func addOutcomeEvidenceDetail() -> Detail {
        Detail(
            id: "addOutcomeEvidence",
            summary: "Post evidence against an outcome",
            description: """
            Appended, never edited. A test case's evidence names one cell — every axis, each \
            with one of its values — and a result; a metric's carries a value. Evidence on a \
            hypothesis or deliverable is attached and moves no status.
            """,
            requestBody: outcomeBody([
                "outcome": string, "method": enumOf(["automated", "agent", "manual"]),
                "source": described(string, "A run id, CI URL, commit."), "files": array(of: string), "note": string,
                "cell": anyObject, "result": enumOf(["pass", "fail", "blocked"]), "value": number
            ], required: ["outcome", "method"]),
            responses: [
                Status(code: 201, description: "Appended.", schema: object([
                    "evidence": anyObject, "status": described(string, "The outcome's status after it.")
                ], required: ["evidence", "status"])),
                errorStatus(400, "A missing or malformed field, or one that does not apply to the kind."),
                errorStatus(404, "No outcome with that id."), notOpenOutcomes,
                errorStatus(500, "The outcomes could not be written.")
            ])
    }

    // MARK: - Proposals

    private static func outcomeProposalDetail(for route: OutcomeRoute) -> Detail {
        switch route {
        case .fileOutcomeProposal: return fileOutcomeProposalDetail()
        case .approveOutcomeProposal: return answerOutcomeProposalDetail(approve: true)
        default: return answerOutcomeProposalDetail(approve: false)
        }
    }

    private static func fileOutcomeProposalDetail() -> Detail {
        Detail(
            id: "fileOutcomeProposal",
            summary: "Propose a new status for a hypothesis or deliverable",
            description: "Filed for a person to approve or reject; nothing moves until then.",
            requestBody: outcomeBody([
                "outcome": string, "status": string, "reason": string,
                "files": described(array(of: string), "The evidence the proposal rests on."), "run": string
            ], required: ["outcome", "status", "reason"]),
            responses: [
                Status(code: 201, description: "Filed.", schema: object(["proposal": proposalSchema], required: ["proposal"])),
                errorStatus(400, "A missing or malformed field, or a status the kind does not have."),
                errorStatus(404, "No outcome with that id."),
                errorStatus(409, "Project not open, a computed kind, or the outcome is already at that status.")
            ])
    }

    private static func answerOutcomeProposalDetail(approve: Bool) -> Detail {
        Detail(
            id: approve ? "approveOutcomeProposal" : "rejectOutcomeProposal",
            summary: approve ? "Approve a pending outcome proposal" : "Reject a pending outcome proposal",
            description: approve
                ? "Moves the outcome to the proposed status and takes the proposal off the list. A human gate."
                : "Takes the proposal off the list; the outcome does not move. A human gate.",
            requestBody: outcomeBody(["id": described(string, "The proposal's id.")], required: ["id"]),
            responses: [
                Status(code: 200, description: "Answered.", schema: object([
                    "proposal": proposalSchema, "answer": enumOf(["approved", "rejected"])
                ], required: ["proposal", "answer"])),
                errorStatus(400, "Body is missing \"project\" or \"id\"."),
                errorStatus(404, "No pending proposal with that id."),
                errorStatus(409, "Project not open, or the outcome is already at the proposed status.")
            ])
    }
}
