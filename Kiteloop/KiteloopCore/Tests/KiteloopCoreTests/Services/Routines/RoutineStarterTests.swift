import XCTest
import KiteloopTestSupport
@testable import KiteloopCore
@testable import KiteloopRoutines

/// A routine filled in for a common job, and what a routine is asked beside
/// its schedule: urgency, reminders, and sending only what changed.
final class RoutineStarterTests: XCTestCase {

    func testOnlyWhatARepositoryCanBeCalledIsTaken() {
        XCTAssertEqual(RoutineStarter.repositories(in: "acme/app, acme/site.web  other_org/a-b"),
                       ["acme/app", "acme/site.web", "other_org/a-b"])
        XCTAssertEqual(RoutineStarter.repositories(in: "acme/app; rm -rf ~, $(id)/x, justname, a/b/c, /x, x/"), [])
    }

    func testAPullRequestWatchChecksEachRepositoryAndSendsOnlyWhatChanged() {
        let draft = RoutineStarter.pullRequestWatch(["acme/app", "acme/site"], agent: "Reviewer")

        XCTAssertTrue(draft.precheck.hasPrefix("for r in acme/app acme/site; do r=$r gh pr list -R $r "))
        XCTAssertTrue(draft.precheck.hasSuffix("; done"))
        XCTAssertTrue(draft.whenChanged)
        XCTAssertEqual(draft.notify, .quiet)
        XCTAssertEqual(draft.conversation, .fresh)
        XCTAssertEqual(draft.problems, [], "it can be saved as it stands")
        XCTAssertEqual(draft.routine(id: "pr-watch", project: "p").whenChanged, true)
    }

    // MARK: - The form's new fields

    func testADailyTimesLimitAndDayChangesSurviveBeingEdited() {
        let routine = Routine(id: "cue", name: "Cue", project: "p", agent: "a", prompt: "x",
                              trigger: .init(at: "08:28", days: ["thu"], within: 30,
                                             dates: ["2026-12-25": "off", "2026-12-24": "09:00"]))
        let draft = RoutineDraft(routine: routine)

        XCTAssertEqual(draft.lateLimit, "30")
        XCTAssertEqual(draft.dayChanges, "2026-12-24 09:00\n2026-12-25 off")
        XCTAssertEqual(draft.routine(id: "cue", project: "p", existing: routine).trigger, routine.trigger,
                       "saving the form unchanged keeps the trigger whole")
    }

    func testADayChangeThatCannotBeReadIsNamedAndSoIsOneTheScheduleRefuses() {
        var draft = RoutineDraft(agent: "a")
        draft.name = "n"
        draft.prompt = "p"
        draft.dayChanges = "tomorrow"
        XCTAssertEqual(draft.problems, ["Write each day's change as a date and a time or off: 2026-12-24 08:30."])

        draft.dayChanges = "2026-12-24 noon"
        XCTAssertEqual(draft.problems.count, 1)
        draft.dayChanges = ""
        draft.lateLimit = "soon"
        XCTAssertEqual(draft.problems.count, 1, "a limit that is not a number is refused, not dropped")
        draft.lateLimit = ""
        XCTAssertEqual(draft.problems, [])
    }

    func testRemindersAreKeptOnlyForAnAlarmThatAsksForThem() {
        var draft = RoutineDraft(agent: "a")
        draft.reminds = true
        XCTAssertNil(draft.remind, "a routine that is no alarm has none")

        draft.urgency = .alarm
        XCTAssertEqual(draft.remind, Notice.Remind(every: 5, times: 3))
        draft.remindEvery = 0
        draft.name = "n"
        draft.prompt = "p"
        XCTAssertEqual(draft.problems.count, 1)

        let saved = Routine(id: "r", name: "n", project: "p", agent: "a", prompt: "p", trigger: .init(at: "09:00"),
                            urgency: .alarm, remind: .init(every: 4, times: 2))
        let read = RoutineDraft(routine: saved)
        XCTAssertEqual([read.remindEvery, read.remindTimes], [4, 2])
        XCTAssertTrue(read.reminds)
        XCTAssertEqual(read.routine(id: "r", project: "p", existing: saved).urgency, .alarm)
    }

    func testSendingOnlyWhatChangedNeedsACheckToCompare() {
        var draft = RoutineDraft(agent: "a")
        draft.whenChanged = true
        XCTAssertNil(draft.routine(id: "r", project: "p").whenChanged, "with no check there is nothing to compare")
        draft.precheck = "gh pr list"
        XCTAssertEqual(draft.routine(id: "r", project: "p").whenChanged, true)
    }

    // MARK: - Over the API

    private let body: [String: Any] = ["project": "p", "agent": "a", "prompt": "x", "trigger": ["every": 5]]

    func testARoutineTakesAnUrgencyRemindersAndTheComparison() throws {
        var fields = body
        fields["urgency"] = "alarm"
        fields["remind"] = ["every": 2, "times": 4]
        fields["precheck"] = "cat state"
        fields["whenChanged"] = true

        let routine = try Routine.parse(fields, id: "leak", existing: nil).get()

        XCTAssertEqual(routine.urgency, .alarm)
        XCTAssertEqual(routine.remind, Notice.Remind(every: 2, times: 4))
        XCTAssertEqual(routine.whenChanged, true)
        XCTAssertEqual(routine.json["urgency"] as? String, "alarm")
        XCTAssertEqual(routine.json["whenChanged"] as? Bool, true)
        XCTAssertNotNil(routine.json["remind"])
    }

    func testAReplacementThatDoesNotSayKeepsThemAndNullClearsReminders() throws {
        let existing = Routine(id: "leak", name: "Leak", project: "p", agent: "a", prompt: "x", trigger: .init(every: 5),
                               precheck: "cat state", urgency: .alarm, remind: .init(every: 2, times: 4), whenChanged: true)
        var fields = body
        fields["precheck"] = "cat state"

        let kept = try Routine.parse(fields, id: "leak", existing: existing).get()
        XCTAssertEqual([kept.urgency, kept.remind.map { _ in Notice.Urgency.alarm }], [.alarm, .alarm])
        XCTAssertEqual(kept.whenChanged, true)

        fields["remind"] = NSNull()
        XCTAssertNil(try Routine.parse(fields, id: "leak", existing: existing).get().remind)
    }

    func testWhatIsWrongWithThemIsSaid() {
        var fields = body
        fields["urgency"] = "loud"
        fields["remind"] = ["every": 2, "times": 4]
        fields["whenChanged"] = true

        guard case .failure(let refusal) = Routine.parse(fields, id: "leak", existing: nil) else {
            return XCTFail("an unknown urgency is refused")
        }
        XCTAssertEqual(refusal.problems, [
            "\"remind\" goes with \"urgency\": \"alarm\"",
            "\"whenChanged\" compares what \"precheck\" prints, and there is none",
            "\"urgency\" is one of normal, time-sensitive, alarm",
        ])
        XCTAssertEqual(Routine(id: "plain", name: "n", project: "p", agent: "a", prompt: "x", trigger: .init(every: 5))
            .json["urgency"] as? String, "normal")
    }

    func testTheStoreSaysWhenTheRoutinesFileWasWritten() throws {
        let store = RoutineStore(directory: try makeTemporaryDirectory(prefix: "routine-starter").appending(path: "home"))

        XCTAssertNil(store.routinesModified())
        try store.save([])
        XCTAssertNotNil(store.routinesModified())
    }
}
