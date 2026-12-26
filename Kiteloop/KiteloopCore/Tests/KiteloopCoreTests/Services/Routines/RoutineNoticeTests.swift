import XCTest
@testable import KiteloopCore
@testable import KiteloopRoutines

/// What the person is told of a routine's firing: the alert's title and body,
/// what rides beside it for the phone, and how the push's fate is written.
final class RoutineNoticeTests: XCTestCase {

    private func notice(_ kind: RoutineNotice.Kind, text: String, within: Int? = nil) -> RoutineNotice {
        let routine = Routine(id: "cue", name: "Class cue", project: "vault", agent: "Chief", prompt: "p",
                              trigger: .init(at: "07:00", within: within))
        return RoutineNotice(kind: kind, routine: routine, run: "run-1", project: "vault", text: text)
    }

    func testAReplyIsTitledWithTheRoutinesNameAndEverythingElseSaysWhatBecameOfIt() {
        XCTAssertEqual(notice(.reply, text: "x").title, "Class cue")
        XCTAssertEqual([.failed, .skipped, .refused, .queued].map { notice($0, text: "x").title },
                       ["Class cue — failed", "Class cue — skipped", "Class cue — refused", "Class cue — queued"])
    }

    func testTheBodyIsTheFirstLineCutToWhatALockScreenShows() {
        XCTAssertEqual(notice(.reply, text: "First.\nSecond.").body, "First.")
        XCTAssertEqual(notice(.reply, text: String(repeating: "a", count: 400)).body.count, RoutineNotice.bodyLength)
        XCTAssertEqual(notice(.reply, text: "").body, "")
    }

    func testANoticeWithNoAgentNamesNoneAndOneLivesAsLongAsItsRoutinesLimit() {
        XCTAssertEqual(notice(.skipped, text: "late").info,
                       ["kind": "routine", "project": "vault", "routine": "cue", "run": "run-1", "outcome": "skipped"])
        XCTAssertNil(notice(.reply, text: "x").keepFor)
        XCTAssertEqual(notice(.reply, text: "x", within: 20).keepFor, 1200)
    }

    func testWhatBecameOfAPushIsSaidInWords() {
        XCTAssertEqual(RoutineNotice.told(delivered: 2, registered: 2, problem: nil), "sent to 2 phone(s)")
        XCTAssertEqual(RoutineNotice.told(delivered: 1, registered: 2, problem: nil), "sent to 1 of 2 phones")
        XCTAssertEqual(RoutineNotice.told(delivered: 0, registered: 0, problem: nil),
                       "not sent — no phone is paired for notifications")
        XCTAssertEqual(RoutineNotice.told(delivered: 0, registered: 1, problem: "no key"), "not sent — no key")
    }

    func testAFailureCarriesTheFirstLineOfWhatTheChatShowed() {
        XCTAssertEqual(RoutineNotice.failure(nil), "the turn ended with nothing said")
        XCTAssertEqual(RoutineNotice.failure("  "), "the turn ended with nothing said")
        XCTAssertEqual(RoutineNotice.failure("Not logged in\nRun /login"),
                       "the turn ended with nothing said: Not logged in")
    }
}
