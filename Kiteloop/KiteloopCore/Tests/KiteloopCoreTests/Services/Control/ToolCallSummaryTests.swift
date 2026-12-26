import XCTest
@testable import KiteloopCore
@testable import KiteloopControl

/// The transcript endpoint's one line per tool call: what was done and to
/// what, in a person's words — never the raw input, and never the name of a
/// tool the reader has no reason to know.
final class ToolCallSummaryTests: XCTestCase {

    func testBashPrefersItsDescriptionOverTheCommand() {
        let input = #"{"command": "git status --short | head", "description": "Show working tree status"}"#
        XCTAssertEqual(ToolCallSummary.line(name: "Bash", input: input), "Show working tree status")
    }

    func testBashWithoutADescriptionShowsTheCommandsFirstLine() {
        let input = #"{"command": "cd Kiteloop && xcodebuild build\n  -quiet"}"#
        XCTAssertEqual(ToolCallSummary.line(name: "Bash", input: input), "Ran: cd Kiteloop && xcodebuild build")
    }

    func testAFileToolKeepsTheLastTwoPathComponents() {
        let input = #"{"file_path": "/Users/x/kiteloop/Kiteloop/Kiteloop/Services/WorktreeManager.swift", "old_string": "a", "new_string": "b"}"#
        XCTAssertEqual(ToolCallSummary.line(name: "Edit", input: input), "Edited Services/WorktreeManager.swift")
        XCTAssertEqual(ToolCallSummary.line(name: "Read", input: #"{"file_path": "CLAUDE.md"}"#), "Read CLAUDE.md")
    }

    func testSearchesShowThePatternAndAgentsTheirTask() {
        XCTAssertEqual(ToolCallSummary.line(name: "Grep", input: #"{"pattern": "func runSetupCommand", "path": "Kiteloop"}"#),
                       "Searched for func runSetupCommand")
        XCTAssertEqual(ToolCallSummary.line(name: "Agent", input: #"{"description": "Find the stall watchdog", "prompt": "…"}"#),
                       "Asked a helper: Find the stall watchdog")
    }

    func testALongSummaryIsCutWithAnEllipsisAndWhitespaceCollapsed() {
        let command = String(repeating: "word ", count: 40)
        let line = ToolCallSummary.line(name: "Bash", input: #"{"command": "\#(command)"}"#)
        XCTAssertTrue(line.hasPrefix("Ran: word word"), line)
        XCTAssertTrue(line.hasSuffix("…"), line)
        XCTAssertLessThanOrEqual(line.count, "Ran: ".count + ToolCallSummary.maxLength, line)
    }

    func testAnUnknownToolKeepsItsNameAndAKnownOneWithNothingToShowSaysWhatItDid() {
        XCTAssertEqual(ToolCallSummary.line(name: "mcp__kiteloop__send_message", input: #"{"to": "planner"}"#),
                       "mcp__kiteloop__send_message")
        XCTAssertEqual(ToolCallSummary.line(name: "Bash", input: "not json"), "Ran a command")
        XCTAssertEqual(ToolCallSummary.line(name: "Bash", input: #"{"command": "   \n"}"#), "Ran a command")
        XCTAssertEqual(ToolCallSummary.line(name: "Read", input: "{}"), "Read a file")
        XCTAssertEqual(ToolCallSummary.line(name: "mcp__x__lookup", input: #"{"query": "refunds"}"#), "mcp__x__lookup — refunds")
        XCTAssertEqual(ToolCallSummary.line(name: "WebSearch", input: #"{"query": "humidity mould"}"#),
                       "Searched the web for humidity mould")
    }
}
