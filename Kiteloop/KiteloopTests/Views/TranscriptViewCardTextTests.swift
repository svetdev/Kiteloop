import KiteloopCore
import XCTest
@testable import Kiteloop

/// Transcript mode prints a plan card and an agent's question as text, so a
/// conversation read or copied there keeps the plan and what was asked.
/// Permission requests stay out of it.
final class TranscriptViewCardTextTests: XCTestCase {

    private func agentMessage(_ content: Message.Content) -> Message {
        Message(id: UUID(), timestamp: .now, sender: .agent("Planner"), content: content)
    }

    func testAnUnansweredPlanPrintsItsText() {
        let plan = agentMessage(.plan(Message.PlanProposal(text: "# Plan\n\n1. Add the helper")))

        let text = TranscriptView.cardText(for: plan)

        XCTAssertEqual(text, "# Plan\n\n1. Add the helper")
    }

    func testAnAnsweredPlanAlsoPrintsWhatWasChosen() {
        let plan = agentMessage(.plan(Message.PlanProposal(text: "1. Add the helper", answer: .approveAuto)))

        let text = TranscriptView.cardText(for: plan)

        XCTAssertTrue(text?.contains("1. Add the helper") == true, "the plan's text is missing: \(text ?? "nil")")
        XCTAssertTrue(text?.contains("Approved — building in Auto") == true,
                      "the choice is missing: \(text ?? "nil")")
        XCTAssertTrue(text?.contains(PlanCard.answeredLabel(.approveAuto)) == true)
    }

    func testAnAgentsQuestionPrintsTheQuestion() {
        let question = agentMessage(.approval(Message.ApprovalRequest(
            id: "q1", action: "Which branch should I base this on?", tool: "ask_human"
        )))

        XCTAssertEqual(TranscriptView.cardText(for: question), "Which branch should I base this on?")
    }

    func testAPermissionRequestPrintsNothing() {
        let request = agentMessage(.approval(Message.ApprovalRequest(
            id: "p1", action: "Run rm -rf build", tool: "Bash"
        )))

        XCTAssertNil(TranscriptView.cardText(for: request))
    }

    func testAToolResultShowsItsFirstLineWithAnythingOnItCutToOneLine() {
        XCTAssertEqual(TranscriptView.resultPreview("\n   \nfirst real line\nsecond"), "first real line")
        XCTAssertEqual(TranscriptView.resultPreview(""), "")
        XCTAssertEqual(TranscriptView.resultPreview(String(repeating: "x", count: 200)).count, 80)
    }

    @MainActor
    func testEachKindOfMessageRendersAsItsOwnLine() {
        func message(_ sender: Message.Sender, _ content: Message.Content) -> Message {
            Message(id: UUID(), timestamp: Date(), sender: sender, content: content)
        }
        let messages: [Message] = [
            message(.human, .text("Ship it?")),
            message(.agent("Builder"), .text("Yes.")),
            message(.agent("Builder"), .thinking("weighing the options")),
            .toolCall(.init(id: "c1", name: "Bash", input: #"{"command": "ls"}"#), agent: "Builder"),
            .toolCall(.init(id: "c2", name: "Mystery", input: "not json"), agent: "Builder"),
            .toolResult(.init(id: "r1", toolCallID: "c1", output: "\nREADME.md\nmore"), agent: "Builder"),
            message(.system, .text("Session restarted")),
            message(.system, .systemEvent(.init(kind: .compaction, detail: "Context compacted"))),
            message(.system, .error("The CLI exited")),
            message(.agent("Builder"), .image(Data())),
        ]

        let text = TranscriptView(messages: messages).renderTranscript(isDark: false).string

        XCTAssertEqual(text, """
        You:
        Ship it?

        Builder:
        Yes.

        💭 weighing the options
        ⚙ Bash  ls
        ⚙ Mystery
        ✓ README.md
        Session restarted
        ── ⚗️ Context compacted ──
        The CLI exited
        [Image]

        """)
    }
}
