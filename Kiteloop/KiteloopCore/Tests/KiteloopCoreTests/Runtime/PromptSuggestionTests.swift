import XCTest
@testable import KiteloopCore

/// The line a session writes after a turn with the reply it predicts.
final class PromptSuggestionTests: XCTestCase {

    func testTheSuggestionIsReadOffItsLine() {
        let line = #"{"type": "prompt_suggestion", "suggestion": " Yes, move it to 70% ", "uuid": "u", "session_id": "s"}"#
        XCTAssertEqual(PromptSuggestion.text(inLine: line), "Yes, move it to 70%")
    }

    func testACLIIsAskedOnlyWhenItsHelpListsTheFlag() {
        let help = """
          --print                               Print response and exit
          --prompt-suggestions [value]          Turn on prompt suggestions. In print/SDK
          --remote-control [name]               Start an interactive session
        """
        XCTAssertTrue(PromptSuggestion.isOffered(inHelp: help))
        XCTAssertFalse(PromptSuggestion.isOffered(inHelp: "  --print   Print response and exit\n  --prompt-suggestions-off  x"))
        XCTAssertFalse(PromptSuggestion.isOffered(inHelp: ""))
    }

    func testAnyOtherLineOrAnEmptySuggestionIsNone() {
        XCTAssertNil(PromptSuggestion.text(inLine: #"{"type":"result","result":"it said \"prompt_suggestion\""}"#))
        XCTAssertNil(PromptSuggestion.text(inLine: #"{"type":"prompt_suggestion","suggestion":"  "}"#))
        XCTAssertNil(PromptSuggestion.text(inLine: #"{"type":"prompt_suggestion"}"#))
        XCTAssertNil(PromptSuggestion.text(inLine: "not json \"prompt_suggestion\""))
    }
}
