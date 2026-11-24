import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents

/// A finished turn should read as what the agent said, so runs of tool calls
/// fold into one line. What must never fold is asserted beside what does: a
/// call that failed, one still unanswered, one whose task is running, and
/// everything that is not a call.
final class ToolCallFoldingTests: XCTestCase {

    private func call(_ id: String, _ name: String = "Bash") -> Message {
        Message(id: UUID(), timestamp: .now, sender: .agent("a"),
                content: .toolCall(Message.ToolCall(id: id, name: name, input: "{}")))
    }

    private func text(_ words: String, from sender: Message.Sender = .agent("a")) -> Message {
        Message(id: UUID(), timestamp: .now, sender: sender, content: .text(words))
    }

    private func answered(_ ids: String..., failing: Set<String> = []) -> [String: Message.ToolResult] {
        Dictionary(uniqueKeysWithValues: ids.map { id in
            (id, Message.ToolResult(id: "r-\(id)", toolCallID: id, output: failing.contains(id) ? "Error: no such file" : "ok"))
        })
    }

    /// What each row is: a fold's size, or "row".
    private func shape(_ rows: [ChatRow]) -> [String] {
        rows.map { row in
            if case .fold(let fold) = row { return "fold(\(fold.calls.count))" }
            return "row"
        }
    }

    func testCallsInARowFoldIntoOneRowAndTextStaysItsOwn() {
        let messages = [text("hi", from: .human), call("1"), call("2", "Read"), call("3", "Edit"), text("Done.")]

        let rows = ToolCallFolding.rows(messages, context: .init(results: answered("1", "2", "3")))

        XCTAssertEqual(shape(rows), ["row", "fold(3)", "row"])
        guard case .fold(let fold) = rows[1] else { return XCTFail("the calls fold") }
        XCTAssertEqual(fold.id, messages[1].id, "a fold is known by its first call, so it keeps its identity as it grows")
        XCTAssertEqual(fold.summary, "3 steps: 1 command, 1 read, 1 edit")
    }

    func testASingleCallIsNotFolded() {
        let rows = ToolCallFolding.rows([call("1"), text("Done.")], context: .init(results: answered("1")))

        XCTAssertEqual(shape(rows), ["row", "row"])
    }

    func testAFailedCallKeepsItsOwnRowBetweenTheFoldsAroundIt() {
        let messages = [call("1"), call("2"), call("3"), call("4"), call("5")]

        let rows = ToolCallFolding.rows(messages, context: .init(results: answered("1", "2", "3", "4", "5", failing: ["3"])))

        XCTAssertEqual(shape(rows), ["fold(2)", "row", "fold(2)"])
        XCTAssertEqual(rows[1].id, messages[2].id)
    }

    func testACallThatHasNotAnsweredKeepsItsOwnRow() {
        let rows = ToolCallFolding.rows([call("1"), call("2"), call("3")], context: .init(results: answered("1", "2")))

        XCTAssertEqual(shape(rows), ["fold(2)", "row"])
    }

    func testACallWhoseTaskIsStillRunningKeepsItsOwnRow() {
        let context = ToolCallFolding.Context(results: answered("1", "2", "3"), standsAlone: ["2"])

        XCTAssertEqual(shape(ToolCallFolding.rows([call("1"), call("2"), call("3")], context: context)), ["row", "row", "row"])
    }

    func testTextBetweenCallsEndsTheRun() {
        let messages = [call("1"), call("2"), text("Now the tests."), call("3"), call("4")]

        let rows = ToolCallFolding.rows(messages, context: .init(results: answered("1", "2", "3", "4")))

        XCTAssertEqual(shape(rows), ["fold(2)", "row", "fold(2)"])
    }

    func testARunDoesNotContinueThroughAMessageSomethingIsDrawnAbove() {
        let messages = [call("1"), call("2"), call("3"), call("4")]
        let context = ToolCallFolding.Context(results: answered("1", "2", "3", "4"), startsAfresh: [messages[2].id])

        let rows = ToolCallFolding.rows(messages, context: context)

        XCTAssertEqual(shape(rows), ["fold(2)", "fold(2)"])
        XCTAssertEqual(rows[1].id, messages[2].id, "the day marker's message opens the second fold")
    }

    func testOnlyTheFoldAfterThePersonsLastMessageIsInTheLatestTurn() {
        let messages = [text("first", from: .human), call("1"), call("2"), text("Done."),
                        text("second", from: .human), call("3"), call("4")]

        let rows = ToolCallFolding.rows(messages, context: .init(results: answered("1", "2", "3", "4")))

        let folds = rows.compactMap { row -> ToolCallFold? in
            if case .fold(let fold) = row { return fold }
            return nil
        }
        XCTAssertEqual(folds.map(\.inLatestTurn), [false, true])
        XCTAssertTrue(folds[0].contains(messages[2].id))
        XCTAssertFalse(folds[0].contains(messages[5].id))
        XCTAssertFalse(folds[0].contains(nil))
    }

    func testAFoldIsOpenWhileItsTurnRunsAndClosedOnceItEndsUnlessThePersonChose() {
        let messages = [text("first", from: .human), call("1"), call("2"), text("second", from: .human), call("3"), call("4")]
        let folds = ToolCallFolding.rows(messages, context: .init(results: answered("1", "2", "3", "4")))
            .compactMap { row -> ToolCallFold? in
                if case .fold(let fold) = row { return fold }
                return nil
            }
        let (earlier, latest) = (folds[0], folds[1])

        XCTAssertTrue(latest.isExpanded(chosen: nil, isStreaming: true, currentMatch: nil), "the running turn's work can be watched")
        XCTAssertFalse(latest.isExpanded(chosen: nil, isStreaming: false, currentMatch: nil), "and folds away when the turn ends")
        XCTAssertFalse(earlier.isExpanded(chosen: nil, isStreaming: true, currentMatch: nil), "an earlier turn's stays folded")
        XCTAssertTrue(earlier.isExpanded(chosen: true, isStreaming: false, currentMatch: nil))
        XCTAssertFalse(latest.isExpanded(chosen: false, isStreaming: true, currentMatch: nil), "closed by hand stays closed")
        XCTAssertTrue(earlier.isExpanded(chosen: false, isStreaming: false, currentMatch: messages[2].id),
                      "the find bar's match is never left hidden")
    }

    func testEveryMessageIsDrawnOnceInItsOrder() {
        let messages = [text("go", from: .human), call("1"), call("2"), call("3"), text("Half way."), call("4"), call("5")]

        let rows = ToolCallFolding.rows(messages, context: .init(results: answered("1", "2", "4", "5", failing: ["2"])))

        let drawn = rows.flatMap { row -> [UUID] in
            switch row {
            case .message(let message): [message.id]
            case .fold(let fold): fold.calls.map(\.id)
            }
        }
        XCTAssertEqual(drawn, messages.map(\.id))
    }

    func testTheSummaryCountsEachKindInTheOrderItFirstAppears() {
        let names = ["Read", "Bash", "Bash", "Grep", "Glob", "Edit", "Write", "Agent", "WebFetch", "web_navigate", "recall_knowledge", "Bash"]

        XCTAssertEqual(ToolCallFolding.summary(of: names),
                       "12 steps: 1 read, 3 commands, 2 searches, 2 edits, 1 subagent, 2 web calls, 1 other tool")
    }
}
