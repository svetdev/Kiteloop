import Foundation

/// What a reviewer that cannot use tools is handed in its prompt, because it
/// cannot go and read it: the run's diff, the item's detail file, the files
/// the item's verify and Validation name, and the verify the app already ran.
///
/// A tool-capable reviewer is told where the branch is checked out and reads
/// the diff itself. A Copilot or Ollama reviewer gets the conversation and
/// nothing else — `sendToolResult` is a no-op in both runtimes — so a prompt
/// that only says where the work is asks it to approve a diff it never saw.
/// Everything it judges has to be in this block.
///
/// Cut to a budget, and the cut is said out loud: a reviewer told it has the
/// whole diff when it has half of it would pass the half it saw.
package enum ToollessReviewEvidence {

    /// How much evidence, in characters, a tool-less reviewer's prompt carries.
    ///
    /// The Copilot bridge does not report what its model accepts — its `ping`
    /// lists model ids, not `maxInputTokens` — so this is a constant rather
    /// than a reading. Copilot's chat models in VS Code accept upwards of 64k
    /// input tokens; at about four characters a token this is ~40k, which
    /// leaves room for the reviewer prompt itself, the agent's system prompt,
    /// and the follow-up ask that resends the whole conversation when a verdict
    /// comes back unreadable.
    package static let defaultBudget = 160_000

    /// One file's section of a unified diff, `diff --git` header included.
    package struct FileDiff: Equatable, Sendable {
        package let path: String
        package let patch: String

        package init(path: String, patch: String) {
            self.path = path
            self.patch = patch
        }
    }

    /// A file's contents, by its path in the worktree.
    package struct NamedFile: Equatable, Sendable {
        package let path: String
        package let contents: String

        package init(path: String, contents: String) {
            self.path = path
            self.contents = contents
        }
    }

    /// Splits `git diff` output into one section per file, keyed by the
    /// `b/` side of each `diff --git a/… b/…` header. Text before the first
    /// header belongs to no file and is dropped.
    package static func splitUnifiedDiff(_ raw: String) -> [FileDiff] {
        var sections: [FileDiff] = []
        var path: String?
        var lines: [Substring] = []
        func close() {
            if let path { sections.append(FileDiff(path: path, patch: lines.joined(separator: "\n"))) }
        }
        for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                close()
                path = line.range(of: " b/").map { String(line[$0.upperBound...]) }
                lines = [line]
            } else if path != nil {
                lines.append(line)
            }
        }
        close()
        return sections
    }

    /// A brand-new, untracked file as the section `git diff` would have
    /// written for it had it been added: every line an addition.
    package static func newFileDiff(path: String, contents: String) -> FileDiff {
        let body = contents.split(separator: "\n", omittingEmptySubsequences: false)
        let lines = (contents.hasSuffix("\n") ? body.dropLast() : body[...]).map { "+" + $0 }
        let header = ["diff --git a/\(path) b/\(path)", "new file", "--- /dev/null", "+++ b/\(path)"]
        return FileDiff(path: path, patch: (header + lines).joined(separator: "\n"))
    }

    /// Relative file paths named in `texts` — the item's verify commands and
    /// Validation lines — in the order first named. A path is a token with a
    /// `/` or a file extension, stripped of quotes, backticks and trailing
    /// punctuation; options, URLs, absolute paths and paths that climb out of
    /// the tree with `..` are not files of the run.
    package static func namedPaths(in texts: [String]) -> [String] {
        var seen = Set<String>()
        var paths: [String] = []
        for text in texts {
            for token in text.split(whereSeparator: { $0.isWhitespace || $0 == "=" || $0 == "," }) {
                let candidate = cleanToken(token)
                guard looksLikeRelativePath(candidate), seen.insert(candidate).inserted else { continue }
                paths.append(candidate)
            }
        }
        return paths
    }

    private static func cleanToken(_ token: Substring) -> String {
        let quotes = CharacterSet(charactersIn: "`'\"()[]")
        let trailing = CharacterSet(charactersIn: ".:;")
        return token.trimmingCharacters(in: quotes).trimmingCharacters(in: trailing).trimmingCharacters(in: quotes)
    }

    private static func looksLikeRelativePath(_ token: String) -> Bool {
        guard !token.isEmpty, !token.hasPrefix("-"), !token.hasPrefix("/"), !token.hasPrefix("~"),
              !token.contains("://"), !token.contains("*"), !token.contains("$"),
              !token.split(separator: "/").contains("..") else { return false }
        let last = token.split(separator: "/").last.map(String.init) ?? token
        guard let dot = last.lastIndex(of: "."), dot != last.startIndex else { return false }
        // An extension is two or more characters led by a letter: `md`, `json`,
        // `py` — not the `2` of a version or the `g` of "e.g.".
        let ext = last[last.index(after: dot)...]
        return ext.count >= 2 && ext.first?.isLetter == true
    }

    /// The block put in the reviewer's prompt, at most `budget` characters
    /// of evidence. The verify's record and the detail file go first, whole —
    /// they are short and say what the run was for; then the diff, file by
    /// file, until the budget is spent; then each named file the diff left
    /// room for. Whatever did not fit is counted on a `truncated:` line.
    package static func block(diffs: [FileDiff], detail: String?, namedFiles: [NamedFile],
                              verifyNote: String?, budget: Int = defaultBudget) -> String {
        var sections = ["## Evidence (inlined — you cannot open files or run commands)"]
        sections += headSections(detail: detail, verifyNote: verifyNote)
        var remaining = budget - sections.reduce(0) { $0 + $1.count }
        let diff = pack(diffs.map { ($0.path, fenced($0.patch, language: "diff"), lineCount($0.patch)) },
                        remaining: &remaining)
        sections.append("### The diff\n" + (diff.included.isEmpty ? "(no changes)" : diff.included.joined(separator: "\n\n")))
        let files = pack(namedFiles.map { ($0.path, "`\($0.path)`\n" + fenced($0.contents, language: ""),
                                           lineCount($0.contents)) }, remaining: &remaining)
        if !files.included.isEmpty {
            sections.append("### Files the verify and Validation name\n" + files.included.joined(separator: "\n\n"))
        }
        if let line = truncationLine(diffOmitted: diff.omitted, filesOmitted: files.omitted) {
            sections.append(line)
        }
        return sections.joined(separator: "\n\n")
    }

    private static func headSections(detail: String?, verifyNote: String?) -> [String] {
        var sections: [String] = []
        if let verifyNote, !verifyNote.isEmpty {
            sections.append("### The verify, as Kiteloop ran it on this tree\n" + verifyNote)
        }
        if let detail, !detail.isEmpty {
            sections.append("### The item's detail file\n" + fenced(detail, language: "markdown"))
        }
        return sections
    }

    private struct Packed {
        var included: [String] = []
        var omitted: [(path: String, lines: Int)] = []
    }

    /// Takes each section whole while it fits in `remaining`, and lists the
    /// rest — by path and line count — as omitted. A section that does not fit
    /// is skipped rather than cut mid-hunk; a smaller one after it may still fit.
    private static func pack(_ sections: [(path: String, text: String, lines: Int)],
                             remaining: inout Int) -> Packed {
        var packed = Packed()
        for section in sections {
            if section.text.count <= remaining {
                packed.included.append(section.text)
                remaining -= section.text.count
            } else {
                packed.omitted.append((section.path, section.lines))
            }
        }
        return packed
    }

    /// The line naming what the budget left out, or nil when nothing was.
    package static func truncationLine(diffOmitted: [(path: String, lines: Int)],
                                       filesOmitted: [(path: String, lines: Int)]) -> String? {
        let omitted = diffOmitted + filesOmitted
        guard !omitted.isEmpty else { return nil }
        let lines = omitted.reduce(0) { $0 + $1.lines }
        let names = omitted.map(\.path).joined(separator: ", ")
        return "truncated: \(omitted.count) files / \(lines) lines omitted to fit the prompt (\(names)). "
            + "You have not seen them: a criterion that rests on one of them is unconfirmed, not met."
    }

    private static func lineCount(_ text: String) -> Int {
        text.split(separator: "\n", omittingEmptySubsequences: false).count - (text.hasSuffix("\n") ? 1 : 0)
    }

    private static func fenced(_ text: String, language: String) -> String {
        let fence = text.contains("```") ? "````" : "```"
        return fence + language + "\n" + text + (text.hasSuffix("\n") ? "" : "\n") + fence
    }
}
