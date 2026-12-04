import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents

/// The tool definitions the Claude CLI is handed: each one real JSON, and an
/// agent given exactly the ones its tool list names.
final class KiteloopToolSchemasTests: XCTestCase {

    private func agent(tools: [String]) -> Agent {
        Agent(name: "Builder", model: "opus", systemPrompt: "", tools: tools, denied: [], permissionMode: "auto")
    }

    func testEverySchemaIsAnObjectSchemaJSONCanCarry() {
        for schema in KiteloopToolSchemas.commonAgentTools {
            XCTAssertTrue(JSONSerialization.isValidJSONObject(schema.inputSchema), schema.name)
            XCTAssertEqual(schema.inputSchema["type"] as? String, "object", schema.name)
            XCTAssertNotNil(schema.inputSchema["properties"] as? [String: Any], schema.name)
            XCTAssertFalse(schema.description.isEmpty, schema.name)
        }
    }

    func testEveryRequiredFieldIsAPropertyOfItsSchema() {
        for schema in KiteloopToolSchemas.commonAgentTools {
            let properties = (schema.inputSchema["properties"] as? [String: Any]) ?? [:]
            for field in (schema.inputSchema["required"] as? [String]) ?? [] {
                XCTAssertNotNil(properties[field], "\(schema.name) requires \(field) and does not describe it")
            }
        }
    }

    func testNoTwoToolsShareAName() {
        let names = KiteloopToolSchemas.commonAgentTools.map(\.name)

        XCTAssertEqual(Set(names).count, names.count)
    }

    func testAnAgentGetsTheToolsItsListNamesPlusTheAlwaysOnOnes() {
        let builder = agent(tools: ["Read", "message_agent", "ask_human"])

        let names = KiteloopToolSchemas.schemasForAgent(builder).map(\.name)

        XCTAssertEqual(names, ["message_agent", "set_outcome", "list_outcomes", "ask_human"],
                       "in the order the tools are declared, and no CLI tool")
    }

    func testAnAgentWhoseListNamesNoKiteloopToolStillGetsTheOutcomeTools() throws {
        let reviewer = agent(tools: ["Read", "Bash"])

        let names = KiteloopToolSchemas.schemasForAgent(reviewer).map(\.name)

        XCTAssertEqual(names, ["set_outcome", "list_outcomes"])
        XCTAssertNotNil(KiteloopToolSchemas.toolDefinitionsJSON(for: reviewer), "so it gets a bridge to call them")
    }

    func testTheDefinitionsCarryNameDescriptionAndSchema() throws {
        let definitions = KiteloopToolSchemas.jsonToolDefinitions(for: agent(tools: ["message_agent"]))

        let definition = try XCTUnwrap(definitions.first)
        XCTAssertEqual(definitions.count, 1 + KiteloopToolSchemas.alwaysOnToolNames.count)
        XCTAssertEqual(definition["name"] as? String, "message_agent")
        XCTAssertEqual(definition["description"] as? String, KiteloopToolSchemas.messageAgent.description)
        let schema = try XCTUnwrap(definition["inputSchema"] as? [String: Any])
        XCTAssertEqual(schema["required"] as? [String], ["agent", "message"])
    }

    func testTheDefinitionsTextIsJSONTheBridgeCanReadBack() throws {
        let text = try XCTUnwrap(KiteloopToolSchemas.toolDefinitionsJSON(for: agent(tools: ["web_screenshot"])))

        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
        let screenshot = try XCTUnwrap(parsed.first { $0["name"] as? String == "web_screenshot" })
        let schema = try XCTUnwrap(screenshot["inputSchema"] as? [String: Any])
        XCTAssertEqual((schema["properties"] as? [String: Any])?.isEmpty, true)
        XCTAssertEqual((schema["required"] as? [Any])?.isEmpty, true)
    }

    func testAJSONLiteralBecomesTheValueItWasWrittenAs() throws {
        let literal: JSONLiteral = ["name": "x", "count": 2, "ratio": 0.5, "on": true, "tags": ["a", "b"], "nested": ["k": "v"]]

        let json = try XCTUnwrap(literal.json as? [String: Any])

        XCTAssertEqual(json["name"] as? String, "x")
        XCTAssertEqual(json["count"] as? Int, 2)
        XCTAssertEqual(json["ratio"] as? Double, 0.5)
        XCTAssertEqual(json["on"] as? Bool, true)
        XCTAssertEqual(json["tags"] as? [String], ["a", "b"])
        XCTAssertEqual(json["nested"] as? [String: String], ["k": "v"])
        XCTAssertEqual(literal, .object(["name": .string("x"), "count": .integer(2), "ratio": .number(0.5),
                                         "on": .bool(true), "tags": .array([.string("a"), .string("b")]),
                                         "nested": .object(["k": .string("v")])]))
    }
}
