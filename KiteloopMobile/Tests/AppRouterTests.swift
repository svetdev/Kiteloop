import XCTest
@testable import KiteloopMobile

/// The router: a tap leads to exactly one page, whatever was up before.
@MainActor
final class AppRouterTests: XCTestCase {
    private func route(_ info: [String: String]) throws -> PushRoute {
        try XCTUnwrap(PushRoute(userInfo: info))
    }

    // MARK: - Where a route leads

    func testARouteLeadsToItsChatItsGateItsRunItsNoticeOrItsProject() throws {
        XCTAssertEqual(Destination(try route(["kind": "question", "project": "alpha", "agent": "b1"])),
                       .chat(project: "alpha", agent: "b1"))
        XCTAssertEqual(Destination(try route(["kind": "approval", "project": "alpha", "item": "fix-login"])),
                       .gate(project: "alpha", item: "fix-login"))
        let run = try route(["kind": "routine", "project": "alpha", "agent": "b1", "routine": "brief", "run": "r1"])
        XCTAssertEqual(Destination(run), .run(run))
        XCTAssertEqual(Destination(try route(["kind": "notice", "notice": "n1"])), .notice("n1"))
        XCTAssertEqual(Destination(try route(["kind": "approval", "project": "alpha"])), .project("alpha"))
    }

    // MARK: - A tap replaces

    func testAChatIsHomeItsProjectAndTheChatWhateverWasUp() {
        let router = AppRouter()
        router.tab = .settings
        router.go(.chat(project: "alpha", agent: "b1"))
        XCTAssertEqual(router.tab, .home)
        XCTAssertEqual(router.path.count, 2)
        XCTAssertEqual(router.project, "alpha")
        XCTAssertEqual(router.chat, "b1")
    }

    func testAnotherAgentsChatTakesTheFirstOnesPlaceAndNeverLandsOnIt() {
        let router = AppRouter()
        router.go(.chat(project: "alpha", agent: "b1"))
        router.go(.chat(project: "beta", agent: "c2"))
        XCTAssertEqual(router.path.count, 2, "Back leads to the project's page, then Home")
        XCTAssertEqual(router.project, "beta")
        XCTAssertEqual(router.chat, "c2")
    }

    func testAPagePushedOverAChatIsGoneWhenATapLeadsElsewhere() {
        let router = AppRouter()
        router.go(.chat(project: "alpha", agent: "b1"))
        router.path.append(FileRoute(path: "README.md"))
        router.go(.chat(project: "alpha", agent: "c2"))
        XCTAssertEqual(router.path.count, 2)
        XCTAssertEqual(router.chat, "c2")
    }

    func testAGateOrARunOpensOverTheProjectsPageAndClosesTheChat() throws {
        let router = AppRouter()
        router.go(.chat(project: "alpha", agent: "b1"))
        router.go(.gate(project: "alpha", item: "fix-login"))
        XCTAssertEqual(router.path.count, 1)
        XCTAssertNil(router.chat)
        XCTAssertEqual(router.over, .gate("fix-login"))

        let run = try route(["kind": "routine", "project": "alpha", "agent": "b1", "routine": "brief", "run": "r1"])
        router.go(.run(run))
        XCTAssertEqual(router.over, .run(run), "one thing is open over the page, not two")
    }

    func testANoticeOpensInTheInboxAndAProjectTapLeavesIt() {
        let router = AppRouter()
        router.go(.notice("n1"))
        XCTAssertEqual(router.tab, .inbox)
        XCTAssertEqual(router.notice, "n1")

        router.go(.project("alpha"))
        XCTAssertEqual(router.tab, .home)
        XCTAssertNil(router.notice, "the notice's sheet does not stay over Home")
    }

    // MARK: - Sheets close, the same page moves nothing

    func testGoingSomewhereClosesSheetsAndThePageAlreadyUpMovesNothing() {
        let router = AppRouter()
        router.go(.chat(project: "alpha", agent: "b1"))
        let moved = router.generation
        router.go(.chat(project: "alpha", agent: "b1"))
        XCTAssertEqual(router.generation, moved, "the chat already showing is left as it is")

        router.go(.project("alpha"))
        XCTAssertEqual(router.generation, moved + 1)
    }

    func testTheSameChatUnderAnotherPageIsBroughtBackToTheFront() {
        let router = AppRouter()
        router.go(.chat(project: "alpha", agent: "b1"))
        router.path.append(FileRoute(path: "README.md"))
        XCTAssertFalse(router.shows(.chat(project: "alpha", agent: "b1")))
        router.go(.chat(project: "alpha", agent: "b1"))
        XCTAssertEqual(router.path.count, 2)
    }

    // MARK: - Back

    func testBackFromAChatClosesItAndBackFromTheProjectLeavesNothingOpen() {
        let router = AppRouter()
        router.go(.chat(project: "alpha", agent: "b1"))
        router.path.removeLast()
        XCTAssertNil(router.chat)
        XCTAssertEqual(router.project, "alpha")

        router.over = .gate("fix-login")
        router.path.removeLast()
        XCTAssertNil(router.project)
        XCTAssertNil(router.over)
    }

    // MARK: - A form with changes

    func testATapIsHeldWhileAFormHasChangesAndFollowedOnceTheyAreDropped() {
        let router = AppRouter()
        router.hasUnsavedChanges = true
        router.go(.chat(project: "alpha", agent: "b1"))
        XCTAssertEqual(router.held, .chat(project: "alpha", agent: "b1"))
        XCTAssertEqual(router.path.count, 0, "nothing moves until the person answers")

        router.discardAndGo()
        XCTAssertNil(router.held)
        XCTAssertEqual(router.chat, "b1")
    }

    func testKeepingTheFormsChangesForgetsTheTap() {
        let router = AppRouter()
        router.hasUnsavedChanges = true
        router.go(.project("alpha"))
        router.stay()
        XCTAssertNil(router.held)
        XCTAssertEqual(router.path.count, 0)
        XCTAssertTrue(router.hasUnsavedChanges)
    }

    // MARK: - Another Mac

    func testSwitchingMacLeavesNoPageOfTheLastOnesUp() {
        let router = AppRouter()
        router.go(.chat(project: "alpha", agent: "b1"))
        router.reset()
        XCTAssertEqual(router.path.count, 0)
        XCTAssertNil(router.project)
        XCTAssertNil(router.chat)
        XCTAssertEqual(router.tab, .home)
    }
}
