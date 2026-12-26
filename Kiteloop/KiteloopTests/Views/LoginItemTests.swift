import XCTest
@testable import Kiteloop

/// The login-item switch in Settings: it asks macOS for what was chosen, and
/// says why when macOS would not have it. No login item is touched — the
/// calls to macOS are closures here.
final class LoginItemTests: XCTestCase {

    private struct Refused: LocalizedError {
        var errorDescription: String? { "Operation not permitted" }
    }

    func testTurningItOnAndOffAsksForExactlyThat() {
        var asked: [String] = []
        let item = LoginItem(isOn: { false }, turnOn: { asked.append("on") }, turnOff: { asked.append("off") })

        XCTAssertNil(item.set(true))
        XCTAssertNil(item.set(false))

        XCTAssertEqual(asked, ["on", "off"])
    }

    func testARefusalIsSaidInWords() {
        let item = LoginItem(isOn: { false }, turnOn: { throw Refused() }, turnOff: { throw Refused() })

        XCTAssertEqual(item.set(true), "macOS would not add the login item: Operation not permitted")
        XCTAssertEqual(item.set(false), "macOS would not remove the login item: Operation not permitted")
    }
}
