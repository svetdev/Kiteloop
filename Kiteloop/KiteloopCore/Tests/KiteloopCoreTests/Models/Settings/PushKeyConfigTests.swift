import XCTest
@testable import KiteloopCore
@testable import KiteloopSettings

/// The push key's settings: usable only when all three parts are filled in.
final class PushKeyConfigTests: XCTestCase {

    func testAKeyWithAllThreePartsIsComplete() {
        XCTAssertTrue(PushKeyConfig(keyPath: "/keys/AuthKey.p8", keyID: "KEY1234567", teamID: "TEAM123456").isComplete)
    }

    func testAKeyMissingAnyPartIsNotComplete() {
        XCTAssertFalse(PushKeyConfig(keyPath: "", keyID: "KEY1234567", teamID: "TEAM123456").isComplete)
        XCTAssertFalse(PushKeyConfig(keyPath: "/keys/AuthKey.p8", keyID: "   ", teamID: "TEAM123456").isComplete)
        XCTAssertFalse(PushKeyConfig(keyPath: "/keys/AuthKey.p8", keyID: "KEY1234567", teamID: "").isComplete)
    }

    func testAKeyOutlivesBeingSaved() throws {
        let key = PushKeyConfig(keyPath: "/keys/AuthKey.p8", keyID: "KEY1234567", teamID: "TEAM123456")

        XCTAssertEqual(try JSONDecoder().decode(PushKeyConfig.self, from: JSONEncoder().encode(key)), key)
    }
}
