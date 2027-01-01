import XCTest
import KiteloopTestSupport
@testable import KiteloopCore
@testable import KiteloopRoutines
@testable import KiteloopSettings

/// A notice: how hard it tries to be seen, when an alarm is sent again, what
/// the log keeps of it, and the things a routine is told apart by.
final class NoticeTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func alarm(remind: Notice.Remind? = .init(every: 2, times: 3)) -> Notice {
        Notice(id: "n1", at: start, title: "Water on the floor", text: "Basement sensor.\nSince 03:10.",
               source: "house", urgency: .alarm, remind: remind)
    }

    private func sent(_ notice: Notice, times: Int, last: Date) -> Notice {
        var out = notice
        out.sent = times
        out.lastSentAt = last
        return out
    }

    // MARK: - Reminders

    func testAnAlarmIsSentAgainEverySoManyMinutesUntilItsRemindersRunOut() {
        XCTAssertNil(alarm().reminderDue, "nothing is owed before the first push")
        XCTAssertEqual(sent(alarm(), times: 1, last: start).reminderDue, start.addingTimeInterval(120))
        XCTAssertEqual(sent(alarm(), times: 3, last: start).reminderDue, start.addingTimeInterval(120))
        XCTAssertNil(sent(alarm(), times: 4, last: start).reminderDue, "the first push and three reminders are all there are")
    }

    func testAnAcknowledgedAlarmAndOneWithNoRemindersAreNotSentAgain() {
        var seen = sent(alarm(), times: 1, last: start)
        seen.acknowledgedAt = start.addingTimeInterval(30)

        XCTAssertNil(seen.reminderDue)
        XCTAssertFalse(seen.awaitsAcknowledgement)
        XCTAssertNil(sent(alarm(remind: nil), times: 1, last: start).reminderDue)
        XCTAssertTrue(sent(alarm(remind: nil), times: 1, last: start).awaitsAcknowledgement)
    }

    func testOnlyAnAlarmWaitsToBeAcknowledged() {
        let plain = Notice(at: start, title: "Done", text: "", source: "build")
        let pressing = Notice(at: start, title: "Done", text: "", source: "build", urgency: .timeSensitive)

        XCTAssertFalse(plain.awaitsAcknowledgement)
        XCTAssertFalse(pressing.awaitsAcknowledgement)
        XCTAssertFalse(Notice.Urgency.normal.breaksThrough)
        XCTAssertTrue(Notice.Urgency.timeSensitive.breaksThrough)
        XCTAssertTrue(Notice.Urgency.alarm.breaksThrough)
    }

    // MARK: - What a push says

    func testAReminderSaysWhichItIsAndTheBodyIsTheFirstLine() {
        XCTAssertEqual(alarm().pushTitle, "Water on the floor")
        XCTAssertEqual(sent(alarm(), times: 2, last: start).pushTitle, "Water on the floor — reminder 2")
        XCTAssertEqual(alarm().body, "Basement sensor.")
    }

    func testWhatRidesBesideThePushNamesTheNoticeAndWhereItLeads() {
        XCTAssertEqual(alarm().info, ["notice": "n1", "urgency": "alarm", "kind": "notice"])
        let routine = Notice(id: "n2", at: start, title: "Cue", text: "x", source: "routine", project: "vault",
                             agent: "a1", routine: "cue", run: "r1", url: "https://example.com/pr/1")
        XCTAssertEqual(routine.info, ["notice": "n2", "urgency": "normal", "kind": "routine", "project": "vault",
                                      "agent": "a1", "routine": "cue", "run": "r1", "url": "https://example.com/pr/1"])
    }

    func testTheAPIAnswerSaysWhetherItWaitsAndWhenItIsNextSent() {
        let json = sent(alarm(), times: 1, last: start).json

        XCTAssertEqual(json["awaitsAcknowledgement"] as? Bool, true)
        XCTAssertEqual(json["sent"] as? Int, 1)
        XCTAssertEqual(json["urgency"] as? String, "alarm")
        XCTAssertNotNil(json["nextReminder"])
        XCTAssertEqual((json["remind"] as? [String: Any])?["every"] as? Int, 2)
        XCTAssertNil(json["acknowledgedAt"])
        XCTAssertNil(alarm().json["nextReminder"])
    }

    // MARK: - What is refused

    func testANoticeNeedsATitleAndRemindersNeedAnAlarmAndRealNumbers() {
        XCTAssertEqual(Notice(at: start, title: " ", text: "x", source: "s").problems, ["\"title\" is required"])
        XCTAssertEqual(Notice(at: start, title: "t", text: "", source: "s", remind: .init(every: 1, times: 1)).problems,
                       ["\"remind\" goes with \"urgency\": \"alarm\""])
        XCTAssertEqual(alarm(remind: .init(every: 0, times: 0)).problems.count, 2)
        XCTAssertEqual(alarm().problems, [])
    }

    func testRemindersAreReadFromABodyAndAbsentOnesAreNone() {
        XCTAssertEqual(Notice.Remind.parse(["every": 5, "times": 2]), Notice.Remind(every: 5, times: 2))
        XCTAssertEqual(Notice.Remind.parse(["every": 5])?.problems.count, 1)
        XCTAssertNil(Notice.Remind.parse(nil))
        XCTAssertNil(Notice.Remind.parse("often"))
    }

    // MARK: - The log

    func testTheLogKeepsEachNoticeAsItsLastLineLeftIt() throws {
        let log = NoticeLog(url: try makeTemporaryDirectory().appending(path: "notices.jsonl"))
        var first = alarm()
        log.append(first)
        log.append(Notice(id: "n2", at: start.addingTimeInterval(1), title: "Second", text: "", source: "s"))
        first.acknowledgedAt = start.addingTimeInterval(60)
        log.append(first)

        let all = log.all(now: start.addingTimeInterval(120))

        XCTAssertEqual(all.map(\.id), ["n1", "n2"], "in the order they were raised")
        XCTAssertEqual(all.first?.acknowledgedAt, start.addingTimeInterval(60))
        XCTAssertEqual(log.notice("n2", now: start)?.title, "Second")
        XCTAssertNil(log.notice("nope", now: start))
    }

    func testANoticeOlderThanTheLedgerKeepsIsNotReadBack() throws {
        let log = NoticeLog(url: try makeTemporaryDirectory().appending(path: "notices.jsonl"))
        log.append(alarm())

        XCTAssertEqual(log.all(now: start.addingTimeInterval(RoutineStore.retentionAge + 1)), [])
        XCTAssertEqual(NoticeLog(url: URL(fileURLWithPath: "/nonexistent/notices.jsonl")).all(now: start), [])
    }

    // MARK: - Told apart

    func testACheckThatPrintsTheSameIsUnchangedSinceTheLastStartedTurn() {
        var started = RoutineRun(routine: "prs", scheduledFor: nil, at: start, outcome: .started)
        started.checked = Notice.digest("a#1 Fix [APPROVED] abc1234")
        let skipped = RoutineRun(routine: "prs", scheduledFor: nil, at: start, outcome: .skipped)

        XCTAssertEqual(RoutineNotice.change("a#1 Fix [APPROVED] abc1234", since: [started, skipped]), .same)
        XCTAssertEqual(RoutineNotice.change("a#1 Fix [APPROVED] def5678", since: [started, skipped]), .new)
        XCTAssertEqual(RoutineNotice.change("anything", since: [skipped]), .new, "nothing was ever sent")
        XCTAssertNotEqual(Notice.digest("a"), Notice.digest("b"))
    }

    func testACheckThatOnlyLostLinesHasNothingNew() {
        var told = RoutineRun(routine: "robot", scheduledFor: nil, at: start, outcome: .started)
        told.checked = Notice.digest("Empty the tank\nThe dock is not drying")
        told.checkedLines = RoutineNotice.lines(of: "Empty the tank\nThe dock is not drying")

        XCTAssertEqual(RoutineNotice.change("Empty the tank", since: [told]), .nothingNew)
        XCTAssertEqual(RoutineNotice.change("  Empty the tank \n\n", since: [told]), .nothingNew,
                       "a line is compared without the space around it")
        XCTAssertEqual(RoutineNotice.change("Empty the tank\nThe filter is full", since: [told]), .new)
    }

    func testARunFromBeforeLinesWereKeptIsComparedAsAWhole() {
        var old = RoutineRun(routine: "robot", scheduledFor: nil, at: start, outcome: .started)
        old.checked = Notice.digest("Empty the tank\nThe dock is not drying")

        XCTAssertEqual(RoutineNotice.change("Empty the tank", since: [old]), .new)
    }

    func testARoutinesNoticeCarriesItsUrgencyAndRemindersIntoTheLog() {
        let routine = Routine(id: "leak", name: "Leak", project: "house", agent: "Watch", prompt: "p",
                              trigger: .init(every: 5), urgency: .alarm, remind: .init(every: 1, times: 2))
        let notice = RoutineNotice(kind: .reply, routine: routine, run: "r1", project: "house", agent: "a1", text: "Wet.")
            .notice(at: start)

        XCTAssertEqual(notice.urgency, .alarm)
        XCTAssertEqual(notice.remind, Notice.Remind(every: 1, times: 2))
        XCTAssertEqual([notice.source, notice.routine, notice.run, notice.title], ["routine", "leak", "r1", "Leak"])
    }

    // MARK: - Staying awake

    func testTheMacIsHeldAwakeAsTheChoiceSays() {
        XCTAssertFalse(KeepAwake.never.holds(armedRoutines: true))
        XCTAssertTrue(KeepAwake.routines.holds(armedRoutines: true))
        XCTAssertFalse(KeepAwake.routines.holds(armedRoutines: false))
        XCTAssertTrue(KeepAwake.always.holds(armedRoutines: false))
        XCTAssertEqual(KeepAwake.allCases.map(\.label), ["Never", "While a routine is armed", "Always"])
    }
}
