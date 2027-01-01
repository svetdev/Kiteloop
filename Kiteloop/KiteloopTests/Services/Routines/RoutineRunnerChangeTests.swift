import KiteloopCore
import KiteloopTestSupport
import XCTest
@testable import Kiteloop

/// A routine that sends only what changed, and a routines file edited by hand
/// while the app runs. 2026-11-16 is a Monday.
@MainActor
final class RoutineRunnerChangeTests: XCTestCase {

    private var store: RoutineStore!
    private var now = Date()
    private var sent: [String] = []
    private var turn = RoutineTurn(reply: "Two new commits on #12.", costUSD: 0.1)
    private var heard: [[String]] = []

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    override func setUp() async throws {
        store = RoutineStore(directory: try makeTemporaryDirectory(prefix: "routine-change"))
        now = date(7)
    }

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: hour, minute: minute)) ?? .distantPast
    }

    private func watch(whenChanged: Bool? = true) -> Routine {
        Routine(id: "prs", name: "PR watch", project: "vault", agent: "Reviewer", prompt: "What changed?",
                trigger: .init(every: 15), precheck: "gh pr list", armed: true, whenChanged: whenChanged)
    }

    private func runner(_ routines: [Routine]) throws -> RoutineRunner {
        try store.save(routines)
        let runner = RoutineRunner(store: store, clock: { [unowned self] in self.now },
                                   calendar: { [calendar] in calendar }, feed: AppEventFeed())
        runner.agent = { [unowned self] _ in
            .success(RoutineAgent(folder: URL(fileURLWithPath: "/tmp/vault"), isBusy: { false },
                                  send: { text in
                                      self.sent.append(text)
                                      return self.turn
                                  },
                                  startFresh: {}))
        }
        runner.routinesChanged = { [unowned self] in self.heard.append($0.map(\.id)) }
        runner.start()
        return runner
    }

    /// One look at `time`, with the check printing `output`.
    private func look(_ runner: RoutineRunner, at time: Date, printing output: String) async throws {
        now = time
        try await withScriptedSubprocesses(ScriptedSubprocessRunner { _ in .init(output: output) }) {
            for firing in runner.look() { await firing.value }
        }
    }

    func testACheckThatPrintsWhatItPrintedLastTimeSendsNothing() async throws {
        let runner = try runner([watch()])

        try await look(runner, at: date(7, 15), printing: "app#12 Fix [APPROVED] abc1234\n")
        try await look(runner, at: date(7, 30), printing: "app#12 Fix [APPROVED] abc1234\n")

        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(runner.lastRun(of: "prs")?.outcome, .skipped)
        XCTAssertEqual(runner.lastRun(of: "prs")?.reason, "its check printed what it printed last time")
    }

    func testACheckThatPrintsSomethingNewSendsAgain() async throws {
        let runner = try runner([watch()])

        try await look(runner, at: date(7, 15), printing: "app#12 Fix [APPROVED] abc1234\n")
        try await look(runner, at: date(7, 30), printing: "app#12 Fix [APPROVED] def5678\n")

        XCTAssertEqual(sent.count, 2)
        XCTAssertNotNil(runner.lastRun(of: "prs")?.checked)
    }

    func testACheckThatOnlyLostALineSendsNothingAndTheLineIsNewWhenItComesBack() async throws {
        let runner = try runner([watch()])

        try await look(runner, at: date(7, 15), printing: "Empty the tank\nThe dock is not drying\n")
        try await look(runner, at: date(7, 30), printing: "Empty the tank\n")

        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(runner.lastRun(of: "prs")?.outcome, .skipped)
        XCTAssertEqual(runner.lastRun(of: "prs")?.reason, "its check printed nothing it had not printed last time")

        try await look(runner, at: date(7, 45), printing: "Empty the tank\nThe dock is not drying\n")

        XCTAssertEqual(sent.count, 2, "the line that went away and came back is told again")
    }

    func testARunTheAppQuitUnderIsWrittenDownAsFailedAtLaunch() throws {
        store.append(RoutineRun(id: "cut", routine: "prs", scheduledFor: nil, at: date(6), outcome: .started))

        let runner = try runner([watch()])

        XCTAssertEqual(runner.lastRun(of: "prs")?.outcome, .failed)
        XCTAssertEqual(runner.lastRun(of: "prs")?.reason, "Kiteloop quit before the turn ended")
        XCTAssertEqual(store.runs(now: now).last?.outcome, .failed, "and it is on file that way")
    }

    func testARoutineThatDoesNotAskSendsTheSameOutputEveryTime() async throws {
        let runner = try runner([watch(whenChanged: nil)])

        try await look(runner, at: date(7, 15), printing: "same\n")
        try await look(runner, at: date(7, 30), printing: "same\n")

        XCTAssertEqual(sent.count, 2)
        XCTAssertNil(runner.lastRun(of: "prs")?.checked)
    }

    func testATurnThatSaidNothingToldNobodySoTheSameOutputIsSentAgain() async throws {
        let runner = try runner([watch()])
        turn = RoutineTurn(reply: "", costUSD: 0)
        try await look(runner, at: date(7, 15), printing: "app#12 Fix [] abc1234\n")
        XCTAssertEqual(runner.lastRun(of: "prs")?.outcome, .failed)
        let afterFailure = sent.count

        turn = RoutineTurn(reply: "One open.", costUSD: 0.1)
        try await look(runner, at: date(7, 30), printing: "app#12 Fix [] abc1234\n")

        XCTAssertEqual(sent.count, afterFailure + 1)
        XCTAssertEqual(runner.lastRun(of: "prs")?.outcome, .started)
    }

    func testWhatACheckSaidIsComparedOnlyWhenItSaidSomething() {
        let nothing = RoutineRunner.check(status: 0, output: "", timedOut: false).onlyIfChanged(since: [])
        let fresh = RoutineRunner.check(status: 0, output: "x", timedOut: false).onlyIfChanged(since: [])

        XCTAssertEqual(nothing.nothingToDo, "its check found nothing")
        XCTAssertNil(nothing.digest)
        XCTAssertNil(fresh.nothingToDo)
        XCTAssertEqual(fresh.digest, Notice.digest("x"))
    }

    // MARK: - A file edited by hand

    func testARoutinesFileEditedByHandIsTakenUpAtTheNextLook() async throws {
        let runner = try runner([watch()])
        var moved = watch()
        moved.name = "PR watch, renamed"
        let brief = Routine(id: "brief", name: "Brief", project: "vault", agent: "Chief", prompt: "Brief me.",
                            trigger: .init(at: "09:00"), armed: true)
        try store.save([moved, brief])
        // As a later hand edit leaves it: written after the runner last read it.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)],
                                              ofItemAtPath: store.directory.appending(path: "routines.json").path(percentEncoded: false))

        XCTAssertTrue(runner.adoptEdits())

        XCTAssertEqual(runner.routines.map(\.id), ["prs", "brief"])
        XCTAssertEqual(runner.routines.first?.name, "PR watch, renamed")
        XCTAssertEqual(heard.last, ["prs", "brief"], "whoever asked hears of the change")
        XCTAssertFalse(runner.adoptEdits(), "a file read once is not read again")
    }

    func testSavingARoutineHereIsNotAnEditToTakeUp() throws {
        let runner = try runner([watch()])

        try runner.setArmed("prs", false)

        XCTAssertFalse(runner.adoptEdits())
        XCTAssertEqual(heard.last, ["prs"])
    }
}
