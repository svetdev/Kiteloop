import XCTest
@testable import KiteloopMobile

/// The watch app: what the phone hands it, how a dictated message leaves the
/// wrist, and what the phone does with one relayed to it.
@MainActor
final class WatchLinkTests: XCTestCase {

    private let context = WatchContext(baseURL: "http://100.64.0.1:4517", token: "t", project: "vault",
                                       agents: [.init(id: "a1", name: "Coach"), .init(id: "a2", name: "Claude")])

    // MARK: - What crosses between phone and watch

    func testTheContextSurvivesTheTrip() {
        let arrived = WatchContext(context.dictionary)

        XCTAssertEqual(arrived, context)
        XCTAssertTrue(arrived.hasAgents)
        XCTAssertTrue(arrived.reachesMacDirectly)
    }

    func testAContextWithNothingInItOffersNothing() {
        let empty = WatchContext([:])
        let nameless = WatchContext(["project": "vault", "agents": [["id": "a1"], ["name": "no id"], ["id": ""]]])

        XCTAssertFalse(empty.hasAgents)
        XCTAssertFalse(empty.reachesMacDirectly)
        XCTAssertEqual(nameless.agents, [.init(id: "a1", name: "a1")], "an agent with no name goes by its id")
    }

    func testAMessageNamesItsAgentAndIsTrimmedOrIsNoMessage() {
        let message = WatchMessage(["project": "vault", "agent": "a1", "text": "  what should I drill?\n"])

        XCTAssertEqual(message, WatchMessage(project: "vault", agent: "a1", text: "what should I drill?"))
        XCTAssertEqual(message?.body as? [String: String],
                       ["project": "vault", "agent": "a1", "message": "what should I drill?"])
        XCTAssertNil(WatchMessage(["project": "vault", "agent": "a1", "text": "   "]))
        XCTAssertNil(WatchMessage(["project": "vault", "text": "hello"]))
        XCTAssertNil(WatchMessage(["agent": "a1", "text": "hello"]))
    }

    func testTheDirectRequestCarriesTheTokenAndTheMessage() throws {
        let request = try XCTUnwrap(WatchMessage(project: "vault", agent: "a1", text: "hi").request(to: context))

        XCTAssertEqual(request.url?.absoluteString, "http://100.64.0.1:4517/v1/agents/message")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t")
        let body = try XCTUnwrap(request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String])
        XCTAssertEqual(body["message"], "hi")
        XCTAssertNil(WatchMessage.problem(status: 200))
        XCTAssertEqual(WatchMessage.problem(status: 401), "The Mac answered 401.")
    }

    func testThePhoneIsTriedFirstThenTheMacThenTheQueue() {
        XCTAssertEqual(WatchRoute.order(phoneReachable: true, context: context), [.phone, .direct, .queued])
        XCTAssertEqual(WatchRoute.order(phoneReachable: false, context: context), [.direct, .queued])
        XCTAssertEqual(WatchRoute.order(phoneReachable: false, context: WatchContext(project: "vault")), [.queued])
        XCTAssertEqual(WatchRoute.phone.confirmation(agent: "Coach"), "Sent to Coach. The reply arrives as a notification.")
        XCTAssertEqual(WatchRoute.queued.confirmation(agent: "Coach"),
                       "Queued. It is sent to Coach when the iPhone is next in reach.")
    }

    func testThePhonesAnswerSaysWhetherItWasDelivered() {
        XCTAssertNil(WatchReply.problem(in: WatchReply.sent))
        XCTAssertEqual(WatchReply.problem(in: WatchReply.failed("Project not open")), "Project not open")
        XCTAssertEqual(WatchReply.problem(in: [:]), "The phone did not confirm it.")
    }

    // MARK: - The phone's end

    func testARelayedMessageWithNowhereToGoIsAnsweredWithWhy() async {
        let payload = WatchMessage(project: "vault", agent: "a1", text: "hi").dictionary

        let unpaired = await WatchLink.deliver(payload, client: nil)
        let empty = await WatchLink.deliver(["text": ""], client: nil)
        let unreachable = await WatchLink.deliver(payload, client: ControlClient(baseURL: "http://127.0.0.1:1", token: "t"))

        XCTAssertEqual(WatchReply.problem(in: unpaired), "The iPhone is not paired with a Mac.")
        XCTAssertEqual(WatchReply.problem(in: empty), "The watch sent nothing to deliver.")
        XCTAssertNotNil(WatchReply.problem(in: unreachable))
    }

    // MARK: - The watch's end

    private func model(phone: String?? = nil, direct: String?? = nil) -> (WatchModel, () -> [String]) {
        let model = WatchModel()
        var left: [String] = []
        model.adopt(context)
        model.phoneReachable = { phone != nil }
        model.viaPhone = { _ in left.append("phone"); return phone ?? nil }
        model.direct = { _, _ in left.append("direct"); return direct ?? nil }
        model.queue = { _ in left.append("queued") }
        return (model, { left })
    }

    func testAMessageLeavesThroughThePhoneWhenItIsInReach() async {
        let (model, left) = model(phone: .some(nil))
        model.draft = "what should I drill?"

        await model.send()

        XCTAssertEqual(left(), ["phone"])
        XCTAssertEqual(model.phase, .done("Sent to Coach. The reply arrives as a notification."))
        XCTAssertEqual(model.draft, "", "what was sent is cleared")
    }

    func testWithThePhoneOutOfReachItGoesStraightToTheMac() async {
        let (model, left) = model(direct: .some(nil))
        model.agent = "a2"
        model.draft = "status?"

        await model.send()

        XCTAssertEqual(left(), ["direct"])
        XCTAssertEqual(model.phase, .done("Sent to Claude. The reply arrives as a notification."))
    }

    func testWhenNeitherAnswersItIsQueuedForThePhone() async {
        let (model, left) = model(phone: .some("The phone did not confirm it."), direct: .some("offline"))
        model.draft = "remember the gi"

        await model.send()

        XCTAssertEqual(left(), ["phone", "direct", "queued"])
        XCTAssertEqual(model.phase, .done("Queued. It is sent to Coach when the iPhone is next in reach."))
    }

    func testNothingIsSentWithoutWordsAndAnAgentThatLeftFallsBackToTheFirst() async {
        let (model, left) = model(phone: .some(nil))
        model.draft = "   "
        await model.send()
        XCTAssertEqual(left(), [])
        XCTAssertEqual(model.phase, .idle)

        model.agent = "gone"
        XCTAssertEqual(model.selected?.name, "Coach")
        model.adopt(WatchContext(project: "vault", agents: [.init(id: "a2", name: "Claude")]))
        XCTAssertEqual(model.agent, "a2", "the agent picked is one the project still has")
    }
}
