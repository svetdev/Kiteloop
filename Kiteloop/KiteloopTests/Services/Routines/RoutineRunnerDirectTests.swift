import KiteloopCore
import KiteloopTestSupport
import XCTest
@testable import Kiteloop

/// A routine that sends what its check printed with no turn, and one that
/// keeps quiet for a while after it says something. 2026-11-16 is a Monday.
@MainActor
final class RoutineRunnerDirectTests: XCTestCase {

    private var store: RoutineStore!
    private var now = Date()
    private var sent: [String] = []
    private var noted: [String] = []
    private var notices: [RoutineNotice] = []
    private var charged: [Double] = []
    private var budgetRefusal: String?

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    override func setUp() async throws {
        store = RoutineStore(directory: try makeTemporaryDirectory(prefix: "routine-direct"))
        now = date(7)
    }

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: hour, minute: minute)) ?? .distantPast
    }

    private func air(send: Routine.Send? = .check, quietFor: Int? = nil) -> Routine {
        Routine(id: "air", name: "House air", project: "vault", agent: "House", prompt: "Tell me what to change.",
                trigger: .init(every: 30), precheck: "check.py", armed: true, send: send, quietFor: quietFor)
    }

    private func runner(_ routines: [Routine]) throws -> RoutineRunner {
        try store.save(routines)
        let runner = RoutineRunner(store: store, clock: { [unowned self] in self.now },
                                   calendar: { [calendar] in calendar }, feed: AppEventFeed())
        runner.agent = { [unowned self] _ in
            .success(RoutineAgent(folder: URL(fileURLWithPath: "/tmp/vault"), isBusy: { false },
                                  send: { text in
                                      self.sent.append(text)
                                      return RoutineTurn(reply: "Open a window.", costUSD: 0.5)
                                  },
                                  startFresh: {},
                                  note: { self.noted.append($0) }))
        }
        runner.tell = { [unowned self] notice in
            self.notices.append(notice)
            return "sent to 1 phone(s)"
        }
        runner.charge = { [unowned self] cost, _, _ in self.charged.append(cost) }
        runner.budgetRefusal = { [unowned self] _ in self.budgetRefusal }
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

    // MARK: - The check as the message

    func testACheckSentAsItIsTellsThePersonAndStartsNoTurn() async throws {
        let runner = try runner([air()])

        try await look(runner, at: date(7, 30), printing: "Humidity 78% since 06:50\nLimit 75%\n")

        XCTAssertEqual(sent, [], "no turn starts")
        XCTAssertEqual(charged, [])
        XCTAssertEqual(noted, ["Humidity 78% since 06:50\nLimit 75%"], "the agent's chat keeps what was sent")
        XCTAssertEqual(notices.map(\.kind), [.reply])
        XCTAssertEqual(notices.first?.text, "Humidity 78% since 06:50\nLimit 75%")
        let run = try XCTUnwrap(runner.lastRun(of: "air"))
        XCTAssertEqual(run.outcome, .started)
        XCTAssertEqual(run.direct, true)
        XCTAssertEqual(run.finishedAt, date(7, 30))
        XCTAssertEqual(run.reply, "Humidity 78% since 06:50")
        XCTAssertEqual(run.fullReply, "Humidity 78% since 06:50\nLimit 75%")
        XCTAssertEqual(run.told, "sent to 1 phone(s)")
        XCTAssertNil(run.costUSD)
    }

    func testACheckSentAsItIsThatPrintsNothingIsSkipped() async throws {
        let runner = try runner([air()])

        try await look(runner, at: date(7, 30), printing: "\n")

        XCTAssertEqual(notices.count, 0)
        XCTAssertEqual(noted, [])
        XCTAssertEqual(runner.lastRun(of: "air")?.outcome, .skipped)
    }

    func testACheckSentAsItIsIsNotRefusedByABudgetItNeverSpends() async throws {
        budgetRefusal = "the day's routine budget is spent"
        let runner = try runner([air()])

        try await look(runner, at: date(7, 30), printing: "CO2 1400 ppm\n")

        XCTAssertEqual(runner.lastRun(of: "air")?.outcome, .started)
        XCTAssertEqual(notices.first?.text, "CO2 1400 ppm")
    }

    func testRunNowOnACheckWithNothingToSendIsSkippedAndWakesNobody() async throws {
        let runner = try runner([air()])

        try await withScriptedSubprocesses(ScriptedSubprocessRunner { _ in .init(output: "") }) {
            await runner.runNow("air")?.value
        }

        XCTAssertEqual(sent, [])
        XCTAssertEqual(runner.lastRun(of: "air")?.outcome, .skipped)
        XCTAssertEqual(runner.lastRun(of: "air")?.reason, "its check found nothing")
    }

    func testTheRehearsalOfACheckSentAsItIsShowsNothingForTheAgent() async throws {
        let runner = try runner([air()])

        let found = await withScriptedSubprocesses(ScriptedSubprocessRunner { _ in .init(output: "CO2 1400 ppm\n") }) {
            await runner.rehearse("air")
        }
        let rehearsal = try XCTUnwrap(found)

        XCTAssertTrue(rehearsal.wouldSend)
        XCTAssertEqual(rehearsal.checkOutput, "CO2 1400 ppm")
        XCTAssertNil(rehearsal.text)
    }

    // MARK: - Quiet after it speaks

    func testAFiringInsideTheQuietTimeIsSkippedAndSaysWhy() async throws {
        let runner = try runner([air(quietFor: 60)])

        try await look(runner, at: date(7, 30), printing: "Humidity 78%\n")
        try await look(runner, at: date(8), printing: "Humidity 79%\n")

        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(runner.lastRun(of: "air")?.outcome, .skipped)
        XCTAssertEqual(runner.lastRun(of: "air")?.reason, "it said something 30 min ago, inside its quiet 60 min")
    }

    func testAFiringAfterTheQuietTimeSpeaksAgain() async throws {
        let runner = try runner([air(quietFor: 60)])

        try await look(runner, at: date(7, 30), printing: "Humidity 78%\n")
        try await look(runner, at: date(8), printing: "Humidity 79%\n")
        try await look(runner, at: date(8, 30), printing: "Humidity 80%\n")

        XCTAssertEqual(notices.map(\.text), ["Humidity 78%", "Humidity 80%"])
    }

    func testTheQuietTimeHoldsAnAgentsTurnToo() async throws {
        let runner = try runner([air(send: nil, quietFor: 60)])

        try await look(runner, at: date(7, 30), printing: "Humidity 78%\n")
        try await look(runner, at: date(8), printing: "Humidity 79%\n")

        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(charged, [0.5])
    }

    func testRunNowIsNotHeldByTheQuietTime() async throws {
        let runner = try runner([air(quietFor: 60)])
        try await look(runner, at: date(7, 30), printing: "Humidity 78%\n")

        now = date(7, 40)
        try await withScriptedSubprocesses(ScriptedSubprocessRunner { _ in .init(output: "Humidity 79%\n") }) {
            await runner.runNow("air")?.value
        }

        XCTAssertEqual(notices.map(\.text), ["Humidity 78%", "Humidity 79%"])
    }

    func testTheRehearsalSaysWhenTheRoutineIsStillQuiet() async throws {
        let runner = try runner([air(quietFor: 60)])
        try await look(runner, at: date(7, 30), printing: "Humidity 78%\n")

        now = date(7, 45)
        let found = await withScriptedSubprocesses(ScriptedSubprocessRunner { _ in .init(output: "Humidity 79%\n") }) {
            await runner.rehearse("air")
        }
        let rehearsal = try XCTUnwrap(found)

        XCTAssertFalse(rehearsal.wouldSend)
        XCTAssertEqual(rehearsal.why, "it said something 15 min ago, inside its quiet 60 min")
    }
}
