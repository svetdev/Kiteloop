import XCTest
import KiteloopTestSupport
@testable import KiteloopCore

/// The person's own to-dos: where one stands on a given day, how a caller
/// makes one, and the checklist file a project keeps them in.
final class TodoTests: XCTestCase {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func todo(_ title: String = "Order paint", due: String? = nil, repeats: Todo.Repeat? = nil,
                      added: String = "2026-12-20", done: String? = nil) -> Todo {
        Todo(id: "t", title: title, due: due, repeat: repeats, added: added, done: done)
    }

    // MARK: - Where one stands

    func testAOneOffIsOpenUntilDoneAndDueOnItsDayOrAtOnceWithNone() {
        let dated = todo(due: "2026-12-28")
        let undated = todo()

        XCTAssertEqual(dated.openSince(today: "2026-12-24", calendar: calendar), "2026-12-28")
        XCTAssertTrue(dated.isOpen(today: "2026-12-24", calendar: calendar))
        XCTAssertFalse(dated.isDue(today: "2026-12-24", calendar: calendar))
        XCTAssertTrue(dated.isDue(today: "2026-12-28", calendar: calendar))
        XCTAssertTrue(undated.isDue(today: "2026-12-24", calendar: calendar), "with no date it is due from the day it was added")
        XCTAssertFalse(todo(done: "2026-12-22").isOpen(today: "2026-12-24", calendar: calendar))
        XCTAssertEqual(dated.detail(today: "2026-12-24", calendar: calendar), "due 2026-12-28")
        XCTAssertEqual(dated.detail(today: "2026-12-28", calendar: calendar), "due today")
        XCTAssertEqual(dated.detail(today: "2026-12-30", calendar: calendar), "overdue since 2026-12-28")
        XCTAssertEqual(undated.detail(today: "2026-12-24", calendar: calendar), "")
    }

    func testARepeatingOneComesBackEachTimeItsDayFallsAndStaysUntilDone() {
        let close = todo("Review the summary", repeats: .monthly(["last"]), added: "2026-11-15")

        XCTAssertEqual(close.openSince(today: "2026-11-29", calendar: calendar), nil, "its day has not come since it was added")
        XCTAssertEqual(close.openSince(today: "2026-11-30", calendar: calendar), "2026-11-30")
        XCTAssertEqual(close.openSince(today: "2026-12-10", calendar: calendar), "2026-11-30", "undone, it stays")
        XCTAssertEqual(close.detail(today: "2026-12-10", calendar: calendar),
                       "overdue since 2026-11-30 · monthly on the last day")

        var done = close
        done.done = "2026-12-02"
        XCTAssertNil(done.openSince(today: "2026-12-10", calendar: calendar))
        XCTAssertEqual(done.openSince(today: "2026-12-31", calendar: calendar), "2026-12-31", "and it is back at the month's end")
    }

    func testRepeatsAreWrittenAndReadOneWay() {
        for text in ["daily", "weekly:mon,thu", "monthly:1,last"] {
            XCTAssertEqual(Todo.Repeat.parse(text)?.text, text)
        }
        XCTAssertNil(Todo.Repeat.parse("yearly"))
        XCTAssertNil(Todo.Repeat.parse("weekly"))
        XCTAssertEqual(Todo.Repeat.weekly(["mon", "thu"]).words, "every Mon, Thu")
        XCTAssertEqual(Todo.Repeat.daily.words, "every day")
        XCTAssertEqual(todo(repeats: .weekly(["thu"]), added: "2026-12-01").openSince(today: "2026-12-25", calendar: calendar),
                       "2026-12-24")
    }

    // MARK: - Making one

