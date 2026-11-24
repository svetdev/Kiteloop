import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents

/// What a `system` line carries, kept as JSON so it can cross between tasks.
final class SystemPayloadTests: XCTestCase {

    func testALineIsReadBackAsItArrived() throws {
        let event = try StreamEvent.parse(#"{"type":"system","subtype":"api_retry","attempt":2,"error":{"status":529}}"#)

        guard case .system(let subtype, let payload) = event else { return XCTFail("\(event)") }
        XCTAssertEqual(subtype, "api_retry")
        XCTAssertEqual(payload["attempt"] as? Int, 2)
        XCTAssertEqual((payload["error"] as? [String: Any])?["status"] as? Int, 529)
        XCTAssertEqual(payload.json["type"] as? String, "system")
        XCTAssertNil(payload["absent"])
    }

    func testARuntimeWritesOneAsALiteral() {
        let payload: SystemPayload = ["message": "Session not found", "code": 4]

        XCTAssertEqual(payload["message"] as? String, "Session not found")
        XCTAssertEqual(payload["code"] as? Int, 4)
        XCTAssertEqual(payload.json.count, 2)
    }

    func testAValueJSONCannotHoldIsLeftOutAndTheRestKept() {
        let payload = SystemPayload(["message": "kept", "when": Date(timeIntervalSince1970: 0)])

        XCTAssertEqual(payload["message"] as? String, "kept")
        XCTAssertNil(payload["when"])
    }

    func testARateLimitLineIsASystemLineUnderItsOwnName() throws {
        let line = #"{"type":"\#(AgentActivityEvent.rateLimitType)","rate_limit_info":{"status":"allowed_warning"}}"#

        guard case .system(let subtype, let payload) = try StreamEvent.parse(line) else { return XCTFail("not a system line") }
        XCTAssertEqual(subtype, AgentActivityEvent.rateLimitType)
        XCTAssertEqual((payload["rate_limit_info"] as? [String: Any])?["status"] as? String, "allowed_warning")
    }
}
