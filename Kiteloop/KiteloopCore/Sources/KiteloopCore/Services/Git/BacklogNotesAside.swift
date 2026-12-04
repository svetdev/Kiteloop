import Foundation
import KiteloopFoundation

/// Kiteloop's own uncommitted backlog writes, moved out of a merge's way and
/// put back after it.
///
/// Kiteloop writes run notes and stage changes into `BACKLOG.md` and
/// `backlog/<item>.md` in the main working tree and does not commit them. When
/// the branch being merged changes the same file, the merge gate refused
/// ("working tree not clean"), and a person did this by hand every time: save
/// the notes, `git checkout --` the file, approve, append the notes again.
/// Committing the notes instead only moved the problem — the branch edits the
/// same detail file, so the merge then conflicted.
///
/// This is that by-hand sequence. Each file's uncommitted text is kept with the
/// committed text it was written over; the file is restored to that commit; the
/// merge runs; then the kept edits are merged three ways onto whatever the file
/// holds afterwards — the branch's version when the merge landed, the old one
/// when it did not. Lines both sides added are kept from both (a union) for a
/// detail file, whose edits are appended notes; `BACKLOG.md` keeps the merged
/// file on a conflict, because its lines are the item stages the app writes
/// again from what it holds.
package enum BacklogNotesAside {

    /// One file set aside.
    package struct Entry: Equatable, Sendable {
        package let path: String
        package let ours: String
        package let base: String
    }

    /// Whether `path` (repo-relative) is a file Kiteloop writes run notes or
    /// stages into: the backlog itself, or an item's detail file.
    package static func isBacklogFile(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name == "BACKLOG.md" { return true }
        let parent = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return parent == "backlog" && name.hasSuffix(".md")
    }

    /// Reads each path's uncommitted text and the text at `HEAD`, then restores
    /// it to `HEAD`. Nil — and nothing touched — when any of them cannot be
    /// read or restored, so a merge is never run over half a set-aside.
    package static func setAside(_ paths: [String], root: String) -> [Entry]? {
        var entries: [Entry] = []
        for path in paths {
            let url = URL(fileURLWithPath: ProjectFolder.working(root)).appending(path: path)
            guard let ours = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let shown = SubprocessOutput.git(["-C", root, "show", "HEAD:\(path)"])
            guard shown.status == 0 else { return nil }
            entries.append(Entry(path: path, ours: ours, base: shown.output))
        }
        guard !entries.isEmpty,
              SubprocessOutput.git(["-C", root, "checkout", "--"] + paths).status == 0 else { return nil }
        return entries
    }

    /// Merges each set-aside file's edits onto what the file holds now, and
    /// writes it. Returns one line per file whose edits could not all be
    /// kept, for the run's log.
    @discardableResult
    package static func restore(_ entries: [Entry], root: String) -> [String] {
        var lost: [String] = []
        for entry in entries {
            let url = URL(fileURLWithPath: ProjectFolder.working(root)).appending(path: entry.path)
            let theirs = (try? String(contentsOf: url, encoding: .utf8)) ?? entry.base
            let merged = threeWay(ours: entry.ours, base: entry.base, theirs: theirs,
                                  union: (entry.path as NSString).lastPathComponent != "BACKLOG.md")
            let text = merged ?? theirs
            if merged == nil { lost.append("\(entry.path): its uncommitted edits conflicted with the merge and were not kept") }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                lost.append("\(entry.path): could not be written back (\(error.localizedDescription))")
            }
        }
        return lost
    }

    /// `git merge-file`'s answer: nil on a conflict unless `union` keeps both
    /// sides, or when git could not be run.
    package static func threeWay(ours: String, base: String, theirs: String, union: Bool) -> String? {
        if ours == base { return theirs }
        if theirs == base { return ours }
        let dir = FileManager.default.temporaryDirectory.appending(path: "kiteloop-notes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (name, text) in [("ours", ours), ("base", base), ("theirs", theirs)] {
                try text.write(to: dir.appending(path: name), atomically: true, encoding: .utf8)
            }
        } catch { return nil }
        let paths = ["ours", "base", "theirs"].map { dir.appending(path: $0).path(percentEncoded: false) }
        let result = SubprocessOutput.git(["merge-file", "-p"] + (union ? ["--union"] : []) + paths)
        return result.status == 0 ? result.output : nil
    }
}
