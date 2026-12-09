import Foundation

/// What a run's ending does to the outcome proposals its worker filed.
///
/// A run the review gate passed **and landed by itself** — `done`, with the
/// project's `approveReviewPassedRuns` on — approves them: the reviewer was
/// handed them beside the diff, and the gate that lands the code lands its
/// claims. A run that was blocked or cancelled rejects them, saying why. Any
/// other ending — parked at the human gate, an investigation, a usage-limit
/// park, a done run a person still has to approve — leaves them pending for a
/// person, as a proposal filed over the API is.
package enum OutcomeRunSettlement: Equatable, Sendable {
    case approve
    case reject(String)
    case leave

    /// Who the history names for an answer a run's ending gave.
    package static let reviewGate = "review gate"

    /// `itemOutcome` is the outcome as the autopilot's run record spells it:
    /// `done`, `blocked:<reason>`, `cancelled`, `awaiting-approval`, and so on.
    package static func of(itemOutcome: String, landsReviewPassedWork: Bool) -> OutcomeRunSettlement {
        if itemOutcome == "done" { return landsReviewPassedWork ? .approve : .leave }
        if itemOutcome == "cancelled" { return .reject("the run was cancelled") }
        if itemOutcome.hasPrefix("blocked:") {
            return .reject("the run was blocked: " + itemOutcome.dropFirst("blocked:".count))
        }
        return .leave
    }
}

/// The two outcome tools an agent is given — `set_outcome`, which files a
/// proposal tagged with the run the agent is working in, and `list_outcomes`
/// — and the block the run's reviewer reads about those proposals. Each
/// answers the text the agent or the reviewer sees.
package enum OutcomeAgentTools {

    /// The fields `set_outcome` takes, passed to the proposal as they are.
    private static let toolFields = ["outcome", "status", "reason", "files"]

    /// Files one proposal from a `set_outcome` call. `run` and `item` are the
    /// autopilot run the agent's turn belongs to, nil outside one.
    package static func setOutcome(input: String, store: OutcomeStore, run: String?, item: String?,
                                   by: String, at now: Date = Date()) -> String {
        guard let json = parsed(input) else { return "Error: invalid set_outcome input" }
        var fields = json.filter { toolFields.contains($0.key) }
        fields["run"] = run
        fields["item"] = item
        do {
            let proposal = try store.update { try $0.fileProposal(OutcomeFields(fields), by: by, at: now) }
            return "Proposal \(proposal.id) filed: \(proposal.outcome) → \(proposal.status). " + pendingNote(run: run)
        } catch let refusal as OutcomeError {
            return "Error: \(refusal.message)"
        } catch {
            return "Error: \(error)"
        }
    }

    private static func parsed(_ input: String) -> [String: Any]? {
        do {
            return try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any]
        } catch {
            return nil
        }
    }

    private static func pendingNote(run: String?) -> String {
        guard run != nil else { return "It waits for a person to approve or reject it." }
        return "Your reviewer sees it. It is approved if the review gate lands this run, rejected if the run "
            + "is blocked or cancelled, and otherwise waits for a person."
    }

    /// The project's outcomes, one line each, with what a proposal may move
    /// a hypothesis or deliverable to.
    package static func listOutcomes(store: OutcomeStore) -> String {
        do {
            let book = try store.load()
            guard !book.outcomes.isEmpty else { return "This project has no outcomes yet." }
            return book.outcomes.map { line($0, in: book) }.joined(separator: "\n")
        } catch {
            return "Error: \(error)"
        }
    }

    private static func line(_ outcome: Outcome, in book: OutcomeBook) -> String {
        var text = "- \(outcome.id) [\(outcome.kind.rawValue)] \(OutcomeStatus.status(of: outcome)) — \(outcome.title)"
        if let rule = outcome.positiveWhen { text += "; positive when: \(rule)" }
        if outcome.kind.isJudged {
            text += "; set_outcome may propose: \(outcome.kind.judgedStatuses.joined(separator: ", "))"
        }
        let blockedOn = OutcomeStatus.blockedOn(outcome, in: book.outcomes)
        if !blockedOn.isEmpty { text += "; blocked on: \(blockedOn.joined(separator: ", "))" }
        return text
    }

    /// The reviewer's block about the proposals `run` filed, or nil when it
    /// filed none.
    package static func reviewBlock(_ book: OutcomeBook, run: String) -> String? {
        let filed = book.proposals.filter { $0.run == run }
        guard !filed.isEmpty else { return nil }
        let lines = filed.map { proposal -> String in
            let from = book.outcomes.first { $0.id == proposal.outcome }.map(OutcomeStatus.status) ?? "?"
            let files = proposal.files.isEmpty ? "" : " (evidence: \(proposal.files.joined(separator: ", ")))"
            return "- `\(proposal.outcome)`: \(from) → \(proposal.status) — \(proposal.reason)\(files)"
        }
        return """
        ## Outcome proposals in this run
        The worker proposed these status changes to the project's outcomes. They are \
        applied if this run passes review and lands, so check each against the diff and \
        its evidence as you check a criterion: a proposal the work does not support is a \
        blocking finding.
        \(lines.joined(separator: "\n"))
        """
    }
}
