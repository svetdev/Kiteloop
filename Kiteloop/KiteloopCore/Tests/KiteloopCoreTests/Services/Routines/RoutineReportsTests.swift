import XCTest
@testable import KiteloopCore
@testable import KiteloopRoutines

/// What a routine is told it already reported, how it says it has nothing to
/// report, and what the daily digest carries and when. 2026-11-16 is a Monday.
final class RoutineReportsTests: XCTestCase {

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private func run(_ routine: String = "poll", at: Date, reply: String? = "CI is failing on the release branch",
                     outcome: RoutineRun.Outcome = .started, quiet: Bool? = nil, held: Bool? = nil,
                     digestedAt: Date? = nil) -> RoutineRun {
        var run = RoutineRun(routine: routine, scheduledFor: at, at: at, outcome: outcome,
                             finishedAt: outcome == .started ? at : nil, reply: reply)
        run.quiet = quiet
        run.held = held
        run.digestedAt = digestedAt
        return run
    }

    // MARK: - What it already reported

    func testARoutineThatHasSaidNothingHasNoNote() {
        XCTAssertNil(RoutineReported.note(runs: [], now: date(16, 9)))
        XCTAssertNil(RoutineReported.note(runs: [run(at: date(16, 8), reply: nil),
                                                 run(at: date(16, 8), reply: ""),
                                                 run(at: date(16, 8), outcome: .skipped)], now: date(16, 9)))
    }

    func testADailyRoutineIsToldItsLastRunHoweverLongAgo() {
        let runs = [run(at: date(9, 7), reply: "Older."), run(at: date(13, 7), reply: "Three things today.")]

        XCTAssertEqual(RoutineReported.note(runs: runs, now: date(16, 7)),
                       "Last run (2026-11-13T07:00:00Z): Three things today.")
    }

    func testAPollIsToldEverythingItSaidInTheLastDayOldestFirst() {
        let runs = [run(at: date(14, 9), reply: "Too old to matter."),
                    run(at: date(16, 9), reply: "CI is failing on the release branch"),
                    run(at: date(16, 10), reply: "Two reviews are waiting")]

        XCTAssertEqual(RoutineReported.note(runs: runs, now: date(16, 11)), """
        What this routine reported in the last day, oldest first. Report only what has changed since:
        - 2026-11-16T09:00:00Z: CI is failing on the release branch
        - 2026-11-16T10:00:00Z: Two reviews are waiting
        """)
    }

    func testTheSameThingSaidRunAfterRunIsOneLineWithItsCount() {
        let runs = [run(at: date(16, 9)), run(at: date(16, 10)), run(at: date(16, 11)),
                    run(at: date(16, 12), reply: "CI is green again")]

        XCTAssertEqual(RoutineReported.note(runs: runs, now: date(16, 13)), """
        What this routine reported in the last day, oldest first. Report only what has changed since:
        - 2026-11-16T11:00:00Z, 3 times running: CI is failing on the release branch
        - 2026-11-16T12:00:00Z: CI is green again
        """)
    }

    func testARunThatHadNothingToReportIsNotSomethingItReported() {
        let runs = [run(at: date(16, 9), reply: "CI is failing"),
                    run(at: date(16, 10), reply: "Nothing to report.", quiet: true)]

        XCTAssertEqual(RoutineReported.note(runs: runs, now: date(16, 11)),
                       "Last run (2026-11-16T09:00:00Z): CI is failing")
    }

    // MARK: - Nothing to report

    func testTheLineIsReadWhateverItsCaseEmphasisOrClosingMark() {
        for reply in ["Nothing to report.", "nothing to report", "**Nothing to report.**", "\n  NOTHING TO REPORT!\n",
                      "Nothing to report.\nChecked 4 pull requests."] {
            XCTAssertTrue(RoutineQuiet.says(reply), reply)
        }
    }

    func testAReplyThatReportsSomethingIsNotQuiet() {
        for reply in ["", "Nothing to report on CI, but two reviews are waiting.", "CI failed.\nNothing to report."] {
            XCTAssertFalse(RoutineQuiet.says(reply), reply)
        }
        XCTAssertTrue(RoutineQuiet.says(RoutineQuiet.instruction.components(separatedBy: ": ").last ?? ""),
                      "what the agent is asked to say is what is read")
    }

    // MARK: - The digest

    func testOnlyAHeldRunThatFinishedAndWasNotCarriedIsPending() {
        let waiting = run(at: date(16, 9), held: true)
        var unfinished = run(at: date(16, 9), held: true)
        unfinished.finishedAt = nil

        let pending = RoutineDigest.pending([run(at: date(16, 9)), waiting, unfinished,
                                             run(at: date(16, 9), held: true, digestedAt: date(16, 10))])

        XCTAssertEqual(pending, [waiting])
    }

    func testTheDigestIsDueOnceItsTimeComesRoundAfterAReplyWasHeld() {
        let schedule = RoutineDigest.schedule(at: "08:00")
        let runs = [run(at: date(16, 9), held: true), run(at: date(16, 22), held: true)]

        XCTAssertEqual(RoutineDigest.due(runs, schedule: schedule, now: date(16, 23), calendar: calendar), [],
                       "held after today's digest, so it waits for tomorrow's")
        XCTAssertEqual(RoutineDigest.due(runs, schedule: schedule, now: date(17, 8), calendar: calendar), runs)
        XCTAssertEqual(RoutineDigest.due(runs, schedule: schedule, now: date(17, 11), calendar: calendar), runs,
                       "a Mac asleep at eight delivers late")
        XCTAssertEqual(RoutineDigest.due([], schedule: schedule, now: date(17, 8), calendar: calendar), [])
    }

    func testATimeThatDoesNotParseIsTheDefault() {
        let fallback = RoutineDigest.schedule(at: RoutineDigest.defaultTime)

        XCTAssertEqual(fallback.kind, .at(minute: 8 * 60))
        XCTAssertEqual(RoutineDigest.schedule(at: nil), fallback)
        XCTAssertEqual(RoutineDigest.schedule(at: "soon"), fallback)
        XCTAssertEqual(RoutineDigest.schedule(at: "18:30").kind, .at(minute: 18 * 60 + 30))
    }

    func testTheDigestNamesEachRoutineAndCountsItsReports() {
        let names = ["poll": "PR watch"]
        let one = RoutineDigest.message(for: [run(at: date(16, 9))]) { names[$0] ?? $0 }
        let two = RoutineDigest.message(for: [run(at: date(16, 9)), run("brief", at: date(16, 10), reply: "Three things.")]) {
            names[$0] ?? $0
        }

        XCTAssertEqual(one.title, "Routines: 1 report")
        XCTAssertEqual(one.body, "PR watch: CI is failing on the release branch")
        XCTAssertEqual(two.title, "Routines: 2 reports")
        XCTAssertEqual(two.body, "PR watch: CI is failing on the release branch\nbrief: Three things.")
    }
}
