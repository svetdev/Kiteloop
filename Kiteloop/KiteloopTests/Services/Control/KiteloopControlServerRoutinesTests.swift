import KiteloopCore
import XCTest
@testable import Kiteloop

/// The `/v1/routines` endpoints, in process, and the way a routine reaches the
/// agent it names: a real project, a scripted runtime.
@MainActor
final class KiteloopControlServerRoutinesTests: XCTestCase {

    private var tempDir: URL!
    private var registry: ControlSessionRegistry!
    private var server: KiteloopControlServer!
    private var routines: RoutineRunner!
    private var runtime: MockAgentRuntime!
    private var hooks: RoutineHooks!
    private var scopedTokens: ControlScopedTokens!
    private let token = "routines-token"

    override func setUp() async throws {
        tempDir = try makeTemporaryDirectory(prefix: "control-routines")
        registry = ControlSessionRegistry()
        runtime = MockAgentRuntime()
        hooks = RoutineHooks(url: tempDir.appendingPathComponent("routine-hooks.json"))
        scopedTokens = ControlScopedTokens(url: tempDir.appendingPathComponent("scoped-tokens.json"))
        server = KiteloopControlServer(registry: registry, token: token, scopedTokens: scopedTokens,
                                       routineHooks: hooks)
        routines = RoutineRunner(store: RoutineStore(directory: tempDir.appendingPathComponent("home")))
        routines.agent = { [unowned self] in self.server.routineAgent(for: $0) }
        routines.start()
        server.routines = routines
    }

    private let brief: [String: Any] = ["name": "Morning brief", "project": "vault", "agent": "Chief",
                                        "prompt": "Write the brief.", "trigger": ["at": "07:00"]]

    // MARK: - Writing and reading

    func testARoutineIsKeptOffAndListedWithWhenItNextFalls() async throws {
        let put = await send("PUT", "/v1/routines/brief", brief)
        XCTAssertEqual(put.status, 200)
        let kept = try XCTUnwrap(json(put)["routine"] as? [String: Any])
        XCTAssertEqual(kept["armed"] as? Bool, false)
        XCTAssertEqual(kept["when"] as? String, "Daily at 07:00")
        XCTAssertNotNil(kept["next"] as? String)
        XCTAssertTrue(kept["lastRun"] is NSNull)

        let listed = json(await send("GET", "/v1/routines"))["routines"] as? [[String: Any]]
        XCTAssertEqual(listed?.map { $0["id"] as? String }, ["brief"])
        let other = json(await send("GET", "/v1/routines", query: ["project": "elsewhere"]))["routines"] as? [[String: Any]]
        XCTAssertEqual(other?.count, 0)
    }

    func testABodyThatCannotBeARoutineIs400NamingEveryProblem() async {
        let response = await send("PUT", "/v1/routines/brief", ["project": "vault", "trigger": ["at": "7"]])

        XCTAssertEqual(response.status, 400)
        XCTAssertEqual(json(response)["error"] as? String,
                       "\"agent\" is required; \"prompt\" is required; \"at\" is a time of day as HH:mm")
    }

    func testReplacingARoutineKeepsItArmed() async throws {
        var armed = brief
        armed["armed"] = true
        _ = await send("PUT", "/v1/routines/brief", armed)

        var reworded = brief
        reworded["prompt"] = "Shorter."
        let response = await send("PUT", "/v1/routines/brief", reworded)

        let kept = try XCTUnwrap(json(response)["routine"] as? [String: Any])
        XCTAssertEqual(kept["armed"] as? Bool, true)
        XCTAssertEqual(kept["prompt"] as? String, "Shorter.")
    }

    func testEveryRoutineIsListedWithItsConversationAndAFreshOneIsKept() async throws {
        _ = await send("PUT", "/v1/routines/brief", brief)
        var fresh = brief
        fresh["conversation"] = "fresh"
        _ = await send("PUT", "/v1/routines/daily", fresh)

        let list = await send("GET", "/v1/routines")
        let listed = try XCTUnwrap(json(list)["routines"] as? [[String: Any]])
        let byID = Dictionary(uniqueKeysWithValues: listed.map { ($0["id"] as? String ?? "", $0["conversation"] as? String) })
        XCTAssertEqual(byID, ["brief": "continues", "daily": "fresh"])

        var unknown = brief
        unknown["conversation"] = "sometimes"
        let refused = await send("PUT", "/v1/routines/brief", unknown)
        XCTAssertEqual(refused.status, 400)
        XCTAssertEqual(json(refused)["error"] as? String, "\"conversation\" is \"continues\" or \"fresh\"")
    }

