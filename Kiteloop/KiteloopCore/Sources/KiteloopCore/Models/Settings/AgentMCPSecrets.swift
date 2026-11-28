import Foundation
import os
import KiteloopFoundation

/// The store this process keeps connector secrets in, when it has one.
///
/// Nil until the app installs one at launch, and nil for good in a test run
/// or a tool: those leave an agent's `mcp.json` as it is written, so nothing
/// that is not the app itself reaches into the user's Keychain.
package enum ConnectorSecretHome {
    private static let installed = OSAllocatedUnfairLock<(any ConnectorSecretStore)?>(initialState: nil)

    package static var store: (any ConnectorSecretStore)? {
        get { installed.withLock { $0 } }
        set { installed.withLock { $0 = newValue } }
    }
}

/// Keeps the secrets of an agent's own `mcp.json` out of it.
///
/// The file lives in the agent's package, inside the project: every agent of
/// the project can read it and it can be committed. A value a person typed to
/// authorize a server is kept in the store instead, the file holds
/// `placeholder` where it was, and the real value is written only into the
/// config a session is spawned with.
package enum AgentMCPSecrets {
    /// What an env value reads in the file while the store holds the real one.
    package static let placeholder = "<kept in the Keychain>"

    /// Where one value is kept: under the config file it belongs to, so the
    /// same server in two agents or two projects keeps two values.
    package static func key(configPath: String, server: String, name: String) -> ConnectorSecretKey {
        ConnectorSecretKey(server: "\(configPath)#\(server)", kind: .env, name: name)
    }

    /// `entry` with each of `names` moved into the store and the placeholder
    /// left behind. A blank value has nothing to move, and a value the store
    /// did not take stays in the entry: a placeholder with nothing behind it
    /// would lose the secret.
    package static func keeping(_ entry: ClaudeMCPServerEntry, names: Set<String>, server: String,
                                configPath: String, in store: any ConnectorSecretStore) -> ClaudeMCPServerEntry {
        var entry = entry
        for name in names.sorted() {
            guard let value = entry.env?[name], !value.isEmpty, value != placeholder else { continue }
            let key = key(configPath: configPath, server: server, name: name)
            store.set(value, for: key)
            guard store.value(for: key) == value else { continue }
            entry.env?[name] = placeholder
        }
        return entry
    }

    /// The config with every placeholder filled in from the store, for the
    /// session about to be spawned; nil when it holds none, so the file can be
    /// handed over as it is. A placeholder the store has nothing for becomes
    /// "", which the server reports as a missing key.
    package static func resolved(_ config: ClaudeMCPConfig, configPath: String,
                                 from store: any ConnectorSecretStore) -> ClaudeMCPConfig? {
        var config = config
        var filled = false
        for (server, entry) in config.mcpServers {
            guard let env = entry.env, env.values.contains(placeholder) else { continue }
            filled = true
            config.mcpServers[server]?.env = Dictionary(uniqueKeysWithValues: env.map { name, value in
                guard value == placeholder else { return (name, value) }
                return (name, store.value(for: key(configPath: configPath, server: server, name: name)) ?? "")
            })
        }
        return filled ? config : nil
    }

    /// The config with the values an earlier version wrote in plain text
    /// moved into the store; nil when there was nothing to move. Only the
    /// names the catalog asks a person to type are secrets — anything else in
    /// a server's env was written by whoever wrote the file, and stays.
    package static func migrating(_ config: ClaudeMCPConfig, configPath: String, catalog: MCPCatalog,
                                  into store: any ConnectorSecretStore) -> ClaudeMCPConfig? {
        var config = config
        var moved = false
        for (server, entry) in config.mcpServers {
            guard let names = catalog.entry(for: server)?.authKeys, !names.isEmpty else { continue }
            let kept = keeping(entry, names: Set(names), server: server, configPath: configPath, in: store)
            guard kept.env != entry.env else { continue }
            config.mcpServers[server] = kept
            moved = true
        }
        return moved ? config : nil
    }
}
