import Foundation

/// One piece of evidence posted against an outcome. Appended, never edited.
/// On a test case it reads one cell; on a metric it is a reading; on a
/// hypothesis or a deliverable it is attached and changes no status.
package struct OutcomeEvidence: Codable, Equatable, Sendable {
    package var id: String
    package var at: Date
    /// Who posted it, as the API knows the caller.
    package var by: String
    /// Where it came from: a run id, a CI URL, a commit.
    package var source: String?
    package var method: EvidenceMethod
    package var files: [String] = []
    package var note: String?
    /// A test case's cell, axis → value.
    package var cell: [String: String]?
    package var result: CellResult?
    /// A metric's reading.
    package var value: Double?

    package init(id: String, at: Date, by: String, method: EvidenceMethod) {
        self.id = id
        self.at = at
        self.by = by
        self.method = method
    }
}

package enum EvidenceMethod: String, Codable, Sendable, CaseIterable {
    case automated, agent, manual
}

package enum CellResult: String, Codable, Sendable, CaseIterable {
    case pass, fail, blocked
}

/// A request to move a judged outcome to another status, waiting on a person.
package struct OutcomeProposal: Codable, Equatable, Sendable {
    package var id: String
    package var outcome: String
    /// The status the outcome would move to.
    package var status: String
    package var reason: String
    package var files: [String] = []
    /// The autopilot run it was filed from, and that run's backlog item.
    package var run: String?
    package var item: String?
    package var by: String
    package var at: Date

    package init(id: String, outcome: String, status: String, reason: String, by: String, at: Date) {
        self.id = id
        self.outcome = outcome
        self.status = status
        self.reason = reason
        self.by = by
        self.at = at
    }
}

/// One line of `outcomes-history.jsonl`: something that happened to an outcome.
package struct OutcomeHistoryEntry: Codable, Equatable, Sendable {
    package enum Event: String, Codable, Sendable {
        case created, edited, deleted, evidenceAdded, proposalFiled, proposalApproved, proposalRejected, statusChanged
    }

    package var at: Date
    package var outcome: String
    package var event: Event
    package var by: String?
    package var from: String?
    package var to: String?
    /// The fields an edit changed.
    package var fields: [String]?
    package var evidence: String?
    package var proposal: String?
    /// The run whose ending answered a proposal, and why — set when the
    /// review gate approved it or the run's end rejected it.
    package var run: String?
    package var reason: String?

    package init(at: Date, outcome: String, event: Event, by: String?) {
        self.at = at
        self.outcome = outcome
        self.event = event
        self.by = by
    }
}

/// `outcomes.json` as a whole: the outcomes, and the proposals still pending.
package struct OutcomesFile: Codable, Equatable, Sendable {
    package var version = 1
    package var outcomes: [Outcome] = []
    package var proposals: [OutcomeProposal] = []

    package init(outcomes: [Outcome] = [], proposals: [OutcomeProposal] = []) {
        self.outcomes = outcomes
        self.proposals = proposals
    }
}
