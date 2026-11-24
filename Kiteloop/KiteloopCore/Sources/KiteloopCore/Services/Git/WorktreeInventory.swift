import Foundation
import KiteloopBacklog
import KiteloopFoundation

/// One checkout git has registered for a repository, and whether it can go.
///
/// Kiteloop sweeps the worktrees it made itself, under `.kiteloop/worktrees`.
/// A worktree made by hand anywhere else — to try a branch, to keep a fix
/// while something else ran — is registered with the same repository and
/// seen by nothing, so they pile up. This is every one of them, with what
/// would be lost by removing it.
package struct WorktreeEntry: Equatable, Sendable, Identifiable {

    /// Where a worktree stands, in the order the rule is read: the first that
    /// applies is the answer.
    package enum Standing: Equatable, Sendable {
        /// The project's own checkout. Never removed.
        case main
        /// A run is working in it now.
        case inUse
        /// Removing it would lose something, or it could not be read to know.
        case keep(reason: String)
        /// Clean, and every commit on it is already on the base.
        case removable

        /// The standing in a word, as the API reports it.
        package var word: String {
            switch self {
            case .main: return "main"
            case .inUse: return "in-use"
            case .keep: return "keep"
            case .removable: return "removable"
            }
        }
    }

    package let path: String
    /// The branch checked out there, without `refs/heads/`; nil when detached.
    package let branch: String?
    package let head: String
    /// Whether it is under the project's own `.kiteloop/worktrees`.
    package let isManaged: Bool
    /// When its tip was committed; nil when git could not say.
    package let lastCommit: Date?
    /// Commits its tip carries that the base cannot reach; nil when unread.
    package let commitsAhead: Int?
    /// Files changed and not committed there; nil when unread.
    package let uncommittedFiles: Int?
    package let standing: Standing

    package var id: String { path }

    package init(path: String, branch: String?, head: String, isManaged: Bool, lastCommit: Date?,
                 commitsAhead: Int?, uncommittedFiles: Int?, standing: Standing) {
        self.path = path
        self.branch = branch
        self.head = head
        self.isManaged = isManaged
        self.lastCommit = lastCommit
        self.commitsAhead = commitsAhead
        self.uncommittedFiles = uncommittedFiles
        self.standing = standing
    }

    /// Why it is kept; nil for one that is not.
    package var keptBecause: String? {
        if case .keep(let reason) = standing { return reason }
        return nil
    }

    /// The entry as the API returns it.
    package var json: [String: Any] {
        var out: [String: Any] = ["path": path, "head": head, "managed": isManaged, "standing": standing.word]
        if let branch { out["branch"] = branch }
        if let lastCommit { out["lastCommit"] = ISO8601DateFormatter().string(from: lastCommit) }
        if let commitsAhead { out["commitsAhead"] = commitsAhead }
        if let uncommittedFiles { out["uncommittedFiles"] = uncommittedFiles }
        if let keptBecause { out["reason"] = keptBecause }
        return out
    }
}

