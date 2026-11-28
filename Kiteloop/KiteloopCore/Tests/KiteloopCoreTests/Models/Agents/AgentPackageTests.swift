import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents
@testable import KiteloopSettings

/// An agent package read from `agent.json`, and the template it becomes.
final class AgentPackageTests: XCTestCase {

    private func package(_ template: String, handle: String = "@scout") throws -> AgentPackage {
        let json = """
        {"handle": "\(handle)", "version": "1.0.0",
         "template": {"name": "Scout", "model": "sonnet", "systemPrompt": "Look around."\(template)},
         "knowledge": {"critical": [], "files": [], "imports": []}}
        """
        return try JSONDecoder().decode(AgentPackage.self, from: Data(json.utf8))
    }

    func testTheHandleLosesItsAtSignAndIsLeftAloneWithoutOne() throws {
        XCTAssertEqual(try package("").handleNormalized, "scout")
        XCTAssertEqual(try package("", handle: "scout").handleNormalized, "scout")
    }

    func testAPackageThatStatesNothingGetsTheDefaults() throws {
        let template = try package("").toAgentTemplate()
        XCTAssertEqual(template.id, "scout")
        XCTAssertEqual(template.name, "Scout")
        XCTAssertEqual(template.model, "sonnet")
        XCTAssertTrue(template.tools.contains("ask_human"))
        XCTAssertEqual(template.denied, [])
        XCTAssertEqual(template.permissionMode, Agent.defaultPermissionMode)
        XCTAssertEqual(template.mcpServers, [])
        XCTAssertEqual(template.skills, [])
        XCTAssertEqual(template.description, "")
        XCTAssertFalse(template.operatorToolsEnabled)
        XCTAssertEqual(template.controlAccess, .whenUnstated)
    }

    func testWhatAPackageStatesIsCarriedIntoTheTemplate() throws {
        let stated = """
        , "tools": ["Read"], "denied": ["Bash"], "permissionMode": "plan", "mcpServers": ["github"],
          "skills": ["review"], "description": "Reads", "avatar": "Owl", "group": "Research",
          "runtimeKind": "ollama", "operatorToolsEnabled": true, "controlAccess": "read"
        """
        let template = try package(stated).toAgentTemplate(id: "scout-2")
        XCTAssertEqual(template.id, "scout-2")
        XCTAssertEqual(template.tools, ["Read"])
        XCTAssertEqual(template.denied, ["Bash"])
        XCTAssertEqual(template.permissionMode, "plan")
        XCTAssertEqual(template.mcpServers, ["github"])
        XCTAssertEqual(template.skills, ["review"])
        XCTAssertEqual(template.description, "Reads")
        XCTAssertEqual(template.avatar, "Owl")
        XCTAssertEqual(template.group, "Research")
        XCTAssertEqual(template.runtimeKind, "ollama")
        XCTAssertTrue(template.operatorToolsEnabled)
        XCTAssertEqual(template.controlAccess, AgentControlAccess(rawValue: "read"))
    }

    func testKnowledgeStartsEmpty() {
        let knowledge = KnowledgeConfig()
        XCTAssertEqual(knowledge.critical, [])
        XCTAssertEqual(knowledge.files, [])
        XCTAssertEqual(knowledge.imports, [])
    }

    func testAPackageBuiltInCodeSurvivesBeingWrittenAndReadBack() throws {
        let template = PackageTemplate(name: "Scout", model: "sonnet", systemPrompt: "Look around.", avatar: "Owl",
                                       group: nil, description: "Reads", tools: ["Read"], mcpServers: nil, skills: nil,
                                       denied: nil, permissionMode: nil, effort: "high", thinkingEnabled: true,
                                       runtimeKind: nil, operatorToolsEnabled: true)
        let built = AgentPackage(handle: "@scout", version: "2.0.0", repos: ["app"], template: template,
                                 knowledge: KnowledgeConfig(critical: ["rules.md"]))

        let read = try JSONDecoder().decode(AgentPackage.self, from: JSONEncoder().encode(built))

        XCTAssertEqual(read.version, "2.0.0")
        XCTAssertEqual(read.repos, ["app"])
        XCTAssertEqual(read.knowledge.critical, ["rules.md"])
        XCTAssertEqual(read.template.effort, "high")
        XCTAssertEqual(read.template.thinkingEnabled, true)
        XCTAssertEqual(read.toAgentTemplate().tools, ["Read"])
        XCTAssertTrue(read.toAgentTemplate().operatorToolsEnabled)
    }
}
