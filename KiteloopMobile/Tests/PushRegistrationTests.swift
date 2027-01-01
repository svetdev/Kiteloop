import UserNotifications
import XCTest
@testable import KiteloopMobile

/// What a tapped notification opens, read off the fields the Mac sends beside
/// the alert, and the token in the form the Mac takes.
final class PushRegistrationTests: XCTestCase {

    func testAPushAboutTheChatOnScreenIsNotShownAndAnyOtherIs() throws {
        let open = PushRegistration.OpenChat(project: "vault", agent: "bk")
        func route(_ info: [String: String]) -> PushRoute? { PushRoute(userInfo: info) }
        let sameAgent = route(["project": "vault", "agent": "bk", "kind": "finished"])
        XCTAssertEqual(PushRegistration.presentation(of: sameAgent, openChat: open), [])
        XCTAssertEqual(PushRegistration.presentation(of: route(["project": "vault", "agent": "bk", "kind": "routine", "routine": "r"]),
                                                     openChat: open), [])
        // Another agent, another project's agent of the same id, or no chat open: shown.
        XCTAssertEqual(PushRegistration.presentation(of: route(["project": "vault", "agent": "coach"]), openChat: open), [.banner, .sound])
        XCTAssertEqual(PushRegistration.presentation(of: route(["project": "travel", "agent": "bk"]), openChat: open), [.banner, .sound])
        XCTAssertEqual(PushRegistration.presentation(of: sameAgent, openChat: nil), [.banner, .sound])
        // An alarm, or a gate waiting on a decision, is shown wherever the person is.
        XCTAssertEqual(PushRegistration.presentation(of: route(["project": "vault", "agent": "bk", "urgency": "alarm", "notice": "n"]),
                                                     openChat: open), [.banner, .sound])
        XCTAssertEqual(PushRegistration.presentation(of: route(["project": "vault", "agent": "bk", "kind": "approval"]),
                                                     openChat: open), [.banner, .sound])
    }

    func testAQuestionOpensTheAgentsChat() throws {
        let route = try XCTUnwrap(PushRoute(userInfo: ["kind": "question", "project": "alpha", "agent": "b1"]))

        XCTAssertEqual(route.project, "alpha")
        XCTAssertEqual(route.agent, "b1")
        XCTAssertTrue(route.opensChat)
    }

    func testAGateOpensTheProjectWhereTheGateIs() throws {
        let route = try XCTUnwrap(PushRoute(userInfo: ["kind": "approval", "project": "alpha", "agent": "w1", "item": "i7"]))

        XCTAssertFalse(route.opensChat, "the gate is on the project screen, not in the worker's chat")
    }

    func testARoutinesFiringOpensThatRunAndNotTheWholeChat() throws {
        let route = try XCTUnwrap(PushRoute(userInfo: ["kind": "routine", "project": "vault", "agent": "c1",
                                                       "routine": "cue", "run": "r-1", "outcome": "reply"]))

        XCTAssertTrue(route.opensRun)
        XCTAssertFalse(route.opensChat, "the chat is one tap further, from the run")
        XCTAssertEqual(route.routine, "cue")
        XCTAssertEqual(route.run, "r-1")
    }

    func testARoutinePushFromAMacThatNamesNoRunStillOpensTheChat() throws {
        let route = try XCTUnwrap(PushRoute(userInfo: ["kind": "routine", "project": "vault", "agent": "c1"]))

        XCTAssertFalse(route.opensRun)
        XCTAssertTrue(route.opensChat)
    }

    func testAPushWithoutAProjectOpensNothing() {
        XCTAssertNil(PushRoute(userInfo: ["kind": "finished"]))
    }

    func testTheTokenIsSentAsHex() {
        XCTAssertEqual(PushRegistration.hex(Data([0x0a, 0xff, 0x01])), "0aff01")
    }

    // MARK: - The tap itself

    func testATapIsAnsweredOnTheMainThreadWhereverItArrives() async {
        // UIKit aborts the app when the system's completion handler runs off
        // the main thread, and the system delivers taps on a background one.
        let route = PushRoute(userInfo: ["kind": "question", "project": "alpha", "agent": "b1"])
        let answered = expectation(description: "the system is told the tap is handled")
        let onMain = Flag()

        DispatchQueue.global().async {
            PushRegistration.shared.took(route) {
                onMain.value = Thread.isMainThread
                answered.fulfill()
            }
        }
        await fulfillment(of: [answered], timeout: 5)

        XCTAssertTrue(onMain.value)
        let chat = await AppRouter.shared.chat
        XCTAssertEqual(chat, "b1", "the router has gone to the chat by the time the tap is answered")
        await MainActor.run { AppRouter.shared.reset() }
    }

    func testARouteCarriesTheAlertsTitle() {
        let content = UNMutableNotificationContent()
        content.title = "BJJ gi focus"
        content.userInfo = ["kind": "routine", "project": "vault", "agent": "c1", "routine": "cue", "run": "r-1"]

        XCTAssertEqual(PushRegistration.route(for: content)?.title, "BJJ gi focus")
    }

    func testAnApprovalThatNamesItsItemOpensThatItemsReview() throws {
        let named = try XCTUnwrap(PushRoute(userInfo: ["kind": "approval", "project": "alpha", "item": "fix-login"]))
        XCTAssertTrue(named.opensGate)
        XCTAssertEqual(named.item, "fix-login")
        XCTAssertFalse(named.opensChat)

        let bare = try XCTUnwrap(PushRoute(userInfo: ["kind": "approval", "project": "alpha", "item": ""]))
        XCTAssertFalse(bare.opensGate, "with no item it opens the project only")
    }

    func testTheGateARouteAsksForIsFoundByProjectAndItem() throws {
        let item = try JSONDecoder().decode(BacklogItem.self, from: Data(#"{"id":"fix-login"}"#.utf8))
        let gates = [NowViewModel.Gate(project: "beta", item: item), NowViewModel.Gate(project: "alpha", item: item)]
        XCTAssertEqual(NowViewModel.gate(item: "fix-login", project: "alpha", in: gates)?.project, "alpha")
        XCTAssertNil(NowViewModel.gate(item: "gone", project: "alpha", in: gates))
    }
}

private final class Flag: @unchecked Sendable {
    var value = false
}
