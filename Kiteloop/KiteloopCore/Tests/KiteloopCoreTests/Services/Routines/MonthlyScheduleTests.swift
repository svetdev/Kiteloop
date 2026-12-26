import XCTest
import KiteloopTestSupport
@testable import KiteloopCore

/// A routine by the day of the month: the 1st, the 15th, the last day.
final class MonthlyScheduleTests: XCTestCase {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ text: String) -> Date {
        let format = ISO8601DateFormatter()
        return format.date(from: text + ":00Z")!
    }

    private func schedule(_ monthly: [String], at: String = "18:00") throws -> RoutineSchedule {
        try RoutineSchedule.parse(Routine.Trigger(at: at, monthly: monthly)).get()
    }

    func testTheLastDayFollowsTheMonthsLengthAndTheLeapYear() throws {
        let last = try schedule(["last"])

        XCTAssertEqual(last.nextOccurrence(after: date("2027-01-31T18:00"), calendar: calendar), date("2027-02-28T18:00"))
        XCTAssertEqual(last.nextOccurrence(after: date("2028-02-01T00:00"), calendar: calendar), date("2028-02-29T18:00"))
        XCTAssertEqual(last.nextOccurrence(after: date("2026-12-24T09:00"), calendar: calendar), date("2026-12-31T18:00"))
        XCTAssertEqual(last.latestOccurrence(atOrBefore: date("2026-12-24T09:00"), calendar: calendar), date("2026-11-30T18:00"))
    }

    func testADayAMonthLacksIsSkippedToTheNextMonthThatHasIt() throws {
        let thirtyFirst = try schedule(["31"])

        XCTAssertEqual(thirtyFirst.nextOccurrence(after: date("2027-01-31T18:00"), calendar: calendar),
                       date("2027-03-31T18:00"), "February has no 31st")
        XCTAssertEqual(thirtyFirst.latestOccurrence(atOrBefore: date("2027-03-30T00:00"), calendar: calendar),
                       date("2027-01-31T18:00"))
    }

    func testSeveralDaysOfTheMonthEachFall() throws {
        let twice = try schedule(["1", "15"], at: "09:00")

        XCTAssertEqual(twice.nextOccurrence(after: date("2027-01-01T09:00"), calendar: calendar), date("2027-01-15T09:00"))
        XCTAssertEqual(twice.nextOccurrence(after: date("2027-01-15T09:00"), calendar: calendar), date("2027-02-01T09:00"))
        XCTAssertEqual(twice.words, "Monthly on the 1st and the 15th at 09:00")
        XCTAssertEqual(try schedule(["last", "2", "23"]).words, "Monthly on the 2nd, the 23rd and the last day at 18:00")
    }

    func testAMonthlyOccurrenceMissedWhileTheMacSleptIsStillOwedAndADatedChangeStillMovesADay() throws {
        let last = try schedule(["last"])
        let moved = try RoutineSchedule.parse(
            Routine.Trigger(at: "18:00", dates: ["2026-12-31": "off", "2026-12-30": "10:00"], monthly: ["last"])).get()

        XCTAssertEqual(last.owed(at: date("2027-01-02T08:00"), handledThrough: date("2026-11-30T18:00"), calendar: calendar),
                       date("2026-12-31T18:00"))
        XCTAssertNil(last.owed(at: date("2027-01-02T08:00"), handledThrough: date("2026-12-31T18:00"), calendar: calendar))
        XCTAssertEqual(moved.nextOccurrence(after: date("2026-12-24T00:00"), calendar: calendar), date("2026-12-30T10:00"))
        XCTAssertEqual(moved.nextOccurrence(after: date("2026-12-30T10:00"), calendar: calendar), date("2027-01-31T18:00"))
    }

    func testMonthlyGoesBesideATimeInPlaceOfWeekdaysAndNamesRealDays() {
        func problems(_ trigger: Routine.Trigger) -> [String] {
            if case .failure(let refusal) = RoutineSchedule.parse(trigger) { return refusal.problems }
            return []
        }

        XCTAssertEqual(problems(Routine.Trigger(at: "09:00", monthly: ["32"])),
                       ["\"monthly\" takes one or more days of the month: 1 to 31, or \"last\""])
        XCTAssertEqual(problems(Routine.Trigger(at: "09:00", monthly: [])).count, 1)
        XCTAssertEqual(problems(Routine.Trigger(at: "09:00", days: ["mon"], monthly: ["1"])),
                       ["\"monthly\" goes beside \"at\", in place of \"days\""])
        XCTAssertTrue(problems(Routine.Trigger(every: 30, monthly: ["1"])).contains("\"monthly\" goes beside \"at\", in place of \"days\""))
        XCTAssertEqual(problems(Routine.Trigger(at: "09:00", monthly: ["Last", "1"])), [])
    }

    func testARoutineOnFileKeepsItsMonthDaysAndTheEditorWritesThemBack() throws {
        let store = RoutineStore(directory: try makeTemporaryDirectory(prefix: "monthly").appending(path: "home"))
        let saved = try Routine.parse(["name": "Month close", "project": "vault", "agent": "Claude", "prompt": "p",
                                       "trigger": ["at": "18:00", "monthly": ["last", 1]]], id: "close", existing: nil).get()
        try store.save([saved])

        XCTAssertEqual(saved.trigger.monthly, ["last", "1"])
        XCTAssertEqual(store.routines().first?.trigger.monthly, ["last", "1"])
        XCTAssertEqual(saved.trigger.words, "Monthly on the 1st and the last day at 18:00")

        var draft = RoutineDraft(routine: saved)
        XCTAssertEqual(draft.monthDays, "last, 1")
        XCTAssertEqual(draft.trigger.monthly, ["last", "1"])
        XCTAssertNil(draft.trigger.days)
        draft.monthDays = ""
        XCTAssertNil(draft.trigger.monthly, "an empty field goes back to a pattern by the week")
        draft.monthDays = "40"
        XCTAssertFalse(draft.triggerProblems.isEmpty)
    }
}
