@testable import KiteloopCore
import XCTest

/// `PromptFold` — the head of a long prompt the chat draws until it is expanded.
final class PromptFoldTests: XCTestCase {

    private func lines(_ count: Int) -> String {
        (1...count).map { "line \($0)" }.joined(separator: "\n")
    }

    func testAShortPromptIsNotFolded() {
        XCTAssertNil(PromptFold.of("one\ntwo"))
        XCTAssertNil(PromptFold.of(""))
        XCTAssertNil(PromptFold.of(lines(40)), "exactly the limit shows whole")
        XCTAssertNil(PromptFold.of(lines(40) + "\n"), "a trailing newline is not a line")
    }

    func testALongPromptShowsItsFirstLinesAndCountsTheWhole() throws {
        let fold = try XCTUnwrap(PromptFold.of(lines(41)))
        XCTAssertEqual(fold.head, lines(40))
        XCTAssertEqual(fold.totalLines, 41)
        XCTAssertEqual(fold.expandLabel, "… 41 lines — show all")
    }

    func testOnlyBlankLinesPastTheLimitAreNotWorthAFold() {
        XCTAssertNil(PromptFold.of(lines(40) + "\n\n\n  \n"))
    }

    func testOneVeryLongLineIsCutAtTheCharacterLimit() throws {
        let fold = try XCTUnwrap(PromptFold.of(String(repeating: "x", count: 50), characterLimit: 10))
        XCTAssertEqual(fold.head, String(repeating: "x", count: 10))
        XCTAssertEqual(fold.totalLines, 1)
        XCTAssertEqual(fold.expandLabel, "… 1 line — show all")
    }

    func testTheCutNeverSplitsACharacter() throws {
        // "e" and a combining acute: two scalars, one character. A limit of 5
        // scalars lands inside the third.
        let decomposed = String(repeating: "e\u{301}", count: 20)
        let fold = try XCTUnwrap(PromptFold.of(decomposed, characterLimit: 5))
        XCTAssertTrue(decomposed.hasPrefix(fold.head))
        XCTAssertEqual(fold.head.unicodeScalars.count % 2, 0, "no accent left without its letter")
    }

    func testWhicheverLimitComesFirstCuts() throws {
        let fold = try XCTUnwrap(PromptFold.of("ab\ncd\nef\ngh", lineLimit: 2, characterLimit: 100))
        XCTAssertEqual(fold.head, "ab\ncd")
        XCTAssertEqual(fold.totalLines, 4)
    }
}
