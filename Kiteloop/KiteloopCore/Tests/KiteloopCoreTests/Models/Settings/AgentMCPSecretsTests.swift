import XCTest
@testable import KiteloopCore
@testable import KiteloopSettings

/// A store that takes nothing — a Keychain that refuses the write.
private final class RefusingSecretStore: ConnectorSecretStore {
    func value(for key: ConnectorSecretKey) -> String? { nil }
    func set(_ value: String, for key: ConnectorSecretKey) {}
    func delete(_ key: ConnectorSecretKey) {}
}

/// An agent's own `mcp.json` names its secrets and does not hold them: the
/// values go to the store, and come back only for the session being spawned.
final class AgentMCPSecretsTests: XCTestCase {
    private let path = "/projects/alpha/knowledge/agents/builder/mcp.json"
    private let placeholder = AgentMCPSecrets.placeholder

    private func sentry(_ env: [String: String]) -> ClaudeMCPServerEntry {
        ClaudeMCPServerEntry(command: "npx", args: ["-y", "@sentry/mcp"], env: env)
    }

    private func catalog(authKeys: [String]?) -> MCPCatalog {
        MCPCatalog(servers: ["Sentry": MCPCatalogEntry(
            command: "npx", args: [], env: nil, description: "Sentry issues",
            requiresAuth: true, authType: "env", authKeys: authKeys)])
    }

    // MARK: - Keeping

    func testATypedValueGoesToTheStoreAndThePlaceholderStaysBehind() {
        let store = InMemoryConnectorSecretStore()

        let kept = AgentMCPSecrets.keeping(sentry(["SENTRY_API_KEY": "sk-1", "SENTRY_HOST": "sentry.example"]),
                                           names: ["SENTRY_API_KEY"], server: "sentry", configPath: path, in: store)

        XCTAssertEqual(kept.env, ["SENTRY_API_KEY": placeholder, "SENTRY_HOST": "sentry.example"])
        XCTAssertEqual(store.all, [AgentMCPSecrets.key(configPath: path, server: "sentry", name: "SENTRY_API_KEY"): "sk-1"])
        XCTAssertEqual(kept.command, "npx")
    }

    func testAValueTheStoreRefusedStaysInTheEntry() {
        let kept = AgentMCPSecrets.keeping(sentry(["SENTRY_API_KEY": "sk-1"]), names: ["SENTRY_API_KEY"],
                                           server: "sentry", configPath: path, in: RefusingSecretStore())

        XCTAssertEqual(kept.env, ["SENTRY_API_KEY": "sk-1"], "a placeholder with nothing behind it loses the secret")
    }

    func testABlankValueAndAPlaceholderHaveNothingToMove() {
        let store = InMemoryConnectorSecretStore()

        let kept = AgentMCPSecrets.keeping(sentry(["A": "", "B": placeholder]), names: ["A", "B", "ABSENT"],
                                           server: "sentry", configPath: path, in: store)

        XCTAssertEqual(kept.env, ["A": "", "B": placeholder])
        XCTAssertTrue(store.all.isEmpty)
    }

    func testTheSameServerInTwoConfigsKeepsTwoValues() {
        let here = AgentMCPSecrets.key(configPath: path, server: "sentry", name: "SENTRY_API_KEY")
        let there = AgentMCPSecrets.key(configPath: "/projects/beta/mcp.json", server: "sentry", name: "SENTRY_API_KEY")

        XCTAssertNotEqual(here, there)
        XCTAssertNotEqual(here.account, there.account)
    }

    // MARK: - Filling in for a session

    func testASessionsConfigCarriesTheRealValues() throws {
        let store = InMemoryConnectorSecretStore(
            [AgentMCPSecrets.key(configPath: path, server: "sentry", name: "SENTRY_API_KEY"): "sk-1"])
        let config = ClaudeMCPConfig(mcpServers: [
            "sentry": sentry(["SENTRY_API_KEY": placeholder, "SENTRY_HOST": "sentry.example"]),
            "docs": ClaudeMCPServerEntry(command: "npx", args: ["docs"])
        ])

        let resolved = try XCTUnwrap(AgentMCPSecrets.resolved(config, configPath: path, from: store))

        XCTAssertEqual(resolved.mcpServers["sentry"]?.env, ["SENTRY_API_KEY": "sk-1", "SENTRY_HOST": "sentry.example"])
        XCTAssertEqual(resolved.mcpServers["docs"]?.command, "npx")
    }