/// Reads a repository's worktrees and removes the ones nothing would be lost
/// with. Every question is asked of git at the moment it matters: a removal
/// reads the worktree again first, so a list a person looked at a minute ago
/// is never what decides.
package enum WorktreeInventory {

    /// A block of `git worktree list --porcelain`.
    package struct Registered: Equatable, Sendable {
        package var path = ""
        package var head = ""
        package var branch: String?
        package var isBare = false
        /// Why it is locked; empty when git gave no reason, nil when it is not.
        package var locked: String?
        /// Set when git says its directory is gone and only the record is left.
        package var prunable: String?
    }

    /// Why a worktree was not removed.
    package struct Refusal: Error, Equatable, Sendable {
        package let reason: String

        package init(reason: String) {
            self.reason = reason
        }
    }

    /// What the caller knows that git does not.
    package struct Context: Sendable {
        package let projectRoot: URL
        /// The branch work lands on; nil is the project checkout's own `HEAD`.
        package let base: String?
        /// The worktrees a run is working in now, by path.
        package let inUse: Set<String>

        package init(projectRoot: URL, base: String? = nil, inUse: Set<String> = []) {
            self.projectRoot = projectRoot
            self.base = base
            self.inUse = inUse
        }

        var root: String { projectRoot.path(percentEncoded: false) }
        var managedRoot: String { WorktreeInventory.comparable(root) + "/.kiteloop/worktrees/" }
        /// Where the app keeps its own checkout of the project's backlog branch.
        var backlogCheckout: String { WorktreeInventory.comparable(root) + "/" + BacklogBranch.checkoutComponent }
    }

    // MARK: - Reading

    /// The blocks of `git worktree list --porcelain`, in git's order: the
    /// project's own checkout first.
    package static func parse(_ porcelain: String) -> [Registered] {
        porcelain.components(separatedBy: "\n\n").compactMap { block in
            var entry = Registered()
            for line in block.split(separator: "\n") { read(String(line), into: &entry) }
            return entry.path.isEmpty ? nil : entry
        }
    }

    private static func read(_ line: String, into entry: inout Registered) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        switch parts.first {
        case "worktree": entry.path = value
        case "HEAD": entry.head = value
        case "branch": entry.branch = value.replacingOccurrences(of: "refs/heads/", with: "")
        case "bare": entry.isBare = true
        case "locked": entry.locked = value
        case "prunable": entry.prunable = value
        default: break
        }
    }

    /// Every worktree of the repository at the context's root, the project's
    /// own first. Nil when git could not list them — not a repository, or git
    /// itself failed.
    package static func read(_ context: Context) -> [WorktreeEntry]? {
        let listed = SubprocessOutput.git(["-C", context.root, "worktree", "list", "--porcelain"])
        guard listed.status == 0 else { return nil }
        let registered = parse(listed.output)
        guard let main = registered.first else { return [] }
        let base = context.base ?? main.head
        return registered.enumerated().map { index, worktree in
            entry(for: worktree, isMain: index == 0, base: base, context)
        }
    }

    private static func entry(for worktree: Registered, isMain: Bool, base: String, _ context: Context) -> WorktreeEntry {
        let gone = worktree.prunable != nil
        let ahead = isMain ? 0 : count(["-C", context.root, "rev-list", "--count", "\(base)..\(worktree.head)"])
        let dirty = gone ? 0 : uncommittedFiles(at: worktree.path)
        let facts = Facts(isMain: isMain, holdsBacklog: comparable(worktree.path) == context.backlogCheckout,
                          inUse: context.inUse.contains(comparable(worktree.path)),
                          locked: worktree.locked, gone: gone, commitsAhead: ahead, uncommittedFiles: dirty, base: base)
        return WorktreeEntry(
            path: worktree.path, branch: worktree.branch, head: worktree.head,
            isManaged: comparable(worktree.path).hasPrefix(context.managedRoot),
            lastCommit: lastCommit(of: worktree.head, root: context.root),
            commitsAhead: ahead, uncommittedFiles: dirty, standing: standing(facts))
    }

    /// What decides where a worktree stands.
    package struct Facts: Equatable, Sendable {
        package var isMain = false
        /// It is the app's own checkout of the project's backlog branch.
        package var holdsBacklog = false
        package var inUse = false
        package var locked: String?
        /// Its directory is gone; only git's record of it is left.
        package var gone = false
        package var commitsAhead: Int? = 0
        package var uncommittedFiles: Int? = 0
        package var base = "HEAD"

        package init() {}

        init(isMain: Bool, holdsBacklog: Bool, inUse: Bool, locked: String?, gone: Bool, commitsAhead: Int?,
             uncommittedFiles: Int?, base: String) {
            self.isMain = isMain
            self.holdsBacklog = holdsBacklog
            self.inUse = inUse
            self.locked = locked
            self.gone = gone
            self.commitsAhead = commitsAhead
            self.uncommittedFiles = uncommittedFiles
            self.base = base
        }
    }

    /// Where a worktree with these facts stands. What could not be read keeps
    /// it: not knowing is not the same as knowing there is nothing to lose.
    package static func standing(_ facts: Facts) -> WorktreeEntry.Standing {
        if facts.isMain { return .main }
        if facts.holdsBacklog { return .keep(reason: "it is the checkout of the project's backlog") }
        if facts.inUse { return .inUse }
        if let reason = keepReason(facts) { return .keep(reason: reason) }
        return .removable
    }

    private static func keepReason(_ facts: Facts) -> String? {
        if let locked = facts.locked { return locked.isEmpty ? "locked" : "locked: \(locked)" }
        guard let ahead = facts.commitsAhead, let dirty = facts.uncommittedFiles else {
            return "git could not read it, so what it holds is not known"
        }
        if ahead > 0 { return "\(counted(ahead, "commit")) not on \(shortRef(facts.base))" }
        return dirty > 0 ? "\(counted(dirty, "uncommitted file"))" : nil
    }

    private static func counted(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    /// A branch name as given, a commit id cut to what git itself prints.
    private static func shortRef(_ ref: String) -> String {
        ref.count == 40 && ref.allSatisfy(\.isHexDigit) ? String(ref.prefix(7)) : ref
    }

    /// A path as two can be compared: symlinks resolved, no trailing slash.
    package static func comparable(_ path: String) -> String {
        URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/")).withLeadingSlash
    }

    private static func count(_ arguments: [String]) -> Int? {
        let result = SubprocessOutput.git(arguments)
        return result.status == 0 ? Int(result.output.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
    }

    private static func uncommittedFiles(at path: String) -> Int? {
        let result = SubprocessOutput.git(["-C", path, "status", "--porcelain"])
        guard result.status == 0 else { return nil }
        return result.output.split(separator: "\n").filter { !$0.isEmpty }.count
    }

    private static func lastCommit(of head: String, root: String) -> Date? {
        count(["-C", root, "log", "-1", "--format=%ct", head]).map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    // MARK: - Removing

    /// Removes the worktree at `path` when nothing would be lost with it, and
    /// says why not otherwise. Read again here, whatever a list said. Its
    /// branch is kept: it costs a ref, and it is the record of what was there.
    package static func remove(path: String, _ context: Context) -> Result<WorktreeEntry, Refusal> {
        guard let entries = read(context) else {
            return .failure(Refusal(reason: "git could not list this project's worktrees"))
        }
        guard let entry = entries.first(where: { comparable($0.path) == comparable(path) }) else {
            return .failure(Refusal(reason: "no worktree of this project is at \(path)"))
        }
        guard entry.standing == .removable else { return .failure(Refusal(reason: refusal(for: entry))) }
        let removed = SubprocessOutput.git(["-C", context.root, "worktree", "remove", entry.path])
        if removed.status != 0 {
            // A record whose directory is already gone is cleared by a prune.
            _ = SubprocessOutput.git(["-C", context.root, "worktree", "prune"])
        }
        let left = read(context)?.contains { comparable($0.path) == comparable(entry.path) } ?? true
        return left ? .failure(Refusal(reason: "git would not remove it")) : .success(entry)
    }

    private static func refusal(for entry: WorktreeEntry) -> String {
        switch entry.standing {
        case .main: return "it is the project's own checkout"
        case .inUse: return "a run is working in it"
        case .keep(let reason): return reason
        case .removable: return "it can be removed"
        }
    }

    /// Removes every worktree nothing would be lost with, each read again as
    /// it is taken. Returns the ones removed; nil when git could not list them.
    package static func removeAllRemovable(_ context: Context) -> [WorktreeEntry]? {
        guard let entries = read(context) else { return nil }
        return entries.filter { $0.standing == .removable }.compactMap { entry in
            try? remove(path: entry.path, context).get()
        }
    }
}

private extension String {
    var withLeadingSlash: String { hasPrefix("/") ? self : "/" + self }
}
