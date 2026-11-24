import XCTest
@testable import KiteloopCore
@testable import KiteloopFoundation
@testable import KiteloopWorkflow

/// Whether a workflow edge's condition holds for an event.
final class EdgeConditionVerdictTests: XCTestCase {

    private func event(_ type: WorkflowEventType, output: [String: AnyCodable]? = nil) -> WorkflowEvent {
        WorkflowEvent(executionID: "x", nodeID: "worker", agentID: "a", type: type, output: output)
    }

    private func verdict(_ condition: EdgeCondition, _ event: WorkflowEvent,
                         state: [String: AnyCodable] = [:]) -> EdgeConditionVerdict {
        condition.verdict(state: state, event: event)
    }

    private let approval = EdgeCondition.humanApproval(question: "Ship it?", deniedEdge: nil)

    func testAnUnconditionalEdgeAlwaysHolds() {
        XCTAssertEqual(verdict(.always, event(.nodeFailed)), .satisfied)
    }

    func testANodeFinishingSatisfiesAnyEventTypeEdge() {
        XCTAssertEqual(verdict(.eventType("review.passed"), event(.nodeCompleted)), .satisfied)
    }

    func testAnEmittedEventSatisfiesOnlyTheEdgeNamingItsType() {
        let emitted = event(.eventEmitted, output: ["_eventType": .string("review.passed")])

        XCTAssertEqual(verdict(.eventType("review.passed"), emitted), .satisfied)
        XCTAssertEqual(verdict(.eventType("review.failed"), emitted), .notSatisfied)
        XCTAssertEqual(verdict(.eventType("review.passed"), event(.eventEmitted)), .notSatisfied)
        XCTAssertEqual(verdict(.eventType("review.passed"), event(.timedOut)), .notSatisfied)
    }

    func testAnOutputMatchReadsTheEventThenTheState() {
        let match = EdgeCondition.outputMatch(key: "verdict", value: "pass")

        XCTAssertEqual(verdict(match, event(.nodeCompleted, output: ["verdict": .string("pass")])), .satisfied)
        XCTAssertEqual(verdict(match, event(.nodeCompleted), state: ["verdict": .string("pass")]), .satisfied)
        XCTAssertEqual(verdict(match, event(.nodeCompleted, output: ["verdict": .string("fail")]),
                               state: ["verdict": .string("pass")]), .satisfied, "the state still counts")
        XCTAssertEqual(verdict(match, event(.nodeCompleted, output: ["verdict": .string("fail")])), .notSatisfied)
        XCTAssertEqual(verdict(match, event(.nodeCompleted)), .notSatisfied)
    }

    func testAHumanApprovalWaitsWithItsQuestion() {
        XCTAssertEqual(verdict(approval, event(.nodeCompleted)), .awaitingApproval(question: "Ship it?"))
    }

    func testAllOfIsDecidedByItsFirstConditionThatDoesNotHold() {
        let never = EdgeCondition.outputMatch(key: "verdict", value: "pass")

        XCTAssertEqual(verdict(.allOf([.always, .eventType("x")]), event(.nodeCompleted)), .satisfied)
        XCTAssertEqual(verdict(.allOf([]), event(.nodeCompleted)), .satisfied)
        XCTAssertEqual(verdict(.allOf([.always, never, approval]), event(.nodeCompleted)), .notSatisfied,
                       "nobody is asked once something has failed")
        XCTAssertEqual(verdict(.allOf([.always, approval, never]), event(.nodeCompleted)),
                       .awaitingApproval(question: "Ship it?"))
    }

    func testAnyOfIsDecidedByItsFirstConditionThatHoldsOrWaits() {
        let never = EdgeCondition.outputMatch(key: "verdict", value: "pass")

        XCTAssertEqual(verdict(.anyOf([never, .always, approval]), event(.nodeCompleted)), .satisfied)
        XCTAssertEqual(verdict(.anyOf([never, approval, .always]), event(.nodeCompleted)),
                       .awaitingApproval(question: "Ship it?"))
        XCTAssertEqual(verdict(.anyOf([never, never]), event(.nodeCompleted)), .notSatisfied)
        XCTAssertEqual(verdict(.anyOf([]), event(.nodeCompleted)), .notSatisfied)
    }

    func testConditionsNestInsideOneAnother() {
        let nested = EdgeCondition.allOf([.anyOf([.outputMatch(key: "a", value: "1"), .always]),
                                          .outputMatch(key: "b", value: "2")])

        XCTAssertEqual(verdict(nested, event(.nodeCompleted), state: ["b": .string("2")]), .satisfied)
        XCTAssertEqual(verdict(nested, event(.nodeCompleted)), .notSatisfied)
    }
}
