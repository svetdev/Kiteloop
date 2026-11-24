import Foundation
import KiteloopFoundation

/// Whether an edge's condition holds for an event, or waits on a person.
package enum EdgeConditionVerdict: Equatable, Sendable {
    case satisfied
    case notSatisfied
    case awaitingApproval(question: String)
}

extension EdgeCondition {
    /// What this condition comes to for `event`, with the execution's `state`
    /// to read when the event's own output does not carry a key.
    ///
    /// `allOf` is decided by its first condition that is not satisfied, and
    /// `anyOf` by its first that is anything but unsatisfied — so a human
    /// approval inside either is asked for as soon as it is reached, and
    /// nothing after it is looked at.
    package func verdict(state: [String: AnyCodable], event: WorkflowEvent) -> EdgeConditionVerdict {
        switch self {
        case .always:
            return .satisfied
        case .eventType(let expected):
            return Self.holds(Self.event(event, is: expected))
        case .outputMatch(let key, let value):
            return Self.holds([event.output?[key], state[key]].contains { $0?.stringValue == value })
        case .humanApproval(let question, _):
            return .awaitingApproval(question: question)
        case .allOf(let conditions):
            return Self.first(of: conditions, otherThan: .satisfied, state: state, event: event)
        case .anyOf(let conditions):
            return Self.first(of: conditions, otherThan: .notSatisfied, state: state, event: event)
        }
    }

    /// The verdict of the first of `conditions` that is not `usual`, and
    /// `usual` when every one of them is.
    private static func first(of conditions: [EdgeCondition], otherThan usual: EdgeConditionVerdict,
                              state: [String: AnyCodable], event: WorkflowEvent) -> EdgeConditionVerdict {
        for condition in conditions {
            let verdict = condition.verdict(state: state, event: event)
            if verdict != usual { return verdict }
        }
        return usual
    }

    private static func holds(_ condition: Bool) -> EdgeConditionVerdict {
        condition ? .satisfied : .notSatisfied
    }

    /// A node finishing satisfies any event-type edge; an emitted event only
    /// the edge that names its type.
    private static func event(_ event: WorkflowEvent, is expected: String) -> Bool {
        if event.type == .nodeCompleted { return true }
        return event.type == .eventEmitted && event.output?["_eventType"]?.stringValue == expected
    }
}
