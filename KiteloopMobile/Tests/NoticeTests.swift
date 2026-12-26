import UserNotifications
import XCTest
@testable import KiteloopMobile

/// The inbox's notices as the Mac sends them, the alarm's Acknowledge button,
/// and a routine made or changed from the phone.
final class NoticeTests: XCTestCase {

    private func notices(_ json: String) throws -> NoticesReply {
        try JSONDecoder().decode(NoticesReply.self, from: Data(json.utf8))
    }

    private let listing = """
    {"waiting": 1, "notices": [
      {"id": "leak", "at": "2026-12-24T03:10:00Z", "title": "Water on the floor", "text": "Basement.\\nSince 03:10.",
       "source": "house", "urgency": "alarm", "sent": 2, "awaitsAcknowledgement": true,
       "nextReminder": "2026-12-24T03:14:00Z", "told": "sent to 1 phone(s)", "url": "https://example.com/cam"},
      {"id": "cue", "at": "2026-12-23T20:28:00Z", "title": "BJJ gi focus", "text": "1) Frames", "source": "routine",
       "routine": "bjj-gi-wed", "run": "r1", "project": "vault", "urgency": "normal", "sent": 1,
       "awaitsAcknowledgement": false},
      {"id": "old", "title": "Door", "text": "", "source": "house", "urgency": "alarm",
       "awaitsAcknowledgement": false, "acknowledgedAt": "2026-12-22T08:00:00Z", "url": "file:///etc/passwd"}
    ]}
    """

    // MARK: - The inbox

    func testANoticeIsUnreadUntilTheMacSaysWhenItWasOpened() throws {
        let reply = try notices("""
        {"waiting": 0, "unread": 1, "notices": [
          {"id": "new", "title": "Humidity", "text": "78%", "source": "routine"},
          {"id": "seen", "title": "Door", "text": "", "source": "house", "openedAt": "2026-12-26T08:00:00Z"}
        ]}
        """)
        let all = try XCTUnwrap(reply.notices)

        XCTAssertEqual(reply.unread, 1)
        XCTAssertTrue(all[0].isUnread)
        XCTAssertFalse(all[1].isUnread)
    }

    @MainActor
    func testANoticeAlreadyOpenedIsNotReportedAgain() async throws {
        let model = NoticesViewModel()
        model.notices = try XCTUnwrap(notices("""
        {"notices": [{"id": "seen", "title": "Door", "openedAt": "2026-12-26T08:00:00Z"},
                     {"id": "new", "title": "Humidity"}]}
        """).notices)
        // Nothing listens at this address: a call would only fail, and the row is marked read first.
        let client = ControlClient(baseURL: "http://127.0.0.1:9", token: "t")

        await model.markOpened(client, "seen")
        await model.markOpened(client, "new")

        XCTAssertEqual(model.notice("seen")?.openedAt, "2026-12-26T08:00:00Z", "left as the Mac had it")
        XCTAssertEqual(model.notice("new")?.isUnread, false, "shown as read at once")
    }

    func testANoticeSaysWhoSaidItAndAnAlarmWhereItStands() throws {
        let reply = try notices(listing)
        let all = try XCTUnwrap(reply.notices)
        let stamp: (Date) -> String = { _ in "then" }

        XCTAssertEqual(reply.waiting, 1)
        XCTAssertEqual(all[0].firstLine, "Basement.")
        XCTAssertEqual(all[0].byline(time: stamp), "house · then")
        XCTAssertEqual(all[0].alarmLine(time: stamp), "Not acknowledged — sent again then")
        XCTAssertTrue(all[0].isWaiting)
        XCTAssertEqual(all[1].byline(time: stamp), "Routine · then")
        XCTAssertNil(all[1].alarmLine(time: stamp), "a notice that is no alarm waits for nothing")
        XCTAssertEqual(all[2].alarmLine(time: stamp), "Acknowledged then")
        XCTAssertEqual(all[2].byline(time: stamp), "house")
        XCTAssertEqual(all[2].firstLine, "")
    }

