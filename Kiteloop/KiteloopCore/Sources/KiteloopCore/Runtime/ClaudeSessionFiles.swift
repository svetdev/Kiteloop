import Foundation

/// Whether the CLI still has a session to resume. It keeps each as
/// `<config>/projects/<folder>/<session id>.jsonl`, and a `--resume` of an id
/// with no such file starts nothing — so the id is looked for before it is
/// passed. Every project folder is searched: an id is unique, and which folder
/// a session landed in depends on the directory it was started from.
package enum ClaudeSessionFiles {
    /// The CLI's own folder: `CLAUDE_CONFIG_DIR` when the environment sets it,
    /// `~/.claude` otherwise.
    package static func configDirectory(environment: [String: String]) -> URL {
        let named = environment["CLAUDE_CONFIG_DIR"] ?? ""
        guard !named.isEmpty else { return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude") }
        return URL(fileURLWithPath: (named as NSString).expandingTildeInPath)
    }

    package static func exists(_ sessionID: String, configDirectory: URL) -> Bool {
        guard !sessionID.isEmpty else { return false }
        let projects = configDirectory.appending(path: "projects")
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.contains {
            FileManager.default.fileExists(atPath: $0.appending(path: "\(sessionID).jsonl").path(percentEncoded: false))
        }
    }
}
