import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents
@testable import KiteloopControl

/// What an agent events stream sends: each message once when it is new, again
/// when what it flattens to changes, and nothing for a change the phone cannot
/// see.
final class AgentTranscriptTests: XCTestCase {

    private func text(_ body: String, from sender: Message.Sender = .agent("Builder"), id: UUID = UUID()) -> Message {
        Message(id: id, timestamp: Date(timeIntervalSince1970: 0), sender: sender, content: .text(body))
    }

    func testAStreamStartingFromNowSendsOnlyWhatArrivesLater() {
        let old = [text("hi", from: .human), text("hello")]
        var tracker = AgentTranscript.Tracker(messages: old, after: nil)

        XCTAssertTrue(tracker.changes(in: old).isEmpty)
        let new = text("more")
        let changes = tracker.changes(in: old + [new])
        XCTAssertEqual(changes.map { $0["id"] as? String }, [new.id.uuidString])
    }

    func testAReplyStillStreamingIsSentAgainUnderItsIDEachTimeItGrows() {
        let id = UUID()
        var tracker = AgentTranscript.Tracker(messages: [], after: nil)

        XCTAssertEqual(tracker.changes(in: [text("Found", id: id)]).first?["text"] as? String, "Found")
        XCTAssertEqual(tracker.changes(in: [text("Found it", id: id)]).first?["text"] as? String, "Found it")
        XCTAssertTrue(tracker.changes(in: [text("Found it", id: id)]).isEmpty, "unchanged sends nothing")
    }

    func testAfterSendsEverythingPastThatMessage() {
        let messages = [text("one"), text("two"), text("three")]
        var tracker = AgentTranscript.Tracker(messages: messages, after: messages[0].id)

        XCTAssertEqual(tracker.changes(in: messages).compactMap { $0["text"] as? String }, ["two", "three"])
    }

    func testAnAfterTheChatDoesNotHoldSendsTheWholeWindow() {
        let messages = [text("one"), text("two")]
        var tracker = AgentTranscript.Tracker(messages: messages, after: UUID())

        XCTAssertEqual(tracker.changes(in: messages).count, 2)
    }

    func testAMessageThatFlattensToNothingIsNeverSent() {
        let empty = text("")
        var tracker = AgentTranscript.Tracker(messages: [], after: nil)

        XCTAssertTrue(tracker.changes(in: [empty]).isEmpty)
    }

    func testTheTailIsTheNewestMessagesOldestFirst() {
        let messages = (1...5).map { text("m\($0)") }

        XCTAssertEqual(AgentTranscript.tail(of: messages, limit: 2).compactMap { $0["text"] as? String }, ["m4", "m5"])
    }

    // MARK: - Cards the phone answers

    func testAnOpenPlanFlattensWithItsTextAndOpen() throws {
        let msg = Message(id: UUID(), timestamp: .now, sender: .agent("Planner"),
                          content: .plan(Message.PlanProposal(text: "1. Do it")))

        let flat = try XCTUnwrap(AgentTranscript.message(msg))

        XCTAssertEqual(flat["kind"] as? String, "plan")
        XCTAssertEqual(flat["text"] as? String, "1. Do it")
        XCTAssertEqual((flat["plan"] as? [String: Any])?["open"] as? Bool, true)
    }

    func testAnsweringAPlanIsAChangeTheStreamSends() {
        let id = UUID()
        func plan(_ answer: Message.PlanProposal.Answer?) -> Message {
            Message(id: id, timestamp: .now, sender: .agent("Planner"),
                    content: .plan(Message.PlanProposal(text: "1. Do it", answer: answer)))
        }
        var tracker = AgentTranscript.Tracker(messages: [plan(nil)], after: nil)

        let changes = tracker.changes(in: [plan(.approveAuto)])

        XCTAssertEqual((changes.first?["plan"] as? [String: Any])?["answer"] as? String, "approveAuto")
    }

    func testAnAskHumanQuestionFlattensWithItsRequest() throws {
        let msg = Message(id: UUID(), timestamp: .now, sender: .agent("Builder"),
                          content: .approval(Message.ApprovalRequest(id: "tool-7", action: "Keep the old rounding?", tool: "ask_human")))

        let flat = try XCTUnwrap(AgentTranscript.message(msg))

        XCTAssertEqual(flat["kind"] as? String, "question")
        XCTAssertEqual(flat["text"] as? String, "Keep the old rounding?")
        XCTAssertEqual((flat["question"] as? [String: Any])?["request"] as? String, "tool-7")
        XCTAssertEqual((flat["question"] as? [String: Any])?["open"] as? Bool, true)
    }

    func testAPermissionCardFlattensWithItsRequestAndWhatAlwaysWouldRemember() throws {
        let request = PermissionPrompt.Request(
            id: "req-1", toolName: "Bash", input: #"{"command":"make test"}"#,
            suggestions: [.init(label: "Always allow Bash(make test) in this project", json: "{}")])
        var messages = [PermissionCards.card(for: request, subagent: "Run the tests", agentID: "Builder")]

        let flat = try XCTUnwrap(AgentTranscript.message(messages[0]))
        XCTAssertEqual(flat["kind"] as? String, "permission")
        XCTAssertEqual(flat["text"] as? String, "Run the tests — make test")
        let state = try XCTUnwrap(flat["permission"] as? [String: Any])
        XCTAssertEqual(state["request"] as? String, "req-1")
        XCTAssertEqual(state["open"] as? Bool, true)
        XCTAssertEqual(state["tool"] as? String, "Bash")
        XCTAssertEqual(state["subagent"] as? String, "Run the tests")
        XCTAssertEqual(state["always"] as? [String], ["Always allow Bash(make test) in this project"])
        XCTAssertNil(state["answer"])

        var tracker = AgentTranscript.Tracker(messages: messages, after: nil)
        XCTAssertNotNil(PermissionCards.deny("req-1", in: &messages))
        let changed = try XCTUnwrap(tracker.changes(in: messages).first?["permission"] as? [String: Any])
        XCTAssertEqual(changed["open"] as? Bool, false, "answering a card is a change the stream sends")
        XCTAssertEqual(changed["answer"] as? String, "denied")
    }

