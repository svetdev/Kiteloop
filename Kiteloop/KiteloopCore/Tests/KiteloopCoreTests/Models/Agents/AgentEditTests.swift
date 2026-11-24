import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents

/// Which runtime an agent runs on, what it may be called, and an edit to it:
/// what a request may ask for, and what applying it changes.
final class AgentEditTests: XCTestCase {

    private func agent(_ name: String = "Coder", model: String = "sonnet", id: String = "a") -> Agent {
        Agent(id: id, name: name, model: model, systemPrompt: "Write code.", tools: ["Read"], denied: [],
              permissionMode: "default", state: .idle)
    }

    private func parse(_ json: [String: Any]) -> Result<AgentEdit, AgentEdit.Refusal> { AgentEdit.parse(json) }

    private func refusal(_ json: [String: Any]) -> String? {
        guard case .failure(let refusal) = parse(json) else { return nil }
        return refusal.reason
    }

    // MARK: - The agent

    func testAnAgentRunsOnTheRuntimeItNamesOrTheOneItsModelImplies() {
        var named = agent(model: "llama3.1")
        named.runtimeKind = "claude"

        XCTAssertEqual(named.resolvedRuntimeKind, .claude, "the kind it names wins over its model")
        XCTAssertEqual(agent(model: "qwen2.5-coder:7b").resolvedRuntimeKind, .ollama)
        XCTAssertEqual(agent(model: "copilot").resolvedRuntimeKind, .copilot)
        XCTAssertEqual(agent(model: "copilot-gpt-4o").resolvedRuntimeKind, .copilot)
        XCTAssertEqual(agent(model: "sonnet").resolvedRuntimeKind, .claude)
    }

