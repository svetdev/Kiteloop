import KiteloopCore
import KiteloopTestSupport
import XCTest
@testable import Kiteloop

/// What an agent's saved permission settings become on the CLI's command line.
final class AgentPermissionArgumentsTests: XCTestCase {

    private func decode(_ json: String) throws -> Agent {
        try JSONDecoder().decode(Agent.self, from: Data(json.utf8))
    }

    /// An agent whose file names no permission mode runs in Claude Code's auto
    /// mode — the app's default — rather than one that would prompt nobody.
    func testAnAgentWithNoModeSetDecodesAsAuto() throws {
        let agent = try decode(#"{ "name": "Unset", "denied": ["WebSearch"] }"#)

        XCTAssertEqual(agent.permissionMode, "auto")
        XCTAssertEqual(ClaudeCodeCLIRuntime.permissionArguments(agent: agent, unattended: false),
                       ["--permission-mode", "auto", "--permission-prompts", "host",
                        "--permission-prompt-tool", "stdio", "--disallowedTools", "WebSearch"])
    }
}