    func testAPlaceholderTheStoreHasNothingForBecomesBlank() throws {
        let config = ClaudeMCPConfig(mcpServers: ["sentry": sentry(["SENTRY_API_KEY": placeholder])])

        let resolved = try XCTUnwrap(
            AgentMCPSecrets.resolved(config, configPath: path, from: InMemoryConnectorSecretStore()))

        XCTAssertEqual(resolved.mcpServers["sentry"]?.env, ["SENTRY_API_KEY": ""])
    }

    func testAConfigWithNoPlaceholderIsHandedOverAsItIs() {
        let config = ClaudeMCPConfig(mcpServers: ["sentry": sentry(["SENTRY_API_KEY": "sk-plain"])])

        XCTAssertNil(AgentMCPSecrets.resolved(config, configPath: path, from: InMemoryConnectorSecretStore()))
    }

    // MARK: - Moving what an earlier version wrote

    func testOnlyTheValuesTheCatalogAsksAPersonForAreMoved() throws {
        let store = InMemoryConnectorSecretStore()
        let config = ClaudeMCPConfig(mcpServers: [
            "sentry": sentry(["SENTRY_API_KEY": "sk-1", "SENTRY_HOST": "sentry.example"]),
            "handwritten": sentry(["TOKEN": "left-alone"])
        ])

        let moved = try XCTUnwrap(AgentMCPSecrets.migrating(
            config, configPath: path, catalog: catalog(authKeys: ["SENTRY_API_KEY"]), into: store))

        XCTAssertEqual(moved.mcpServers["sentry"]?.env, ["SENTRY_API_KEY": placeholder, "SENTRY_HOST": "sentry.example"])
        XCTAssertEqual(moved.mcpServers["handwritten"]?.env, ["TOKEN": "left-alone"])
        XCTAssertEqual(store.all.values.sorted(), ["sk-1"])
    }

    func testThereIsNothingToMoveTwice() throws {
        let store = InMemoryConnectorSecretStore()
        let config = ClaudeMCPConfig(mcpServers: ["sentry": sentry(["SENTRY_API_KEY": "sk-1"])])
        let known = catalog(authKeys: ["SENTRY_API_KEY"])
        let moved = try XCTUnwrap(AgentMCPSecrets.migrating(config, configPath: path, catalog: known, into: store))

        XCTAssertNil(AgentMCPSecrets.migrating(moved, configPath: path, catalog: known, into: store))
    }

    func testAServerTheCatalogAsksNothingForIsLeftAlone() {
        let config = ClaudeMCPConfig(mcpServers: ["sentry": sentry(["SENTRY_API_KEY": "sk-1"])])

        XCTAssertNil(AgentMCPSecrets.migrating(config, configPath: path, catalog: catalog(authKeys: nil),
                                               into: InMemoryConnectorSecretStore()))
        XCTAssertNil(AgentMCPSecrets.migrating(config, configPath: path, catalog: catalog(authKeys: []),
                                               into: InMemoryConnectorSecretStore()))
    }

    func testAStoreThatRefusesMovesNothing() {
        let config = ClaudeMCPConfig(mcpServers: ["sentry": sentry(["SENTRY_API_KEY": "sk-1"])])

        XCTAssertNil(AgentMCPSecrets.migrating(config, configPath: path, catalog: catalog(authKeys: ["SENTRY_API_KEY"]),
                                               into: RefusingSecretStore()))
    }

    // MARK: - The process's store

    func testTheInstalledStoreIsTheOneHandedBack() {
        let before = ConnectorSecretHome.store
        defer { ConnectorSecretHome.store = before }
        let store = InMemoryConnectorSecretStore()

        ConnectorSecretHome.store = store

        XCTAssertTrue(ConnectorSecretHome.store === store)
    }
}