    func testAnAgentMadeWithoutAnIDGetsOneAndStartsIdle() {
        let first = Agent(name: "Reviewer", model: "opus", systemPrompt: "", tools: [], denied: [], permissionMode: "plan")
        let second = Agent(name: "Reviewer", model: "opus", systemPrompt: "", tools: [], denied: [], permissionMode: "plan")

        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.state, .idle)
        XCTAssertFalse(first.isAside)
        XCTAssertEqual(Agent.defaultCoder.permissionMode, "acceptEdits")
    }

    func testAProjectThatNamesNoModeStartsItsAgentsInTheDefault() {
        XCTAssertEqual(Agent.initialPermissionMode(projectConfig: nil), Agent.defaultPermissionMode)
        XCTAssertEqual(Agent.initialPermissionMode(forProjectAt: nil), "auto")
        XCTAssertTrue(Agent.permissionModes.contains(Agent.defaultPermissionMode))
    }

    func testANameMustBeThereAndNotAnotherAgents() {
        let team = [agent("Coder", id: "a"), agent("Reviewer", id: "b")]

        XCTAssertEqual(Agent.nameRefusal("   ", agentID: "a", agents: team), "A name is required.")
        XCTAssertEqual(Agent.nameRefusal(" reviewer ", agentID: "a", agents: team),
                       "Another agent is already named \u{201C}reviewer\u{201D}.")
        XCTAssertNil(Agent.nameRefusal("Coder", agentID: "a", agents: team), "its own name is not taken")
        XCTAssertNil(Agent.nameRefusal("Planner", agentID: "a", agents: team))
    }

    // MARK: - What an edit may ask for

    func testAFieldOfTheWrongTypeIsRefusedByName() {
        XCTAssertEqual(refusal(["model": 4]), "\"model\" must be a string")
        XCTAssertEqual(refusal(["tools": "Read"]), "\"tools\" must be an array of strings")
        XCTAssertEqual(refusal(["effort": "extreme"]), "\"effort\" must be one of: low, medium, high, xhigh, max")
        XCTAssertEqual(refusal(["thinking": 1]), "\"thinking\" must be true or false")
        XCTAssertEqual(refusal(["thinkingBudget": 0]), "\"thinkingBudget\" must be a whole number of tokens above zero")
        XCTAssertEqual(refusal(["thinkingBudget": 1.5]), "\"thinkingBudget\" must be a whole number of tokens above zero")
        XCTAssertEqual(refusal(["maxBudgetUSD": -1]), "\"maxBudgetUSD\" must be a number above zero, or null for no ceiling")
        XCTAssertEqual(refusal(["budget": "lots"]), "\"budget\" is an object, or null to clear it")
    }

    func testAnEditThatNamesNothingIsRefused() {
        XCTAssertEqual(refusal(["unknown": true])?.hasPrefix("Body must include at least one of: name, model"), true)
    }

    func testAnEditCarriesOnlyWhatItNames() throws {
        let edit = try parse(["name": "  Planner ", "skills": ["plan"], "thinkingBudget": 2000,
                              "maxBudgetUSD": NSNull(), "budget": NSNull()]).get()

        XCTAssertEqual(edit.name, "Planner")
        XCTAssertEqual(edit.skills, ["plan"])
        XCTAssertEqual(edit.thinkingBudget, 2000)
        XCTAssertEqual(edit.maxBudgetUSD, .some(nil), "null clears the ceiling")
        XCTAssertEqual(edit.budget, .clear)
        XCTAssertNil(edit.model)
        XCTAssertNil(edit.thinking)
    }

    // MARK: - What applying one changes

    func testOnlyAnEditToWhatASessionIsSpawnedWithNeedsARestart() {
        let coder = agent()

        XCTAssertFalse(AgentEdit(name: "Planner", avatar: "owl").changesSpawnValues(of: coder))
        XCTAssertFalse(AgentEdit(model: "sonnet", tools: ["Read"]).changesSpawnValues(of: coder), "the same values change nothing")
        XCTAssertTrue(AgentEdit(model: "opus").changesSpawnValues(of: coder))
        XCTAssertTrue(AgentEdit(denied: ["Bash"]).changesSpawnValues(of: coder))
        XCTAssertTrue(AgentEdit(thinking: true).changesSpawnValues(of: coder))
        XCTAssertTrue(AgentEdit(maxBudgetUSD: .some(5)).changesSpawnValues(of: coder))
    }

    func testAnEditChangesWhatItNamesAndLeavesTheRest() {
        var coder = agent()
        coder.avatar = "fox"

        AgentEdit(name: "Planner", model: "opus", systemPrompt: "Plan.", avatar: "", tools: ["Read", "Grep"],
                  denied: ["Bash"], askFirst: ["Write"], mcpServers: ["github"], crossAgentAccess: ["b"],
                  skills: ["plan"], effort: "high", thinkingBudget: 4000, maxBudgetUSD: .some(3)).apply(to: &coder)

        XCTAssertEqual([coder.name, coder.model, coder.systemPrompt, coder.effort], ["Planner", "opus", "Plan.", "high"])
        XCTAssertNil(coder.avatar, "an empty avatar is no avatar")
        XCTAssertEqual(coder.tools, ["Read", "Grep"])
        XCTAssertEqual([coder.denied, coder.askFirst, coder.mcpServers, coder.crossAgentAccess, coder.skills],
                       [["Bash"], ["Write"], ["github"], ["b"], ["plan"]])
        XCTAssertTrue(coder.thinkingEnabled, "a thinking budget turns thinking on")
        XCTAssertEqual(coder.thinkingBudget, 4000)
        XCTAssertEqual(coder.maxBudgetUSD, 3)
        XCTAssertEqual(coder.permissionMode, "default")
    }

    func testTurningThinkingOffDropsItsBudgetAndClearingABudgetRemovesIt() throws {
        var coder = agent()
        coder.thinkingEnabled = true
        coder.thinkingBudget = 4000
        coder.maxBudgetUSD = 3

        try parse(["thinking": false, "maxBudgetUSD": NSNull()]).get().apply(to: &coder)

        XCTAssertFalse(coder.thinkingEnabled)
        XCTAssertNil(coder.thinkingBudget)
        XCTAssertNil(coder.maxBudgetUSD)
    }
}