    func testARoutinesBudgetIsSetReadBackKeptAndCleared() async throws {
        var capped = brief
        capped["budget"] = ["ceilingUSD": 5, "period": "month"]
        let set = await send("PUT", "/v1/routines/brief", capped)
        let budget = try XCTUnwrap((json(set)["routine"] as? [String: Any])?["budget"] as? [String: Any])
        XCTAssertEqual(budget["ceilingUSD"] as? Double, 5)
        XCTAssertEqual(budget["period"] as? String, "month")
        XCTAssertEqual(budget["consequence"] as? String, "refuse")

        _ = await send("PUT", "/v1/routines/brief", brief)
        let list = await send("GET", "/v1/routines")
        let listed = try XCTUnwrap((json(list)["routines"] as? [[String: Any]])?.first)
        XCTAssertEqual((listed["budget"] as? [String: Any])?["ceilingUSD"] as? Double, 5, "a silent body keeps it")

        var asking = brief
        asking["budget"] = ["ceilingUSD": 5, "consequence": "ask"]
        let refused = await send("PUT", "/v1/routines/brief", asking)
        XCTAssertEqual(refused.status, 400)

        var cleared = brief
        cleared["budget"] = NSNull()
        let after = await send("PUT", "/v1/routines/brief", cleared)
        XCTAssertNil(try XCTUnwrap(json(after)["routine"] as? [String: Any])["budget"])
    }

    func testDeletingRemovesItAndASecondDeleteIs404() async {
        _ = await send("PUT", "/v1/routines/brief", brief)

        let removed = await send("DELETE", "/v1/routines/brief")
        let again = await send("DELETE", "/v1/routines/brief")

        XCTAssertEqual(removed.status, 200)
        XCTAssertEqual(json(removed)["removed"] as? String, "brief")
        XCTAssertEqual(again.status, 404)
        XCTAssertEqual(routines.routines, [])
    }

    func testARoutinesFileThatCannotBeWrittenIs500() async throws {
        let blocked = tempDir.appendingPathComponent("blocked")
        try Data().write(to: blocked)
        let stuck = RoutineRunner(store: RoutineStore(directory: blocked))
        server.routines = stuck

        let response = await send("PUT", "/v1/routines/brief", brief)

        XCTAssertEqual(response.status, 500)
        XCTAssertTrue((json(response)["error"] as? String ?? "").hasPrefix("The routines file could not be written"))
    }

    func testAServerWithNoRoutinesAnswers503() async {
        server.routines = nil

        let response = await send("GET", "/v1/routines")

        XCTAssertEqual(response.status, 503)
    }

    // MARK: - Running

