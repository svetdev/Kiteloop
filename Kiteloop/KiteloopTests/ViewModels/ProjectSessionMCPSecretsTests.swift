import XCTest
import KiteloopCore
import KiteloopTestSupport
@testable import Kiteloop

/// Opening a project moves the secrets an earlier version left in an agent's
/// `mcp.json` into the store — the ones the project's catalog asks a person to
/// type, and nothing else in the file.
@MainActor
final class ProjectSessionMCPSecretsTests: XCTestCase {
    private var root: URL!
    private var mcpPath: String!

    override func setUp() async throws {
        root = try makeTemporaryDirectory(prefix: "project-mcp-secrets")
        let package = root.appending(path: "knowledge/agents/builder")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        mcpPath = package.appending(path: "mcp.json").path(percentEncoded: false)
        try ClaudeMCPConfig(mcpServers: ["sentry": ClaudeMCPServerEntry(
            command: "npx", args: [], env: ["SENTRY_API_KEY": "sk-1", "SENTRY_HOST": "sentry.example"])]).save(to: mcpPath)
    }

    private func writeCatalog() throws {
        let catalog = MCPCatalog(servers: ["sentry": MCPCatalogEntry(
            command: "npx", args: [], env: nil, description: "Sentry issues",
            requiresAuth: true, authType: "env", authKeys: ["SENTRY_API_KEY"])])
        let directory = root.appending(path: ".kiteloop")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(catalog).write(to: directory.appending(path: "mcp-catalog.json"))
    }

    private var env: [String: String]? { ClaudeMCPConfig.load(from: mcpPath)?.mcpServers["sentry"]?.env }

    func testTheSecretLeavesTheFileAndTheRestOfItStays() throws {
        try writeCatalog()
        let store = InMemoryConnectorSecretStore()

        ProjectSession.keepMCPSecrets(at: mcpPath, projectRoot: root, store: store)

        XCTAssertEqual(env, ["SENTRY_API_KEY": AgentMCPSecrets.placeholder, "SENTRY_HOST": "sentry.example"])
        XCTAssertEqual(store.value(for: AgentMCPSecrets.key(configPath: mcpPath, server: "sentry", name: "SENTRY_API_KEY")),
                       "sk-1")
    }

    func testWithNoCatalogNothingSaysWhichValuesAreSecretsSoTheFileIsLeft() {
        let store = InMemoryConnectorSecretStore()

        ProjectSession.keepMCPSecrets(at: mcpPath, projectRoot: root, store: store)

        XCTAssertEqual(env?["SENTRY_API_KEY"], "sk-1")
        XCTAssertTrue(store.all.isEmpty)
    }

    func testWithNoStoreInstalledTheFileIsLeft() throws {
        try writeCatalog()

        ProjectSession.keepMCPSecrets(at: mcpPath, projectRoot: root, store: nil)

        XCTAssertEqual(env?["SENTRY_API_KEY"], "sk-1")
    }
}