    func testACallersToDoIsMadeWithAnIdFromItsTitleOrRefusedWithWhy() throws {
        let made = try Todo.make(from: ["title": " Order paint! ", "note": "white\n2 gallons", "due": "2026-12-28", "nag": "urgent"],
                                 taken: ["order-paint"], addedBy: "Coach", today: "2026-12-24").get()

        XCTAssertEqual(made, Todo(id: "order-paint-2", title: "Order paint!", note: "white 2 gallons", due: "2026-12-28",
                                  nag: .urgent, addedBy: "Coach", added: "2026-12-24"))
        XCTAssertEqual(Todo.id(forTitle: "¿¡", taken: []), "todo")

        func problems(_ body: [String: Any]) -> [String] {
            if case .failure(let refusal) = Todo.make(from: body, taken: [], addedBy: nil, today: "2026-12-24") {
                return refusal.problems
            }
            return []
        }
        XCTAssertEqual(problems([:]), ["\"title\" is what there is to do"])
        XCTAssertEqual(problems(["title": "a | b"]), ["\"title\" is one line, with no \" | \" in it"])
        XCTAssertEqual(problems(["title": "a", "due": "tomorrow"]), ["\"due\" is a date as yyyy-MM-dd"])
        XCTAssertEqual(problems(["title": "a", "nag": "loud"]), ["\"nag\" is one of quiet, daily, urgent"])
        XCTAssertEqual(problems(["title": "a", "repeat": "monthly:40"]), ["\"repeat\" is daily, weekly:mon,thu or monthly:1,last"])
        XCTAssertEqual(problems(["title": "a", "repeat": "daily", "due": "2026-12-28"]),
                       ["a to-do takes \"due\" or \"repeat\", not both"])
        XCTAssertEqual(problems(["title": "a", "repeat": "monthly:last"]), [])
    }

    func testAToDoSaysWhereItStandsInItsJSON() {
        let json = todo(due: "2026-12-20").json(today: "2026-12-24", calendar: calendar)

        XCTAssertEqual(json["open"] as? Bool, true)
        XCTAssertEqual(json["due"] as? Bool, true)
        XCTAssertEqual(json["dueOn"] as? String, "2026-12-20")
        XCTAssertEqual(json["openSince"] as? String, "2026-12-20")
        XCTAssertNil(json["doneOn"])
        XCTAssertEqual(todo(done: "2026-12-21").json(today: "2026-12-24", calendar: calendar)["open"] as? Bool, false)
    }

    // MARK: - The file