    func testRunNowSendsThePromptToTheAgentAndTheLedgerSaysHowItWent() async throws {
        let session = try registerProject(named: "vault")
        let agentID = addAgent(named: "Chief", to: session)
        runtime.events = [.assistantText("Three things today."), .result(Self.done("Three things today."))]
        _ = await send("PUT", "/v1/routines/brief", brief)

        let started = await send("POST", "/v1/routines/brief/run")
        XCTAssertEqual(started.status, 202)
        try await eventually("the turn ended") { self.routines.lastRun(of: "brief")?.finishedAt != nil }

        let chat = try XCTUnwrap(session.chatViewModels[agentID])
        XCTAssertTrue(chat.messages.contains { message in
            if case .text(let text) = message.content { return text == "Write the brief." }
            return false
        }, "the prompt went into the agent's chat")
        let ledger = await send("GET", "/v1/routines/runs", query: ["routine": "brief"])
        let runs = try XCTUnwrap(json(ledger)["runs"] as? [[String: Any]])
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?["outcome"] as? String, "started")
        XCTAssertEqual(runs.first?["reply"] as? String, "Three things today.")
        XCTAssertEqual(runs.first?["costUSD"] as? Double, 0.01)
        let none = json(await send("GET", "/v1/routines/runs", query: ["routine": "other"]))["runs"] as? [[String: Any]]
        XCTAssertEqual(none?.count, 0)
    }

    /// A routine's turn is one ledger row, the routine's — the chat it ran in
    /// writes none of its own, so the turn is not counted twice.
    func testARoutineTurnIsOneSpendRowTheRoutines() async throws {
        let spend = SpendLedger(url: tempDir.appendingPathComponent("spend-ledger.jsonl"))
        let daily = DailySpendLedger(storageURL: tempDir.appendingPathComponent("spend.json"), spendLedger: spend)
        routines.charge = { cost, folder, attribution in
            daily.charge(costUSD: cost, project: folder.path(percentEncoded: false), attribution: attribution)
        }
        let session = try registerProject(named: "vault", spendLedger: spend)
        let agentID = addAgent(named: "Chief", to: session)
        runtime.events = [.assistantText("Done."), .result(Self.done("Done."))]
        _ = await send("PUT", "/v1/routines/brief", brief)

        _ = await send("POST", "/v1/routines/brief/run")
        try await eventually("the turn ended") { self.routines.lastRun(of: "brief")?.finishedAt != nil }

        let rows = spend.rows()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.source, .routine)
        XCTAssertEqual(rows.first?.routine, "brief")
        XCTAssertEqual(rows.first?.agent, agentID)
        XCTAssertEqual(rows.first?.costUSD, 0.01)
        XCTAssertEqual(rows.first?.project, session.project.rootURL.path(percentEncoded: false))
    }

    func testRunNowForAnIdNobodyHasIs404() async {
        let response = await send("POST", "/v1/routines/nobody/run")

        XCTAssertEqual(response.status, 404)
    }

    // MARK: - Webhooks

    func testAHookWithItsSecretSendsThePromptAndTheBodyAndTheRunNamesTheHook() async throws {
        let session = try registerProject(named: "vault")
        let agentID = addAgent(named: "Chief", to: session)
        runtime.events = [.assistantText("On it."), .result(Self.done("On it."))]
        _ = await send("PUT", "/v1/routines/brief", brief)
        let secret = try await mintHook("deploys", routine: "brief")

        let fired = await fire("deploys", secret: secret, body: Data("deploy 42 finished".utf8))

        XCTAssertEqual(fired.status, 202)
        XCTAssertEqual(json(fired)["routine"] as? String, "brief")
        XCTAssertEqual(json(fired)["hook"] as? String, "deploys")
        try await eventually("the turn ended") { self.routines.lastRun(of: "brief")?.finishedAt != nil }
        let run = try XCTUnwrap(routines.lastRun(of: "brief"))
        XCTAssertEqual(run.outcome, .started)
        XCTAssertEqual(run.hook, "deploys")
        let chat = try XCTUnwrap(session.chatViewModels[agentID])
        XCTAssertTrue(chat.messages.contains { message in
            if case .text(let text) = message.content {
                return text.contains("Write the brief.") && text.contains("deploy 42 finished")
            }
            return false
        }, "the prompt and the body went into the agent's chat")
        let ledger = json(await send("GET", "/v1/routines/runs", query: ["routine": "brief"]))["runs"] as? [[String: Any]]
        XCTAssertEqual(ledger?.first?["hook"] as? String, "deploys")
    }

    func testAWrongMissingOrUnknownSecretIsOneAndTheSame401() async throws {
        _ = await send("PUT", "/v1/routines/brief", brief)
        _ = await send("PUT", "/v1/routines/triage", brief)
        let secret = try await mintHook("deploys", routine: "brief")
        let otherSecret = try await mintHook("alerts", routine: "triage")

        let wrong = await fire("deploys", secret: "not-the-secret")
        let missing = await request("POST", "/v1/hooks/deploys", headers: [:])
        let unknown = await fire("nobody", secret: secret)
        let crossed = await fire("deploys", secret: otherSecret)

        for response in [wrong, missing, unknown, crossed] {
            XCTAssertEqual(response.status, 401)
            XCTAssertEqual(response.body, wrong.body, "every refusal reads the same, so names do not leak")
        }
        XCTAssertEqual(routines.runs, [], "nothing fired")
    }

    func testAHookSecretOpensNoOtherRoute() async throws {
        _ = await send("PUT", "/v1/routines/brief", brief)
        let secret = try await mintHook("deploys", routine: "brief")

        let asHeader = await request("GET", "/v1/routines", headers: ["x-kiteloop-hook-secret": secret])
        let asBearer = await request("GET", "/v1/routines", headers: ["authorization": "Bearer \(secret)"])
        let minting = await request("POST", "/v1/hooks", headers: ["x-kiteloop-hook-secret": secret],
                                    body: Data(#"{"name":"more","routine":"brief"}"#.utf8))

        XCTAssertEqual(asHeader.status, 401)
        XCTAssertEqual(asBearer.status, 401)
        XCTAssertEqual(minting.status, 401)
    }

    func testOnlyTheControlTokenMintsAndRevokesHooks() async throws {
        _ = await send("PUT", "/v1/routines/brief", brief)
        let secret = try await mintHook("deploys", routine: "brief")
        let mintBody = Data(#"{"name":"more","routine":"brief"}"#.utf8)

        for scope in ControlScope.allCases {
            let scoped = scopedTokens.mint(name: scope.rawValue, scope: scope).token
            let bearer = ["authorization": "Bearer \(scoped)"]
            let minted = await request("POST", "/v1/hooks", headers: bearer, body: mintBody)
            let revoked = await request("DELETE", "/v1/hooks/deploys", headers: bearer)
            XCTAssertEqual(minted.status, 403, "a \(scope.rawValue) token minted a hook")
            XCTAssertEqual(revoked.status, 403, "a \(scope.rawValue) token revoked a hook")
        }
        XCTAssertEqual(hooks.hooks.map(\.name), ["deploys"])

        let revoked = await send("DELETE", "/v1/hooks/deploys")
        XCTAssertEqual(revoked.status, 200)
        XCTAssertEqual(json(revoked)["revoked"] as? String, "deploys")
        let again = await send("DELETE", "/v1/hooks/deploys")
        XCTAssertEqual(again.status, 404)
        let afterRevoke = await fire("deploys", secret: secret)
        XCTAssertEqual(afterRevoke.status, 401, "a revoked secret fires nothing")
    }

    func testMintingForAnUnknownRoutineOrWithABadNameIs400() async {
        _ = await send("PUT", "/v1/routines/brief", brief)

        let unknown = await send("POST", "/v1/hooks", ["name": "deploys", "routine": "nobody"])
        let badName = await send("POST", "/v1/hooks", ["name": "Not Valid", "routine": "brief"])

        XCTAssertEqual(unknown.status, 400)
        XCTAssertEqual(json(unknown)["error"] as? String, "No routine 'nobody'")
        XCTAssertEqual(badName.status, 400)
        XCTAssertEqual(hooks.hooks, [])
    }

    func testABodyOver64KBIs413AndSendsNothing() async throws {
        _ = await send("PUT", "/v1/routines/brief", brief)
        let secret = try await mintHook("deploys", routine: "brief")

        let response = await fire("deploys", secret: secret, body: Data(repeating: 0x61, count: 64 * 1024 + 1))

        XCTAssertEqual(response.status, 413)
        XCTAssertEqual(routines.runs, [])
    }

    func testAHookWhoseRoutineWasDeletedIs404() async throws {
        _ = await send("PUT", "/v1/routines/brief", brief)
        let secret = try await mintHook("deploys", routine: "brief")
        _ = await send("DELETE", "/v1/routines/brief")

        let response = await fire("deploys", secret: secret)

        XCTAssertEqual(response.status, 404)
    }

    func testADeliveryItsSenderRepeatsFiresOnceAndTheRepeatSaysSo() async throws {
        let session = try registerProject(named: "vault")
        addAgent(named: "Chief", to: session)
        runtime.events = [.assistantText("On it."), .result(Self.done("On it."))]
        _ = await send("PUT", "/v1/routines/brief", brief)
        let secret = try await mintHook("deploys", routine: "brief")
        let headers = ["x-kiteloop-hook-secret": secret, "x-github-delivery": "d-1"]

        let first = await request("POST", "/v1/hooks/deploys", headers: headers)
        try await eventually("the turn ended") { self.routines.lastRun(of: "brief")?.finishedAt != nil }
        let again = await request("POST", "/v1/hooks/deploys", headers: headers)

        XCTAssertEqual(first.status, 202)
        XCTAssertNil(json(first)["duplicate"])
        XCTAssertEqual(again.status, 200)
        XCTAssertEqual(json(again)["duplicate"] as? Bool, true)
        XCTAssertEqual(routines.runs.count, 1)
    }

    func testADeliveryForAProjectThatIsNotOpenWaitsForIt() async throws {
        _ = await send("PUT", "/v1/routines/brief", brief)
        let secret = try await mintHook("deploys", routine: "brief")

        let fired = await fire("deploys", secret: secret, body: Data("deploy 42 finished".utf8))

        XCTAssertEqual(fired.status, 202)
        XCTAssertEqual(routines.lastRun(of: "brief")?.outcome, .waiting)
        let session = try registerProject(named: "vault")
        let agentID = addAgent(named: "Chief", to: session)
        runtime.events = [.assistantText("On it."), .result(Self.done("On it."))]
        routines.look()
        try await eventually("the turn ended") { self.routines.lastRun(of: "brief")?.finishedAt != nil }
        let chat = try XCTUnwrap(session.chatViewModels[agentID])
        XCTAssertTrue(chat.messages.contains { message in
            if case .text(let text) = message.content { return text.contains("deploy 42 finished") }
            return false
        }, "the body that waited went into the agent's chat")
    }

    // MARK: - Rehearsing

    func testARehearsalSaysWhatWouldBeSentAndStartsNoTurn() async throws {
        let session = try registerProject(named: "vault")
        let agentID = addAgent(named: "Chief", to: session)
        var quiet = brief
        quiet["notify"] = "quiet"
        _ = await send("PUT", "/v1/routines/brief", quiet)

        let response = await send("POST", "/v1/routines/brief/rehearse")

        XCTAssertEqual(response.status, 200)
        let rehearsal = json(response)
        XCTAssertEqual(rehearsal["wouldSend"] as? Bool, true)
        XCTAssertEqual(rehearsal["verdict"] as? String, "Would send, once it is armed")
        XCTAssertEqual(rehearsal["text"] as? String, "Write the brief.\n\n" + RoutineQuiet.instruction)
        XCTAssertEqual(session.chatViewModels[agentID]?.messages.count ?? 0, 0)
        XCTAssertEqual(routines.runs, [])
        let missing = await send("POST", "/v1/routines/nobody/rehearse")
        XCTAssertEqual(missing.status, 404)
    }

    func testARehearsalOfARoutineWhoseProjectIsNotOpenSaysSo() async throws {
        _ = await send("PUT", "/v1/routines/brief", brief)

        let rehearsal = json(await send("POST", "/v1/routines/brief/rehearse"))

        XCTAssertEqual(rehearsal["wouldSend"] as? Bool, false)
        XCTAssertEqual(rehearsal["why"] as? String, "project not open in Kiteloop: vault")
        XCTAssertNil(rehearsal["text"])
    }

    // MARK: - Follow-ups and quiet runs

    func testAFollowUpAnAgentSetsInARoutinesTurnIsListedAndCanBeTakenBack() async throws {
        let session = try registerProject(named: "vault")
        addAgent(named: "Chief", to: session)
        runtime.events = [
            .mcpToolCall(.init(requestID: "mcp-1", toolName: "follow_up",
                               input: #"{"in_minutes": 25, "note": "Check staging stayed green."}"#)),
            .assistantText("Deployed; I will look again."), .result(Self.done("Deployed; I will look again."))]
        _ = await send("PUT", "/v1/routines/brief", brief)

        _ = await send("POST", "/v1/routines/brief/run")
        try await eventually("the turn ended") { self.routines.lastRun(of: "brief")?.finishedAt != nil }

        XCTAssertEqual(runtime.mcpToolResults.last?.hasPrefix("Follow-up set."), true, runtime.mcpToolResults.last ?? "")
        let listing = json(await send("GET", "/v1/routines"))["routines"] as? [[String: Any]]
        let listed = try XCTUnwrap(listing?.first)
        let followUps = try XCTUnwrap(listed["followUps"] as? [[String: Any]])
        XCTAssertEqual(followUps.map { $0["note"] as? String }, ["Check staging stayed green."])
        let id = try XCTUnwrap(followUps.first?["id"] as? String)

        let cancelled = await send("DELETE", "/v1/routines/followups/\(id)")
        let again = await send("DELETE", "/v1/routines/followups/\(id)")

        XCTAssertEqual(cancelled.status, 200)
        XCTAssertEqual(json(cancelled)["cancelled"] as? String, id)
        XCTAssertEqual(again.status, 404)
        XCTAssertEqual(routines.followUps, [])
    }

    func testAFollowUpOutsideARoutinesTurnIsRefusedAndNothingIsSet() async throws {
        let session = try registerProject(named: "vault")
        let agentID = addAgent(named: "Chief", to: session)
        runtime.events = [
            .mcpToolCall(.init(requestID: "mcp-1", toolName: "follow_up",
                               input: #"{"in_minutes": 25, "note": "Check staging stayed green."}"#)),
            .result(Self.done("Done."))]
        try await session.orchestrator.startAgent(agentID, cwd: session.project.rootURL)

        let chat = session.chatViewModel(for: agentID)
        chat.inputText = "deploy it"
        await chat.send()

        XCTAssertEqual(runtime.mcpToolResults.last, ChatViewModel.noFollowUpHere)
        XCTAssertEqual(routines.followUps, [])
    }

    func testOnlyAnAgentGivenTheToolIsOfferedIt() {
        func agent(_ tools: [String]) -> Agent {
            Agent(name: "Chief", model: "sonnet", systemPrompt: "", tools: tools, denied: [], permissionMode: "default")
        }

        let alwaysOn = KiteloopToolSchemas.alwaysOnToolNames
        let offered = { (tools: [String]) in
            KiteloopToolSchemas.schemasForAgent(agent(tools)).map(\.name).filter { !alwaysOn.contains($0) }
        }
        XCTAssertEqual(offered(["Read", "follow_up"]), ["follow_up"])
        XCTAssertEqual(offered(["Read", "ask_human"]), ["ask_human"])
        XCTAssertEqual(ToolAppearance.icon(for: "follow_up"), "alarm")
    }

    func testANotifyChoiceIsKeptListedAndRefusedWhenItIsNoChoice() async throws {
        var digest = brief
        digest["notify"] = "digest"
        let kept = json(await send("PUT", "/v1/routines/brief", digest))["routine"] as? [String: Any]
        let silent = json(await send("PUT", "/v1/routines/brief", brief))["routine"] as? [String: Any]
        _ = await send("PUT", "/v1/routines/plain", brief)
        digest["notify"] = "loudly"
        let refused = await send("PUT", "/v1/routines/other", digest)

        XCTAssertEqual(kept?["notify"] as? String, "digest")
        XCTAssertEqual(silent?["notify"] as? String, "digest", "a body that does not say keeps the choice")
        XCTAssertEqual(routines.routines.last?.json["notify"] as? String, "each")
        XCTAssertEqual(refused.status, 400)
        XCTAssertEqual(json(refused)["error"] as? String, "\"notify\" is \"each\", \"quiet\" or \"digest\"")
    }

    // MARK: - Reaching the agent

    func testWhatStandsBetweenARoutineAndItsAgentIsNamed() async throws {
        let routine = Routine(id: "brief", name: "Brief", project: "vault", agent: "Chief", prompt: "x",
                              trigger: .init(at: "07:00"))
        XCTAssertEqual(refusal(routine), "project not open in Kiteloop: vault")

        let session = try registerProject(named: "vault")
        XCTAssertEqual(refusal(routine), "no agent 'Chief' in vault")

        addAgent(named: "Chief", to: session)
        XCTAssertNil(refusal(routine))

        _ = await server.fleet.quiesce()
        XCTAssertEqual(refusal(routine), "the fleet is being held for a restart")
    }

    func testTheDaysBudgetRefusesARoutineOnceItIsSpent() throws {
        let folder = try registerProject(named: "vault").project.rootURL
        let ledger = DailySpendLedger(storageURL: tempDir.appendingPathComponent("spend.json"))

        XCTAssertNil(server.routineBudgetRefusal(folder: folder, ledger: ledger, portfolioBudgetUSD: 5))
        ledger.charge(costUSD: 6, project: folder.path(percentEncoded: false))

        XCTAssertEqual(server.routineBudgetRefusal(folder: folder, ledger: ledger, portfolioBudgetUSD: 5),
                       "daily budget $5.00 exhausted ($6.00 spent today)")
        XCTAssertNil(server.routineBudgetRefusal(folder: folder, ledger: ledger, portfolioBudgetUSD: nil))
    }

    // MARK: - Helpers

    private func refusal(_ routine: Routine) -> String? {
        guard case .failure(let refusal) = server.routineAgent(for: routine) else { return nil }
        return refusal.reason
    }

    private func send(_ method: String, _ path: String, _ body: [String: Any] = [:],
                      query: [String: String] = [:]) async -> HTTPServer.Response {
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        return await server.handle(HTTPServer.Request(method: method, path: path, query: query,
                                                      headers: ["authorization": "Bearer \(token)"], body: data))
    }

    private func request(_ method: String, _ path: String, headers: [String: String],
                         body: Data = Data()) async -> HTTPServer.Response {
        await server.handle(HTTPServer.Request(method: method, path: path, query: [:], headers: headers, body: body))
    }

    private func fire(_ name: String, secret: String, body: Data = Data()) async -> HTTPServer.Response {
        await request("POST", "/v1/hooks/\(name)", headers: ["x-kiteloop-hook-secret": secret], body: body)
    }

    /// Mints a hook with the control token and returns its secret.
    private func mintHook(_ name: String, routine: String) async throws -> String {
        let minted = await send("POST", "/v1/hooks", ["name": name, "routine": routine])
        XCTAssertEqual(minted.status, 200)
        XCTAssertEqual(json(minted)["routine"] as? String, routine)
        return try XCTUnwrap(json(minted)["secret"] as? String)
    }

    private func json(_ response: HTTPServer.Response) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:]
    }

    private static func done(_ text: String) -> StreamEvent.ResultPayload {
        .init(text: text, costUSD: 0.01, durationMs: 500, inputTokens: 100, outputTokens: 50,
              cacheCreationInputTokens: 0, cacheReadInputTokens: 0, sessionID: "s1", permissionDenials: [])
    }

    @discardableResult
    private func registerProject(named name: String, spendLedger: SpendLedger? = nil) throws -> ProjectSession {
        let root = tempDir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let rootURL = URL(fileURLWithPath: root.path(percentEncoded: false), isDirectory: false)
        let project = KiteloopProject(rootURL: rootURL)
        try project.ensureDirectoryExists()
        let eventBus = EventBus(eventsURL: project.eventsURL)
        let orchestrator = Orchestrator(
            runtime: runtime, eventBus: eventBus,
            subscriptionEngine: SubscriptionEngine(eventBus: eventBus),
            memoryManager: MemoryManager(project: project))
        let session = ProjectSession(
            project: project, projectURL: rootURL, orchestrator: orchestrator,
            sessionStore: SessionStore(projectDir: rootURL),
            knowledgeStore: AgentKnowledgeStore(baseURL: project.knowledgeURL),
            knowledgeIndex: KnowledgeIndex(baseURL: project.knowledgeURL),
            context: ProjectSessionContext(
                runtimeFactory: { [runtime] in runtime! },
                agentCatalogStore: AgentCatalogStore(storageURL: tempDir.appendingPathComponent("catalog.json")),
                packageResolver: nil,
                globalConfigStore: GlobalConfigStore(storageURL: tempDir.appendingPathComponent("global.json")),
                orgManifestLoader: OrgManifestLoader(),
                repoCloneService: RepoCloneService(),
                spendLedger: spendLedger))
        registry.register(session: session, autopilot: BacklogAutopilot())
        return session
    }

    @discardableResult
    private func addAgent(named name: String, to projectSession: ProjectSession) -> String {
        let agent = Agent(name: name, model: "sonnet", systemPrompt: "", tools: [], denied: [],
                          permissionMode: "acceptEdits")
        projectSession.orchestrator.addAgent(agent)
        return agent.id
    }
}
