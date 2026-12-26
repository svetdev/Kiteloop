import XCTest
@testable import KiteloopCore
@testable import KiteloopControl

/// `OperatorToolsKnowledge.orientation` — what every agent is told about
/// running inside Kiteloop, whatever credential it holds. An agent that was
/// asked for "a reminder" and knew none of this set a timer in its own
/// session, which nothing in the app shows and which ends with the session.
final class OperatorToolsOrientationTests: XCTestCase {

    private let orientation = OperatorToolsKnowledge.orientation

    func testItSaysWhereTheAgentRunsAndNamesTheAppsFourWaysOfDoingThingsLater() {
        XCTAssertTrue(orientation.contains("You are an agent in **Kiteloop**"))
        for word in ["**A routine**", "**A to-do**", "**A notice**", "**A backlog item**"] {
            XCTAssertTrue(orientation.contains(word), word)
        }
    }

    func testItSteersAwayFromTheSessionsOwnTimers() {
        XCTAssertTrue(orientation.contains("Do not reach for the session's own timers"))
    }

    /// It is given to an agent that holds no token, so it may name neither a
    /// call nor the variables a token arrives in.
    func testItCitesNoEndpointAndNoCredential() {
        XCTAssertFalse(orientation.contains("KITELOOP_"))
        XCTAssertFalse(orientation.contains("/v1"))
    }

    func testEveryNoteOpensWithIt() {
        for note in [OperatorToolsKnowledge.note, OperatorToolsKnowledge.readOnlyNote,
                     OperatorToolsKnowledge.withoutAccessNote] {
            XCTAssertTrue(note.hasPrefix(orientation))
        }
    }

    func testAnAgentWithoutAccessIsToldItHoldsNoCredentialAndWhatToDoInstead() {
        let note = OperatorToolsKnowledge.withoutAccessNote

        XCTAssertTrue(note.contains("Operator tools are off for you"))
        XCTAssertTrue(note.contains("turn **Operator Tools** on in your settings"))
        XCTAssertFalse(note.contains("KITELOOP_"))
    }

    func testTheOperatorNoteSaysARoutineIsHeldForApproval() {
        XCTAssertTrue(OperatorToolsKnowledge.note.contains("`PUT $KITELOOP_CONTROL_URL/routines/<id>` and is held"))
    }

    func testAnAgentThatSaysNothingHasOperatorTools() throws {
        XCTAssertTrue(AgentControlAccess.enabledWhenUnstated)
        let agent = try JSONDecoder().decode(Agent.self, from: Data(#"{"name": "Coach"}"#.utf8))
        XCTAssertTrue(agent.operatorToolsEnabled)
        let off = try JSONDecoder().decode(Agent.self, from: Data(#"{"name": "Coach", "operatorToolsEnabled": false}"#.utf8))
        XCTAssertFalse(off.operatorToolsEnabled)
    }
}
