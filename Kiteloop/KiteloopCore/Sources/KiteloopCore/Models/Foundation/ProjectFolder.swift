import Foundation

/// Several projects in one folder (ADR-0006). A *named* project's root is a
/// state folder inside the folder it works in —
/// `<folder>/.kiteloop/projects/<name>` — so everything keyed by a project's
/// path keeps the two apart, while the work itself (child processes, the
/// repository, `CLAUDE.md`) happens in the folder.
///
/// Pure path arithmetic: nothing here touches the filesystem except
/// `names(in:)`, and nothing resolves symbolic links.
package enum ProjectFolder {
    /// Where a folder keeps its named projects, relative to the folder.
    package static let component = ".kiteloop/projects"

    /// The root of the project called `name` over `folder`.
    package static func root(folder: URL, name: String) -> URL {
        folder.appending(path: component, directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .isDirectory)
    }

    /// The folder and name of a named project's root, or nil for any other
    /// path — including one *under* a named root, such as a worktree in its
    /// state.
    package static func split(_ path: String) -> (folder: String, name: String)? {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        let parts = p.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 4,
              parts[parts.count - 3] == ".kiteloop", parts[parts.count - 2] == "projects",
              isValidName(String(parts[parts.count - 1])) else { return nil }
        let folder = parts.dropLast(3).joined(separator: "/")
        guard !folder.isEmpty, split(folder) == nil else { return nil }
        return (folder, String(parts[parts.count - 1]))
    }

    /// Whether `url` is a named project's root.
    package static func isNamedRoot(_ url: URL) -> Bool {
        split(url.path(percentEncoded: false)) != nil
    }

    /// The name of the project rooted at `url`, when it is a named one.
    package static func name(of url: URL) -> String? {
        split(url.path(percentEncoded: false))?.name
    }

    /// The folder a project works in: a named root's folder, and any other
    /// path itself.
    package static func working(_ url: URL) -> URL {
        guard let parts = split(url.path(percentEncoded: false)) else { return url }
        return URL(fileURLWithPath: parts.folder, isDirectory: true)
    }

    /// `working(_:)` for a path given as text.
    package static func working(_ path: String) -> String {
        split(path)?.folder ?? path
    }

    /// The arguments of a child process with every one that *is* a named root
    /// replaced by its folder — `git -C <root> …` among them.
    package static func working(arguments: [String]) -> [String] {
        arguments.map { working($0) }
    }

    /// Lowercase letters, digits and dashes, not starting with a dash, at most
    /// 64 characters.
    package static func isValidName(_ name: String) -> Bool {
        guard let first = name.first, first != "-", name.count <= 64 else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
    }

    /// Why `name` cannot name a project, or nil when it can.
    package static func problem(withName name: String) -> String? {
        isValidName(name) ? nil
            : "a project name is lowercase letters, digits and dashes, not starting with a dash (at most 64)"
    }

    /// The named projects over `folder`, sorted.
    package static func names(in folder: URL) -> [String] {
        let dir = folder.appending(path: component, directoryHint: .isDirectory)
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .map(\.lastPathComponent).filter(isValidName).sorted()
    }

    /// The prefix of every branch a project's runs make: `kiteloop/` for a
    /// folder's own project, `kiteloop-<name>/` for a named one, so the sweeps
    /// over a project's branches never see another project's in the same
    /// repository.
    package static func branchPrefix(projectRoot: URL?) -> String {
        namespace(projectRoot: projectRoot) + "/"
    }

    /// Where a project keeps the refs outside `refs/heads/` its runs write —
    /// backups of unmerged tips, rejected tips: `refs/kiteloop` or
    /// `refs/kiteloop-<name>`.
    package static func refNamespace(projectRoot: URL?) -> String {
        "refs/" + namespace(projectRoot: projectRoot)
    }

    private static func namespace(projectRoot: URL?) -> String {
        guard let root = projectRoot, let name = name(of: root) else { return "kiteloop" }
        return "kiteloop-\(name)"
    }
}
