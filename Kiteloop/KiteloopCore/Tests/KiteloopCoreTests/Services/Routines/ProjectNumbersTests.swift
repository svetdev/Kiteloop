import XCTest
import KiteloopTestSupport
@testable import KiteloopRoutines

/// A project's numbers: readings kept a line each, read back as where each
/// number stands, and a crossing of its goal or floor said once.
final class ProjectNumbersTests: XCTestCase {

    private var root: URL!
    private var store: NumberStore!
    /// Friday 1 January 2027, 20:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_798_833_600)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    override func setUpWithError() throws {
        root = try makeTemporaryDirectory(prefix: "numbers")
        store = NumberStore(projectRoot: root)
    }

    private func record(_ name: String, _ value: Double, daysAgo: Double) throws {
        try store.record(NumberReading(name: name, value: value, at: now.addingTimeInterval(-daysAgo * 86_400)))
    }

    func testANumberStandsAtItsNewestReadingAndMovesAgainstTheOneAWeekBefore() throws {
        try record("stars", 30, daysAgo: 9)
        try record("stars", 34, daysAgo: 8)
        try record("stars", 38, daysAgo: 2.1)
        try record("stars", 39, daysAgo: 2)
        try record("visits", 120.5, daysAgo: 0)
        try record("stars", 41, daysAgo: 0)

        let numbers = store.numbers(now: now, calendar: calendar)
        XCTAssertEqual(numbers.map(\.name), ["stars", "visits"])
        XCTAssertEqual(numbers[0].value, 41)
        XCTAssertEqual(numbers[0].change, 7, "against the reading of eight days ago, the last one a week old")
        XCTAssertEqual(numbers[0].changeWords, "+7 this week")
        XCTAssertEqual(numbers[0].points.map(\.value), [30, 34, 39, 41], "a day's last reading stands for the day")
        XCTAssertNil(numbers[1].change, "one reading has nothing to move against")
        XCTAssertEqual(ProjectNumber.words(numbers[1].value), "120.5")
        XCTAssertEqual(ProjectNumber.words(41), "41")
    }

    func testAWeekWithNoOlderReadingMovesAgainstTheFirstOne() throws {
        try record("stars", 40, daysAgo: 3)
        try record("stars", 38, daysAgo: 0)
        XCTAssertEqual(store.numbers(now: now, calendar: calendar)[0].changeWords, "−2 this week")
    }

    func testALineAScriptWroteIsReadAndOneThatIsNotAReadingCountsForNothing() throws {
        try FileManager.default.createDirectory(at: root.appending(path: ".kiteloop"), withIntermediateDirectories: true)
        try """
        {"name":"stars","value":41,"at":"2027-01-01T19:00:00Z"}
        not a reading
        {"name":"stars","value":"many","at":"2027-01-01T19:30:00Z"}

        """.write(to: store.readingsURL, atomically: true, encoding: .utf8)
        try record("stars", 42, daysAgo: 0)

        XCTAssertEqual(store.readings().map(\.value), [41, 42])
        let text = try String(contentsOf: store.readingsURL, encoding: .utf8)
        XCTAssertTrue(text.contains("not a reading"), "a line it cannot read is left where it is")
    }

    func testACrossingIsSaidOnceAndAgainOnlyAfterTheNumberCameBack() throws {
        try store.save(["stars": NumberDefinition(label: "GitHub stars", goal: 50, floor: 10)])
        try record("stars", 49, daysAgo: 3)
        XCTAssertEqual(try store.crossings(now: now, calendar: calendar), [])

        try record("stars", 50, daysAgo: 2)
        XCTAssertEqual(try store.crossings(now: now, calendar: calendar), ["GitHub stars reached 50: now 50"])
        try record("stars", 55, daysAgo: 1.5)
        XCTAssertEqual(try store.crossings(now: now, calendar: calendar), [], "still over it: nothing new to say")

        try record("stars", 45, daysAgo: 1)
        XCTAssertEqual(try store.crossings(now: now, calendar: calendar), [])
        try record("stars", 51, daysAgo: 0.5)
        XCTAssertEqual(try store.crossings(now: now, calendar: calendar).count, 1, "it came back under and went over again")

        try record("stars", 9, daysAgo: 0)
        XCTAssertEqual(try store.crossings(now: now, calendar: calendar), ["GitHub stars fell below 10: now 9"])
        XCTAssertEqual(store.definitions()["stars"]?.told, .floor)
    }

    func testRemovingANumberTakesItsReadingsAndItsDefinitionAndLeavesTheOthers() throws {
        try store.save(["stars": NumberDefinition(goal: 50)])
        try record("stars", 41, daysAgo: 1)
        try record("visits", 300, daysAgo: 0)

        XCTAssertTrue(try store.remove("stars"))
        XCTAssertFalse(try store.remove("stars"))
        XCTAssertEqual(store.readings().map(\.name), ["visits"])
        XCTAssertNil(store.definitions()["stars"])
        XCTAssertTrue(NumberStore.isValidName("site_visits-2"))
        XCTAssertFalse(NumberStore.isValidName("site visits"))
    }
}
