import Foundation

/// What a project exists to deliver, above its backlog: a claim to test, a
/// thing to ship, a scenario to verify on every axis, or a number to move.
/// Backlog items roll up into one through `servedBy`.
///
/// One flat value carries every kind's fields, each optional, so a file
/// written by one build reads in the next and a shape edit names fields
/// rather than rebuilding a case. Which fields a kind uses, and which it
/// requires, is `OutcomeShape`'s to say.
package struct Outcome: Codable, Equatable, Sendable {
    package var id: String
    package var kind: OutcomeKind
    package var title: String
    package var detail: String?
    /// Backlog item ids that serve this outcome.
    package var servedBy: [String] = []
    /// Outcome ids that have to land before this one can.
    package var blockedBy: [String] = []
    /// Append-only: nothing edits or removes a reading once it is posted.
    package var evidence: [OutcomeEvidence] = []
    package var createdAt: Date
    package var updatedAt: Date

    // A hypothesis: the claim, and the rule that says it held.
    package var claim: String?
    package var positiveWhen: String?

    // A deliverable: what done means, its steps, and when it is due (YYYY-MM-DD).
    package var definitionOfDone: String?
    package var steps: [DeliverableStep]?
    package var due: String?

    // A test case: the scenario, and the axes its cells are the product of.
    package var scenario: String?
    package var axes: [String: [String]]?

    // A metric: where it started, where it is going, and which way is better.
    package var unit: String?
    package var start: Double?
    package var target: Double?
    package var direction: MetricDirection?
    /// A guard must hold its target rather than reach it — `0` new violations.
    package var isGuard: Bool?

    /// The judged status of a hypothesis or a deliverable. Nil for the kinds
    /// whose status is computed from evidence.
    package var judgement: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, title, detail, servedBy, blockedBy, evidence, createdAt, updatedAt
        case claim, positiveWhen, definitionOfDone, steps, due, scenario, axes
        case unit, start, target, direction
        case isGuard = "guard"
        case judgement = "status"
    }

    package init(id: String, kind: OutcomeKind, title: String, at: Date) {
        self.id = id
        self.kind = kind
        self.title = title
        self.createdAt = at
        self.updatedAt = at
    }
}

package enum OutcomeKind: String, Codable, Sendable, CaseIterable {
    case hypothesis
    case deliverable
    case testCase = "test-case"
    case metric

    /// Whether the status is a person's judgement, changed only by an
    /// approved proposal — as against computed from the evidence.
    package var isJudged: Bool { self == .hypothesis || self == .deliverable }

    /// The statuses a judged kind can be in, the first being where it starts.
    package var judgedStatuses: [String] {
        switch self {
        case .hypothesis: return HypothesisStatus.allCases.map(\.rawValue)
        case .deliverable: return DeliverableStatus.allCases.map(\.rawValue)
        case .testCase, .metric: return []
        }
    }
}

package enum HypothesisStatus: String, CaseIterable, Sendable {
    case open, measuring, supported, refuted, inconclusive
}

package enum DeliverableStatus: String, CaseIterable, Sendable {
    case planned, building, atRisk, shipped
}

/// One cell of a test case — one combination of its axes' values.
package enum TestCellStatus: String, Sendable {
    case notVerified, passing, failing, blocked
}

/// A test case as a whole, rolled up from its cells.
package enum TestCaseStatus: String, Sendable {
    case notVerified, passing, failing, blocked, partial
}

package enum MetricStatus: String, Sendable {
    case noData, onTrack, stalled, regressed, met
}

package enum MetricDirection: String, Codable, Sendable, CaseIterable {
    case down, up
}

/// One step of a deliverable, with a single state or one per axis value
/// (`{"ios": "done", "android": "doing"}`).
package struct DeliverableStep: Codable, Equatable, Sendable {
    package var title: String
    package var state: StepState?
    package var states: [String: StepState]?

    package init(title: String, state: StepState? = nil, states: [String: StepState]? = nil) {
        self.title = title
        self.state = state
        self.states = states
    }
}

package enum StepState: String, Codable, Sendable, CaseIterable {
    case todo, doing, done, blocked
}
