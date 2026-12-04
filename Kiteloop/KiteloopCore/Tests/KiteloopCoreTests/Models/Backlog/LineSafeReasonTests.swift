import XCTest
@testable import KiteloopCore

/// A `blocked:` reason that does not read back makes the serializer keep the
/// item's old line — a failed job then stayed `active` and was started again.
final class LineSafeReasonTests: XCTestCase {

    private func readBack(_ reason: String) -> BacklogItem? {
        let item = BacklogItem(id: "long-job", title: "A long job", status: .blocked, type: .local,
                               flow: .job, blockedReason: BacklogItem.lineSafeReason(reason))
        let line = BacklogSerializer.serializeItem(item)
        return BacklogParser.parseItemLineWithUnrecognisedFields(line, verifyDefault: nil)?.item
    }

    func testAVerifyFailureQuotingASpacedPipeReadsBackBlocked() throws {
        let reason = "job failed: verify `python3 check.py | grep -q ok` exited 1\nline two"
        let back = try XCTUnwrap(readBack(reason))
        XCTAssertEqual(back.status, .blocked)
        XCTAssertEqual(back.blockedReason, "job failed: verify `python3 check.py / grep -q ok` exited 1 line two")
        XCTAssertTrue(back.unrecognisedFields.isEmpty)
    }

    func testALongReasonIsShortenedForTheLine() throws {
        let safe = try XCTUnwrap(BacklogItem.lineSafeReason(String(repeating: "x ", count: 400)))
        XCTAssertLessThanOrEqual(safe.count, BacklogItem.maxLineReasonLength)
        XCTAssertTrue(safe.hasSuffix("…"))
        XCTAssertEqual(try XCTUnwrap(readBack(String(repeating: "x ", count: 400))).status, .blocked)
    }

    func testABlankReasonIsNone() {
        XCTAssertNil(BacklogItem.lineSafeReason(" \n\t "))
    }
}