    func testOnlyAWebLinkIsOffered() throws {
        let all = try XCTUnwrap(try notices(listing).notices)

        XCTAssertEqual(all[0].link?.absoluteString, "https://example.com/cam")
        XCTAssertNil(all[1].link)
        XCTAssertNil(all[2].link, "a file link is not something to open from a notice")
    }

    func testEachKindOfNoticeHasItsOwnSymbol() throws {
        let all = try XCTUnwrap(try notices(listing).notices)

        XCTAssertEqual(all.map(NoticeRow.symbol), ["bell.badge.fill", "clock.arrow.2.circlepath", "bell.slash"])
        XCTAssertEqual(NoticeRow.symbol(for: NoticeInfo(id: "x", source: "ci")), "bell")
    }

    // MARK: - The push

    func testAScriptsNoticeOpensInTheInboxEvenWithNoProject() throws {
        let route = try XCTUnwrap(PushRoute(userInfo: ["kind": "notice", "notice": "leak", "urgency": "alarm"]))

        XCTAssertTrue(route.opensNotice)
        XCTAssertTrue(route.isAlarm)
        XCTAssertFalse(route.opensChat)
        XCTAssertFalse(route.opensRun)
        XCTAssertEqual(route.project, "")
    }

    func testARoutinesAlarmStillOpensItsRunAndCarriesTheNoticeToAcknowledge() throws {
        let route = try XCTUnwrap(PushRoute(userInfo: ["kind": "routine", "project": "house", "routine": "leak",
                                                       "run": "r1", "notice": "n1", "urgency": "alarm"]))

        XCTAssertTrue(route.opensRun)
        XCTAssertFalse(route.opensNotice)
        XCTAssertEqual(route.notice, "n1")
        XCTAssertTrue(route.isAlarm)
    }

    func testOnlyTheAcknowledgeButtonAcknowledges() throws {
        let route = PushRoute(userInfo: ["kind": "notice", "notice": "leak", "urgency": "alarm"])

        XCTAssertEqual(PushRegistration.asksToAcknowledge(action: PushRegistration.acknowledgeActionID, route: route), "leak")
        XCTAssertNil(PushRegistration.asksToAcknowledge(action: UNNotificationDefaultActionIdentifier, route: route))
        XCTAssertNil(PushRegistration.asksToAcknowledge(action: PushRegistration.acknowledgeActionID, route: nil))
    }

    func testTheAlarmCategoryIsTheMacsAndItsButtonNeedsThePhoneUnlocked() {
        let category = PushRegistration.alarmCategory

        XCTAssertEqual(category.identifier, "alarm")
        XCTAssertEqual(category.actions.map(\.identifier), ["acknowledge"])
        XCTAssertTrue(category.actions.allSatisfy { $0.options.contains(.authenticationRequired) })
    }

    func testAnAcknowledgementTheMacCannotBeToldOfSaysSo() async {
        let unreachable = ControlClient(baseURL: "http://127.0.0.1:1", token: "t")

        let told = await PushRegistration.acknowledge("leak", client: unreachable)
        let unpaired = await PushRegistration.acknowledge("leak", client: nil)

        XCTAssertFalse(told)
        XCTAssertFalse(unpaired)
    }

    // MARK: - A routine from the phone

    private let listed: [String: Any] = [
        "id": "cue", "name": "Class cue", "project": "vault", "agent": "Coach", "prompt": "Focus?",
        "trigger": ["at": "08:28", "days": ["thu", "fri"], "within": 30, "dates": ["2026-12-25": "off"]],
        "precheck": "cat plan", "armed": true, "notify": "quiet", "urgency": "alarm",
        "remind": ["every": 2, "times": 4], "when": "Thu, Fri at 08:28", "next": "2026-12-24T18:28:00Z",
        "lastRun": NSNull(),
    ]

    func testTheFormOpensOnWhatTheMacLists() {
        let edit = RoutineEdit(listed: listed)

        XCTAssertEqual([edit.name, edit.agent, edit.prompt], ["Class cue", "Coach", "Focus?"])
        XCTAssertEqual(edit.atMinute, 8 * 60 + 28)
        XCTAssertEqual(edit.days, ["thu", "fri"])
        XCTAssertEqual(edit.notify, .quiet)
        XCTAssertEqual(edit.urgency, "alarm")
        XCTAssertEqual([edit.remindEvery, edit.remindTimes], [2, 4])
        XCTAssertTrue(edit.reminds && edit.armed && edit.editsSchedule)
    }

