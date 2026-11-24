import KiteloopTestSupport
import XCTest
@testable import KiteloopCore
@testable import KiteloopRoutines

/// The webhook deliveries kept for a routine's turn, the follow-ups an agent
/// sets, and what a rehearsal says.
final class RoutineInboxTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func url(_ name: String) throws -> URL {
        try makeTemporaryDirectory(prefix: "routine-inbox").appending(path: name)
    }

    private func delivery(_ routine: String = "deploys", hook: String = "ci", body: String = "{}",
                          at: Date? = nil, key: String? = nil) -> RoutineDelivery {
        RoutineDelivery(routine: routine, hook: hook, body: Data(body.utf8), receivedAt: at ?? now, key: key)
    }

    // MARK: - Deliveries

    func testADeliveryWaitsUntilItIsTakenAndIsThenGone() throws {
        let inbox = RoutineInbox(url: try url("inbox.json"))
        let first = delivery(body: "one"), second = delivery(body: "two"), other = delivery("brief")

        XCTAssertTrue(inbox.accept(first))
        XCTAssertTrue(inbox.accept(other))
        XCTAssertTrue(inbox.accept(second))

        XCTAssertTrue(inbox.hasPending(for: "deploys"))
        XCTAssertEqual(inbox.routinesWaiting, ["deploys", "brief"])
        XCTAssertEqual(inbox.take(for: "deploys"), [first, second], "oldest first, and only its own")
        XCTAssertFalse(inbox.hasPending(for: "deploys"))
        XCTAssertEqual(inbox.take(for: "deploys"), [])
        XCTAssertEqual(inbox.pending, [other])
    }

    func testWhatWaitsOutlivesARelaunchAndIsReadableByItsOwnerAlone() throws {
        let file = try url("inbox.json")
        let kept = delivery(body: "{\"ref\":\"main\"}", key: "d-1")
        RoutineInbox(url: file).accept(kept)

        let reopened = RoutineInbox(url: file)

        XCTAssertEqual(reopened.pending, [kept])
        XCTAssertFalse(reopened.accept(delivery(key: "d-1")), "what it has seen is remembered too")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testADeliveryItsSenderRepeatsIsTakenOnce() throws {
        let inbox = RoutineInbox(url: try url("inbox.json"))

        XCTAssertTrue(inbox.accept(delivery(key: "d-1")))
        XCTAssertFalse(inbox.accept(delivery(key: "d-1")))
        XCTAssertTrue(inbox.accept(delivery(key: "d-2")))
        XCTAssertTrue(inbox.accept(delivery(hook: "other", key: "d-1")), "a key is one hook's")
        XCTAssertTrue(inbox.accept(delivery()), "a delivery its sender did not name is always new")
        XCTAssertTrue(inbox.accept(delivery()))

        XCTAssertEqual(inbox.pending.count, 5)
        _ = inbox.take(for: "deploys")
        XCTAssertFalse(inbox.accept(delivery(key: "d-1")), "still a repeat once its turn has been and gone")
    }

    func testAKeyIsForgottenWhenTheLedgerWouldHaveForgottenItsRun() throws {
        let inbox = RoutineInbox(url: try url("inbox.json"))
        inbox.accept(delivery(key: "d-1"))
        _ = inbox.take(for: "deploys")

        let later = now.addingTimeInterval(RoutineStore.retentionAge + 60)

        XCTAssertTrue(inbox.accept(delivery(at: later, key: "d-1")))
    }

    // MARK: - Follow-ups

    func testAFollowUpCallSaysWhenAndWhat() throws {
        let asked = try RoutineFollowUp.request(#"{"in_minutes": 25, "note": "  Check staging stayed green.  "}"#).get()

        XCTAssertEqual(asked.minutes, 25)
        XCTAssertEqual(asked.note, "Check staging stayed green.")
    }

    func testEveryProblemWithAFollowUpCallIsNamedAtOnce() {
        let longest = RoutineFollowUp.longestWait
        func problems(_ input: String) -> [String] {
            guard case .failure(let refusal) = RoutineFollowUp.request(input) else { return [] }
            return refusal.problems
        }

        XCTAssertEqual(problems("not json"), ["\"note\" says what to look at, and is required",
                                              "\"in_minutes\" is a whole number from 1 to \(longest)"])
        XCTAssertEqual(problems(#"{"in_minutes": 0, "note": "x"}"#), ["\"in_minutes\" is a whole number from 1 to \(longest)"])
        XCTAssertEqual(problems(#"{"in_minutes": \#(longest + 1), "note": "x"}"#).count, 1)
        XCTAssertEqual(problems(#"{"in_minutes": 5, "note": "   "}"#), ["\"note\" says what to look at, and is required"])
        XCTAssertEqual(longest, 30 * 24 * 60, "as long as the ledger remembers the run that set it")
    }

    func testAFollowUpIsSentAsTheNoteAndWhenItWasSet() {
        let followUp = RoutineFollowUp(id: "f1", routine: "deploys", note: "Check staging stayed green.",
                                       setAt: Date(timeIntervalSince1970: 1_800_000_000),
                                       due: Date(timeIntervalSince1970: 1_800_001_500))

        XCTAssertEqual(followUp.prompt, """
        A follow-up you set at 2027-01-15T08:00:00Z is due. You asked to be reminded of:

        Check staging stayed green.
        """)
        XCTAssertEqual(followUp.json as NSDictionary, [
            "id": "f1", "routine": "deploys", "note": "Check staging stayed green.",
            "setAt": "2027-01-15T08:00:00Z", "due": "2027-01-15T08:25:00Z"] as NSDictionary)
    }

    func testFollowUpsOutliveARelaunch() throws {
        let store = RoutineFollowUpStore(url: try url("follow-ups.json"))
        let followUp = RoutineFollowUp(routine: "deploys", note: "Look again.", setAt: now, due: now.addingTimeInterval(600))
        XCTAssertEqual(store.load(), [])

        store.save([followUp])

        XCTAssertEqual(RoutineFollowUpStore(url: store.url).load(), [followUp])
    }

    // MARK: - A rehearsal

    func testARehearsalSaysWhetherItWouldSendAndWhyNot() {
        let sends = RoutineRehearsal(wouldSend: true, armed: true, check: "gh pr list", checkOutput: "#42", text: "Go.")
        let busy = RoutineRehearsal(wouldSend: true, armed: true, agentBusy: true)
        let unarmed = RoutineRehearsal(wouldSend: true, armed: false)
        let stopped = RoutineRehearsal(wouldSend: false, why: "its check found nothing", armed: true)

        XCTAssertEqual(sends.verdict, "Would send")
        XCTAssertEqual(busy.verdict, "Would send, behind the turn its agent is in")
        XCTAssertEqual(unarmed.verdict, "Would send, once it is armed")
        XCTAssertEqual(stopped.verdict, "Would not send: its check found nothing")
        XCTAssertEqual(RoutineRehearsal(wouldSend: false, armed: true).verdict, "Would not send: no reason given")
        XCTAssertEqual(sends.json as NSDictionary, [
            "wouldSend": true, "armed": true, "agentBusy": false, "verdict": "Would send",
            "check": "gh pr list", "checkOutput": "#42", "text": "Go."] as NSDictionary)
        XCTAssertEqual(stopped.json as NSDictionary, [
            "wouldSend": false, "armed": true, "agentBusy": false,
            "verdict": "Would not send: its check found nothing", "why": "its check found nothing"] as NSDictionary)
    }
}
