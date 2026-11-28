import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents

/// The agents the app ships with: the quick-add presets, the default agent
/// and the catalog `hire_agent` draws on.
final class PredefinedTemplatesTests: XCTestCase {

    func testEveryQuickAddPresetHasItsOwnIdAndARuntimeTheAppKnows() {
        let presets = QuickAddPreset.all
        XCTAssertEqual(Set(presets.map(\.id)).count, presets.count)
        for preset in presets {
            XCTAssertNotNil(RuntimeKind(rawValue: preset.runtimeKind), "\(preset.id) names a runtime that does not exist")
            XCTAssertFalse(preset.systemPrompt.isEmpty)
        }
    }

    func testTheDefaultAgentIsClaudeAndItCanHire() {
        XCTAssertEqual(AgentTemplate.predefined.map(\.id), ["template-claude"])
        XCTAssertTrue(AgentTemplate.claude.tools.contains("hire_agent"))
        XCTAssertTrue(AgentTemplate.claude.tools.contains("fire_agent"))
    }

    func testEveryCatalogRoleIsFiledUnderTheNameItsIdCarries() {
        XCTAssertFalse(AgentTemplate.catalog.isEmpty)
        for (role, template) in AgentTemplate.catalog {
            XCTAssertEqual(template.id, "catalog-\(role)")
            XCTAssertFalse(template.description.isEmpty, "\(role) has no line for the catalog to show")
        }
    }
}
