import KiteloopCore
import KiteloopTestSupport
import XCTest
@testable import Kiteloop

/// Telling the person something without an agent's turn: a notice is pushed,
/// shown on the Mac and kept; an alarm is sent again until it is acknowledged;
/// and the three endpoints that raise, list and acknowledge one.
@MainActor
final class NoticeCenterTests: XCTestCase {

    private var center: NoticeCenter!
    private var pushed: [Notice] = []
    private var bannered: [Notice] = []
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        center = NoticeCenter()
        center.log = NoticeLog(url: try makeTemporaryDirectory(prefix: "notices").appending(path: "notices.jsonl"))
        center.push = { [unowned self] notice, _ in
            self.pushed.append(notice)
            return "sent to 1 phone(s)"
        }
        center.banner = { [unowned self] in self.bannered.append($0) }
        center.now = { [unowned self] in self.now }
        // A reminder nobody steps past never falls due: this waits until it is cancelled.
        center.wait = { _ in for await _ in AsyncStream<Void>(unfolding: { nil as Void? }) {} }
    }

    private func alarm(times: Int = 2) -> Notice {
        Notice(id: "leak", at: now, title: "Water on the floor", text: "Basement.", source: "house",
               urgency: .alarm, remind: .init(every: 1, times: times))
    }

    // MARK: - Raising

    func testANoticeIsPushedShownAndKeptWithWhatBecameOfThePush() async {
        let kept = await center.raise(Notice(id: "n1", at: now, title: "Build done", text: "Green.", source: "ci"))

        XCTAssertEqual(pushed.map(\.id), ["n1"])
        XCTAssertEqual(bannered.map(\.id), ["n1"])
        XCTAssertEqual(kept.told, "sent to 1 phone(s)")
        XCTAssertEqual(kept.sent, 1)
        XCTAssertEqual(center.recent(limit: 10).map(\.id), ["n1"])
        XCTAssertEqual(center.waitingCount, 0)
    }

    func testAnAlarmNobodyAcknowledgesIsSentAgainAsOftenAsItSaysAndNoMore() async throws {
        center.wait = { _ in }

        await center.raise(alarm(times: 2))

        try await eventually { self.pushed.count == 3 && self.center.recent(limit: 1).first?.sent == 3 }
        XCTAssertEqual(pushed.map(\.pushTitle),
                       ["Water on the floor", "Water on the floor — reminder 1", "Water on the floor — reminder 2"])
        XCTAssertEqual(bannered.count, 1, "the Mac shows it once; the phone is what is reminded")
        XCTAssertEqual(center.recent(limit: 1).first?.sent, 3)
        XCTAssertEqual(center.waitingCount, 1, "out of reminders, it still waits")
    }

    func testAcknowledgingAnAlarmStopsItsReminders() async throws {
        await center.raise(alarm())
        now += 30

        let seen = try XCTUnwrap(center.acknowledge("leak"))

        XCTAssertEqual(seen.acknowledgedAt, now)
        XCTAssertEqual(center.waitingCount, 0)
        center.wait = { _ in }
        center.resume()
        XCTAssertNil(center.recent(limit: 1).first?.reminderDue)
        XCTAssertEqual(pushed.count, 1, "nothing is owed once it is seen")
        XCTAssertEqual(center.acknowledge("leak")?.acknowledgedAt, now, "a second word changes nothing")
        XCTAssertNil(center.acknowledge("nope"))
    }

    func testAfterARelaunchAnAlarmThatStillWaitsGetsTheRemindersItIsOwed() async throws {
        var waiting = alarm(times: 1)
        waiting.sent = 1
        waiting.lastSentAt = now
        center.log.append(waiting)
        center.wait = { _ in }

        center.resume()

        try await eventually { self.pushed.count == 1 }
        XCTAssertEqual(pushed.first?.pushTitle, "Water on the floor — reminder 1")
    }

    // MARK: - Over the API

    private func answer(_ route: NoticeRoute, body: [String: Any] = [:],
                        query: [String: String] = [:]) async -> (status: Int, json: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        let request = HTTPServer.Request(method: "POST", path: "/", query: query, headers: [:], body: data)
        let response = await NoticeEndpoints(center: center, caller: "house (operate)").answer(route, request)
        return (response.status, (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:])
    }

    func testNotifyRaisesWhatItIsToldUnderTheCallersNameWhenItGivesNone() async {
        let reply = await answer(.notify, body: ["title": "Garage door open", "text": "Since 22:10.",
                                                 "urgency": "time-sensitive", "project": "house",
                                                 "url": "https://example.com/garage"])

        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.json["source"] as? String, "house (operate)")
        XCTAssertEqual(reply.json["told"] as? String, "sent to 1 phone(s)")
        XCTAssertEqual(pushed.first?.urgency, .timeSensitive)
        XCTAssertEqual([pushed.first?.project, pushed.first?.url], ["house", "https://example.com/garage"])
    }

    func testANoticeThatCannotBeOneIs400SayingWhy() async {
        let untitled = await answer(.notify, body: ["text": "x"])
        let loud = await answer(.notify, body: ["title": "t", "urgency": "loud"])
        let nagging = await answer(.notify, body: ["title": "t", "remind": ["every": 1, "times": 1]])

        XCTAssertEqual([untitled.status, loud.status, nagging.status], [400, 400, 400])
        XCTAssertEqual(untitled.json["error"] as? String, "\"title\" is required")
        XCTAssertEqual(loud.json["error"] as? String, "\"urgency\" is one of normal, time-sensitive, alarm")
        XCTAssertEqual(nagging.json["error"] as? String, "\"remind\" goes with \"urgency\": \"alarm\"")
        XCTAssertTrue(pushed.isEmpty)
    }

    func testTheListIsNewestFirstAndCanBeOnlyWhatWaits() async {
        await center.raise(Notice(id: "n1", at: now, title: "First", text: "", source: "s"))
        await center.raise(alarm())
        await center.raise(Notice(id: "n3", at: now, title: "Third", text: "", source: "named"))

        let all = await answer(.listNotices)
        let waiting = await answer(.listNotices, query: ["waiting": "true"])
        let one = await answer(.listNotices, query: ["limit": "1"])

        XCTAssertEqual((all.json["notices"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["n3", "leak", "n1"])
        XCTAssertEqual(all.json["waiting"] as? Int, 1)
        XCTAssertEqual((waiting.json["notices"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["leak"])
        XCTAssertEqual((one.json["notices"] as? [[String: Any]])?.count, 1)
    }

    func testOpeningANoticeIsWrittenDownOnceAndAcknowledgesNothing() async {
        await center.raise(alarm())
        await center.raise(Notice(id: "n2", at: now, title: "Second", text: "", source: "s"))

        let opened = await answer(.openNotice(id: "leak"))
        let again = await answer(.openNotice(id: "leak"))
        let missing = await answer(.openNotice(id: "nope"))
        let unread = await answer(.listNotices, query: ["unread": "true"])

        XCTAssertEqual(opened.status, 200)
        XCTAssertNotNil(opened.json["openedAt"])
        XCTAssertEqual(again.json["openedAt"] as? String, opened.json["openedAt"] as? String)
        XCTAssertEqual(opened.json["awaitsAcknowledgement"] as? Bool, true, "an alarm opened still waits")
        XCTAssertEqual(missing.status, 404)
        XCTAssertEqual((unread.json["notices"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["n2"])
        XCTAssertEqual(unread.json["unread"] as? Int, 1)
    }

    func testAcknowledgingOverTheAPIAnswersTheNoticeOr404() async {
        await center.raise(alarm())

        let seen = await answer(.acknowledgeNotice(id: "leak"))
        let missing = await answer(.acknowledgeNotice(id: "nope"))

        XCTAssertEqual(seen.status, 200)
        XCTAssertEqual(seen.json["awaitsAcknowledgement"] as? Bool, false)
        XCTAssertNotNil(seen.json["acknowledgedAt"])
        XCTAssertEqual(missing.status, 404)
    }

    // MARK: - On the Mac

    func testANoticesBannerIsKeyedByTheNoticeSoAReminderReplacesIt() {
        var again = alarm()
        again.sent = 1

        XCTAssertEqual(NotificationService.noticeBanner(alarm()).key, "notice|leak")
        XCTAssertEqual(NotificationService.noticeBanner(again).key, "notice|leak")
        XCTAssertEqual(NotificationService.noticeBanner(again).title, "Water on the floor — reminder 1")
        XCTAssertEqual(NotificationService.noticeBanner(alarm()).body, "Basement.")
    }

    func testTheMacIsHeldAwakeOnlyWhileTheChoiceSaysSo() {
        let hold = WakeHold()
        var begun = 0
        var ended = 0
        hold.begin = { _ in begun += 1; return NSObject() }
        hold.end = { _ in ended += 1 }

        hold.choice = .routines
        XCTAssertFalse(hold.isHolding, "no routine is armed")
        hold.armedRoutines = true
        hold.armedRoutines = true
        XCTAssertTrue(hold.isHolding)
        XCTAssertEqual(begun, 1, "held once, however often it is told")
        hold.choice = .never
        XCTAssertFalse(hold.isHolding)
        hold.choice = .always
        hold.armedRoutines = false
        XCTAssertTrue(hold.isHolding)
        XCTAssertEqual([begun, ended], [2, 1])
    }
}
