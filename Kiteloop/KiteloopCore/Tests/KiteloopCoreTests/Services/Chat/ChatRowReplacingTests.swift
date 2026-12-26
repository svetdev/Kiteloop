import XCTest
@testable import KiteloopAgents

/// `ChatRow.replacing` is how the chat list shows a streamed reply's newest
/// text without working every row out again.
final class ChatRowReplacingTests: XCTestCase {

    private func text(of row: ChatRow) -> String? {
        guard case .message(let message) = row, case .text(let text) = message.content else { return nil }
        return text
    }

    func testTheMessagesOwnRowIsReplacedAndTheRestKept() {
        let question = Message.human("hi")
        let reply = Message.agentText("Hel", agent: "a")
        var grown = reply
        grown.content = .text("Hello")

        let rows = ChatRow.replacing(grown, in: [.message(question), .message(reply)])

        XCTAssertEqual(rows.map(\.id), [question.id, reply.id])
        XCTAssertEqual(text(of: rows[0]), "hi")
        XCTAssertEqual(text(of: rows[1]), "Hello")
    }

    func testAMessageWithNoRowOfItsOwnChangesNothing() {
        let reply = Message.agentText("kept", agent: "a")
        let call = Message.toolCall(.init(id: "c1", name: "Read", input: "{}"), agent: "a")
        let fold = ToolCallFold(calls: [call], inLatestTurn: true)

        let rows = ChatRow.replacing(.agentText("elsewhere", agent: "a"), in: [.message(reply), .fold(fold)])
        XCTAssertEqual(rows.map(\.id), [reply.id, call.id])
        XCTAssertEqual(text(of: rows[0]), "kept")

        // a call folded into a run is not a row of its own
        XCTAssertEqual(ChatRow.replacing(call, in: [.fold(fold)]).map(\.id), [call.id])
        XCTAssertEqual(ChatRow.replacing(reply, in: []).count, 0)
    }
}