    func testTheFileIsAChecklistAPersonCanReadAndWhatItCannotReadIsKept() throws {
        let root = try makeTemporaryDirectory(prefix: "todos")
        let store = TodoStore(projectRoot: root)
        XCTAssertEqual(store.all(), [])

        try store.add(Todo(id: "order-paint", title: "Order paint", note: "exterior white", due: "2026-12-28", nag: .urgent,
                           addedBy: "Coach", added: "2026-12-24"))
        try store.add(Todo(id: "summary", title: "Review the summary", repeat: .monthly(["last"]), added: "2026-12-24"))

        XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), """
        # To do

        - [ ] Order paint | id:order-paint | due:2026-12-28 | nag:urgent | by:Coach | added:2026-12-24
          exterior white
        - [ ] Review the summary | id:summary | repeat:monthly:last | added:2026-12-24

        """)
        XCTAssertEqual(store.all().map(\.id), ["order-paint", "summary"])
        XCTAssertEqual(store.all().first?.note, "exterior white")
    }

    func testDoneReopenAndRemoveRewriteOnlyTheirLine() throws {
        let store = TodoStore(projectRoot: try makeTemporaryDirectory(prefix: "todos"))
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        # House

        Notes I keep here.
        - [ ] Call the plumber
        - [x] Fix the gate
        - [ ] Review the summary | id:summary | repeat:monthly:last | added:2026-11-01
        """.write(to: store.url, atomically: true, encoding: .utf8)

        XCTAssertEqual(store.all().map(\.id), ["call-the-plumber", "fix-the-gate", "summary"], "a line typed by hand gets an id")
        XCTAssertNotNil(store.all()[1].done, "a ticked box is done")
        XCTAssertTrue(store.all()[0].isDue(today: "2026-12-24", calendar: calendar))

        XCTAssertEqual(try store.setDone("call-the-plumber", on: "2026-12-24")?.done, "2026-12-24")
        XCTAssertEqual(try store.setDone("summary", on: "2026-12-24")?.done, "2026-12-24")
        XCTAssertNil(try store.setDone("nope", on: "2026-12-24"))
        XCTAssertTrue(try store.remove("fix-the-gate"))
        XCTAssertFalse(try store.remove("fix-the-gate"))

        XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), """
        # House

        Notes I keep here.
        - [x] Call the plumber | id:call-the-plumber | done:2026-12-24
        - [ ] Review the summary | id:summary | repeat:monthly:last | added:2026-11-01 | done:2026-12-24

        """)
        XCTAssertNil(try store.setDone("call-the-plumber", on: nil)?.done)
        XCTAssertTrue(store.all()[0].isOpen(today: "2026-12-24", calendar: calendar))
    }

    // MARK: - The morning's push

    func testTheMorningNamesWhatIsDueLongestWaitingFirstAndLeavesOutTheQuiet() throws {
        let todos = [
            Todo(id: "a", title: "Order paint", due: "2026-12-20", added: "2026-12-01"),
            Todo(id: "b", title: "Call the plumber", added: "2026-12-22"),
            Todo(id: "c", title: "Quiet", nag: .quiet, added: "2026-12-01"),
            Todo(id: "d", title: "Later", due: "2027-01-15", added: "2026-12-01"),
            Todo(id: "e", title: "Done", added: "2026-12-01", done: "2026-12-02")
        ]
        let at = Date(timeIntervalSince1970: 1_798_138_800)

        let notice = try XCTUnwrap(Todo.morningNotice(project: "house", todos: todos, today: "2026-12-24",
                                                      calendar: calendar, at: at))

        XCTAssertEqual(notice.title, "2 to do in house")
        XCTAssertEqual(notice.text, "• Order paint — overdue since 2026-12-20\n• Call the plumber")
        XCTAssertEqual([notice.source, notice.project], ["todo", "house"])
        XCTAssertEqual(notice.urgency, .normal)
        XCTAssertFalse(notice.awaitsAcknowledgement)
        XCTAssertNil(Todo.morningNotice(project: "house", todos: [todos[2], todos[3], todos[4]], today: "2026-12-24",
                                        calendar: calendar, at: at))
        let urgent = todos + [Todo(id: "f", title: "Pay the roofer", nag: .urgent, added: "2026-12-23")]
        XCTAssertEqual(Todo.morningNotice(project: "house", todos: urgent, today: "2026-12-24", calendar: calendar,
                                          at: at)?.urgency, .timeSensitive)
    }

    func testTheMorningIsOwedOnceItsTimeHasComeAndNothingWentOutSince() throws {
        let morning = try RoutineSchedule.parse(Routine.Trigger(at: "08:00")).get()
        func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: "2026-12-24T\(text):00Z")! }
        func sent(_ time: String, project: String = "house", source: String = Todo.noticeSource) -> Notice {
            Notice(at: at(time), title: "t", text: "", source: source, project: project)
        }
        func owed(_ time: String, _ notices: [Notice]) -> Bool {
            Todo.morningOwed(project: "house", schedule: morning, notices: notices, now: at(time), calendar: calendar)
        }

        XCTAssertFalse(owed("07:59", []), "its time has not come today")
        XCTAssertTrue(owed("08:00", []))
        XCTAssertTrue(owed("14:00", []), "a Mac asleep at eight still owes it")
        XCTAssertFalse(owed("14:00", [sent("08:00")]))
        XCTAssertTrue(owed("14:00", [sent("08:00", project: "vault"), sent("09:00", source: "routine")]),
                      "another project's push, or a routine's, is not this one")
        let yesterday = Notice(at: at("08:00").addingTimeInterval(-86_400), title: "t", text: "", source: Todo.noticeSource,
                               project: "house")
        XCTAssertTrue(owed("08:00", [yesterday]))
    }
}
