import XCTest
@testable import KiteloopCore

/// A spaced pipe is the backlog line's field separator. Outside quotes it is
/// closed up — the shell runs `a|b` the same — instead of being refused.
final class ClosingSpacedPipesTests: XCTestCase {

    func testAPipeOutsideQuotesIsClosedUp() {
        XCTAssertEqual(DefinitionOfReady.closingSpacedPipes("python3 run.py --json | python3 check.py | grep -q ok"),
                       "python3 run.py --json|python3 check.py|grep -q ok")
    }

    func testAPipeInsideQuotesIsLeftAlone() {
        XCTAssertEqual(DefinitionOfReady.closingSpacedPipes("grep -E 'a | b' log | wc -l"), "grep -E 'a | b' log|wc -l")
        XCTAssertEqual(DefinitionOfReady.closingSpacedPipes("sh -c \"x | y\""), "sh -c \"x | y\"")
    }

    func testOrAndUnspacedPipesAreUntouched() {
        XCTAssertEqual(DefinitionOfReady.closingSpacedPipes("make a || make b"), "make a || make b")
        XCTAssertEqual(DefinitionOfReady.closingSpacedPipes("a|b"), "a|b")
    }
}