    func testSavingKeepsWhatTheFormHasNoFieldFor() throws {
        var edit = RoutineEdit(listed: listed)
        edit.atMinute = 9 * 60
        edit.days = Set(RoutineEdit.dayNames)

        let body = edit.body(listed: listed, project: "ignored")
        let trigger = try XCTUnwrap(body["trigger"] as? [String: Any])

        XCTAssertEqual(trigger["at"] as? String, "09:00")
        XCTAssertNil(trigger["days"], "every day is written as no days")
        XCTAssertEqual(trigger["within"] as? Int, 30)
        XCTAssertEqual((trigger["dates"] as? [String: String])?["2026-12-25"], "off")
        XCTAssertEqual(body["precheck"] as? String, "cat plan")
        XCTAssertEqual(body["project"] as? String, "vault")
        XCTAssertNil(body["when"], "what the listing adds is not sent back")
        XCTAssertNil(body["lastRun"])
    }

    func testARoutineWithAnotherKindOfTriggerKeepsItUntouched() throws {
        var interval = listed
        interval["trigger"] = ["every": 15, "from": "08:00"]
        var edit = RoutineEdit(listed: interval)
        edit.urgency = "normal"

        let body = edit.body(listed: interval, project: "vault")

        XCTAssertFalse(edit.editsSchedule)
        XCTAssertEqual((body["trigger"] as? [String: Any])?["every"] as? Int, 15)
        XCTAssertNil((body["trigger"] as? [String: Any])?["at"])
        XCTAssertTrue(body["remind"] is NSNull, "a routine that is no alarm has its reminders cleared")
    }

    func testANewRoutineTakesTheProjectAndAnIdNobodyHas() {
        var edit = RoutineEdit(agent: "Coach")
        edit.name = "Morning brief!"
        edit.prompt = "Brief me."
        edit.days = ["mon"]

        let body = edit.body(listed: nil, project: "vault")

        XCTAssertEqual(body["project"] as? String, "vault")
        XCTAssertEqual((body["trigger"] as? [String: Any])?["days"] as? [String], ["mon"])
        XCTAssertEqual(RoutineEdit.id(forName: edit.name, taken: []), "morning-brief")
        XCTAssertEqual(RoutineEdit.id(forName: edit.name, taken: ["morning-brief", "morning-brief-2"]), "morning-brief-3")
        XCTAssertEqual(RoutineEdit.id(forName: "!!!", taken: []), "routine")
    }

    func testWhatIsMissingIsSaid() {
        var edit = RoutineEdit()
        edit.days = []
        edit.urgency = "alarm"
        edit.reminds = true
        edit.remindEvery = 0

        XCTAssertEqual(edit.problems.count, 5)
        edit = RoutineEdit(agent: "Coach")
        edit.name = "n"
        edit.prompt = "p"
        XCTAssertEqual(edit.problems, [])
        XCTAssertNil(RoutineEdit.minute("25:00"))
        XCTAssertNil(RoutineEdit.minute("noon"))
        XCTAssertEqual(RoutineEdit.clock(8 * 60 + 5), "08:05")
    }

    func testIdsAndAgentNamesAreReadFromTheMacsAnswers() {
        let routines = Data(#"{"routines":[{"id":"a"},{"id":"b"},{"name":"no id"}]}"#.utf8)
        let agents = Data(#"{"agents":[{"name":"Coach","id":"1"},{"id":"2"}]}"#.utf8)

        XCTAssertEqual(RoutinesViewModel.ids(in: routines), ["a", "b"])
        XCTAssertEqual(RoutinesViewModel.names(in: agents), ["Coach"])
        XCTAssertEqual(RoutinesViewModel.ids(in: Data("nonsense".utf8)), [])
        XCTAssertEqual(RoutineEditView.agentChoices(["Coach"], current: "Gone"), ["Coach", "Gone"])
        XCTAssertEqual(RoutineEditView.agentChoices(["Coach"], current: "Coach"), ["Coach"])
    }
}
