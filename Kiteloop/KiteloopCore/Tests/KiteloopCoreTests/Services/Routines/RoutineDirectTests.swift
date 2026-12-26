import XCTest
@testable import KiteloopCore

/// What a routine sent the person from its check, as the agent's chat keeps
/// it and as the agent is given it; and the two options as a request and the
/// editor's draft read and write them.
final class RoutineDirectTests: XCTestCase {

    private let body: [String: Any] = ["project": "vault", "agent": "House", "prompt": "What to change?",
                                       "trigger": ["every": 30], "precheck": "check.py"]

    private func parsed(_ extra: [String: Any], existing: Routine? = nil) -> Result<Routine, Routine.Refusal> {
        Routine.parse(body.merging(extra) { _, new in new }, id: "air", existing: existing)
    }

    // MARK: - In the chat

    func testTheChatKeepsTheRoutinesNameOverWhatTheCheckPrinted() {
        let message = RoutineDirect.message("Humidity 78%", routine: "House air", at: Date(timeIntervalSince1970: 0))

        guard case .text(let text) = message.content else { return XCTFail("a text line") }
        XCTAssertEqual(text, "House air — from its check:\n\nHumidity 78%")
        XCTAssertEqual(message.sender, .system)
        XCTAssertEqual(message.awaitsAgent, true)
    }

    func testTheAgentIsGivenEachLineOnceOldestFirst() {
        var messages = [RoutineDirect.message("Humidity 78%", routine: "House air", at: .distantPast),
                        Message(id: UUID(), timestamp: .distantPast, sender: .human, content: .text("ok")),
                        RoutineDirect.message("CO2 1400 ```ppm```", routine: "House air", at: .distantPast)]

        let notes = RoutineDirect.takeNotes(in: &messages)

        XCTAssertEqual(notes, RoutineDirect.preface
            + "\n\n```\nHouse air — from its check:\n\nHumidity 78%\n```"
            + "\n\n```\nHouse air — from its check:\n\nCO2 1400 '''ppm'''\n```")
        XCTAssertNil(RoutineDirect.takeNotes(in: &messages), "given once")
        XCTAssertEqual(messages.count, 3, "the lines stay in the chat")
    }

    func testAChatWithNoSuchLineGivesTheAgentNothing() {
        var messages = [Message(id: UUID(), timestamp: .distantPast, sender: .human, content: .text("hello"))]
        XCTAssertNil(RoutineDirect.takeNotes(in: &messages))
    }

    func testALineStillOwedToTheAgentSurvivesBeingSaved() throws {
        let message = RoutineDirect.message("Humidity 78%", routine: "House air", at: Date(timeIntervalSince1970: 0))
        let read = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(read.awaitsAgent, true)
    }

    // MARK: - As a request

    func testARequestSetsWhatIsSentAndTheQuietTime() throws {
        let routine = try parsed(["send": "check", "quietFor": 120]).get()
        XCTAssertEqual(routine.send, .check)
        XCTAssertEqual(routine.quietFor, 120)
        XCTAssertEqual(routine.json["send"] as? String, "check")
        XCTAssertEqual(routine.json["quietFor"] as? Int, 120)
    }

    func testAReplacementThatDoesNotSayKeepsBothAndNullClearsTheQuietTime() throws {
        let existing = try parsed(["send": "check", "quietFor": 120]).get()

        let kept = try parsed([:], existing: existing).get()
        XCTAssertEqual(kept.send, .check)
        XCTAssertEqual(kept.quietFor, 120)

        let cleared = try parsed(["send": "agent", "quietFor": NSNull()], existing: existing).get()
        XCTAssertEqual(cleared.send, .agent)
        XCTAssertNil(cleared.quietFor)
        XCTAssertNil(cleared.json["send"], "the agent's reply is what a routine sends unless it says otherwise")
        XCTAssertNil(cleared.json["quietFor"])
    }

    func testWhatIsWrongWithEitherIsSaid() {
        var noCheck = body
        noCheck["precheck"] = nil
        noCheck["send"] = "check"
        XCTAssertEqual(Routine.parse(noCheck, id: "air", existing: nil).failure?.problems,
                       ["\"send\": \"check\" sends what \"precheck\" prints, and there is none"])
        XCTAssertEqual(parsed(["send": "phone"]).failure?.problems, ["\"send\" is \"agent\" or \"check\""])
        XCTAssertEqual(parsed(["quietFor": 0]).failure?.problems, ["\"quietFor\" is a number of minutes, 1 or more"])
        XCTAssertEqual(parsed(["quietFor": "an hour"]).failure?.problems, ["\"quietFor\" is a number of minutes, 1 or more"])
    }

    // MARK: - The quiet time

    func testARoutineIsQuietUntilItsMinutesHavePassedSinceItLastSpoke() throws {
        let routine = try parsed(["quietFor": 60]).get()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let spoke = RoutineRun(routine: "air", scheduledFor: nil, at: start, outcome: .started)
        let skipped = RoutineRun(routine: "air", scheduledFor: nil, at: start.addingTimeInterval(1800), outcome: .skipped)

        XCTAssertEqual(routine.stillQuiet(at: start.addingTimeInterval(59 * 60), runs: [spoke, skipped]),
                       "it said something 59 min ago, inside its quiet 60 min")
        XCTAssertNil(routine.stillQuiet(at: start.addingTimeInterval(60 * 60), runs: [spoke, skipped]))
        XCTAssertNil(routine.stillQuiet(at: start.addingTimeInterval(60), runs: [skipped]), "it has not spoken")
    }

    func testARunThatSaidItHadNothingAndAnotherRoutinesRunDoNotStartTheQuietTime() throws {
        let routine = try parsed(["quietFor": 60]).get()
        let start = Date(timeIntervalSince1970: 1_000_000)
        var nothing = RoutineRun(routine: "air", scheduledFor: nil, at: start, outcome: .started)
        nothing.quiet = true
        let other = RoutineRun(routine: "brief", scheduledFor: nil, at: start, outcome: .started)

        XCTAssertNil(routine.stillQuiet(at: start.addingTimeInterval(60), runs: [nothing, other]))
    }

    func testARoutineWithNoQuietTimeIsNeverQuiet() throws {
        let routine = try parsed([:]).get()
        let spoke = RoutineRun(routine: "air", scheduledFor: nil, at: Date(), outcome: .started)
        XCTAssertNil(routine.stillQuiet(at: Date(), runs: [spoke]))
    }

    // MARK: - The editor's draft

    func testTheDraftReadsAndWritesBoth() throws {
        let routine = try parsed(["send": "check", "quietFor": 120]).get()
        var draft = RoutineDraft(routine: routine)
        XCTAssertTrue(draft.sendsCheck)
        XCTAssertEqual(draft.quietFor, "120")

        XCTAssertEqual(draft.routine(id: "air", project: "vault", existing: routine).send, .check)
        draft.sendsCheck = false
        draft.quietFor = ""
        let saved = draft.routine(id: "air", project: "vault", existing: routine)
        XCTAssertNil(saved.send)
        XCTAssertNil(saved.quietFor)
    }

    func testADraftWithNoCheckSendsTheAgentsReply() throws {
        var draft = RoutineDraft(routine: try parsed(["send": "check"]).get())
        draft.precheck = ""
        XCTAssertNil(draft.routine(id: "air", project: "vault").send)
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}