    func testAPermissionCardCarriesItsTextFieldsAndReadsAsSentOnceReworded() throws {
        let request = PermissionPrompt.Request(id: "req-1", toolName: "Bash", input: #"{"command":"make"}"#)
        var messages = [PermissionCards.card(for: request, subagent: nil, agentID: "Builder")]

        let open = try XCTUnwrap(AgentTranscript.message(messages[0])?["permission"] as? [String: Any])
        XCTAssertEqual(open["fields"] as? [[String: String]], [["name": "command", "value": "make"]])
        XCTAssertEqual(open["edited"] as? Bool, false)

        _ = PermissionCards.allow("req-1", edits: ["command": "make test"], in: &messages)
        let sent = try XCTUnwrap(AgentTranscript.message(messages[0])?["permission"] as? [String: Any])
        XCTAssertEqual(sent["fields"] as? [[String: String]], [["name": "command", "value": "make test"]])
        XCTAssertEqual(sent["edited"] as? Bool, true)
    }

    func testAChoicesCardFlattensWithItsQuestionsAndTheirOptions() throws {
        let input = #"{"questions":[{"question":"Tea or coffee?","header":"Drink","multiSelect":false,"options":[{"label":"Tea","description":"Leaves"}]}]}"#
        var messages = [PermissionCards.card(for: PermissionPrompt.Request(id: "req-2", toolName: "AskUserQuestion", input: input),
                                             subagent: nil, agentID: "Builder")]

        let flat = try XCTUnwrap(AgentTranscript.message(messages[0]))
        XCTAssertEqual(flat["kind"] as? String, "choices")
        XCTAssertEqual(flat["text"] as? String, "Tea or coffee?")
        let state = try XCTUnwrap(flat["choices"] as? [String: Any])
        XCTAssertEqual(state["request"] as? String, "req-2")
        XCTAssertEqual(state["open"] as? Bool, true)
        let question = try XCTUnwrap((state["questions"] as? [[String: Any]])?.first)
        XCTAssertEqual(question["header"] as? String, "Drink")
        XCTAssertEqual(question["multiSelect"] as? Bool, false)
        XCTAssertEqual((question["options"] as? [[String: String]])?.first, ["label": "Tea", "description": "Leaves"])

        XCTAssertNotNil(PermissionCards.answer("req-2", with: ["Tea"], in: &messages))
        let answered = try XCTUnwrap(AgentTranscript.message(messages[0])?["choices"] as? [String: Any])
        XCTAssertEqual(answered["open"] as? Bool, false)
        XCTAssertEqual(answered["answers"] as? [String], ["Tea"])
    }

    func testAnAgentsMessageIsHeadedWithItsNameNotItsID() throws {
        let id = "4EEF0340-6569-46C2-B832-50BD7D620E8E"
        let names = [id: "House"]
        let reply = text("Humidity is 72%", from: .agent(id))

        XCTAssertEqual(AgentTranscript.message(reply, agentName: { names[$0] ?? $0 })?["sender"] as? String, "House")
        XCTAssertEqual(AgentTranscript.tail(of: [reply], limit: 5, agentName: { names[$0] ?? $0 }).first?["sender"] as? String,
                       "House")
        var tracker = AgentTranscript.Tracker(messages: [], after: nil, agentName: { names[$0] ?? $0 })
        XCTAssertEqual(tracker.changes(in: [reply]).first?["sender"] as? String, "House")
        // An id no teammate has reads as given.
        XCTAssertEqual(AgentTranscript.message(text("hi", from: .agent("guest")), agentName: { names[$0] ?? $0 })?["sender"] as? String,
                       "guest")
    }

    func testAFileToolCarriesItsWholePath() throws {
        let call = Message.ToolCall(id: "t1", name: "Edit", input: #"{"file_path":"/Users/me/project/src/ledger/refund.ts"}"#)
        let msg = Message(id: UUID(), timestamp: .now, sender: .agent("Builder"), content: .toolCall(call))

        let flat = try XCTUnwrap(AgentTranscript.message(msg))

        XCTAssertEqual(flat["path"] as? String, "/Users/me/project/src/ledger/refund.ts")
        let bash = Message(id: UUID(), timestamp: .now, sender: .agent("Builder"),
                           content: .toolCall(Message.ToolCall(id: "t2", name: "Bash", input: #"{"command":"ls"}"#)))
        XCTAssertNil(AgentTranscript.message(bash)?["path"])
    }

    func testAnApprovalForAnotherToolStaysOut() {
        let msg = Message(id: UUID(), timestamp: .now, sender: .agent("Builder"),
                          content: .approval(Message.ApprovalRequest(id: "t", action: "rm -rf", tool: "Bash")))

        XCTAssertNil(AgentTranscript.message(msg))
    }

    func testAPromptARoutineSentNamesItsRoutineAndNothingElseDoes() throws {
        var prompt = text("Read the class log and say what to drill.", from: .human)
        XCTAssertNil(AgentTranscript.message(prompt)?["routine"])

        prompt.routine = "Class cue"
        XCTAssertEqual(AgentTranscript.message(prompt)?["routine"] as? String, "Class cue")
        XCTAssertEqual(AgentTranscript.message(prompt)?["sender"] as? String, "you")

        let kept = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(prompt))
        XCTAssertEqual(kept.routine, "Class cue", "the mark survives the chat being saved")
    }
}
