import Foundation

/// The paths whose change always waits for a person at the approval gate,
/// even in a project that approves its own review-passed runs.
///
/// Some files are locked by agreement rather than by any check a run could
/// fail: a pre-registration written before the data was seen, the rules a
/// study is judged by, a vendored copy of a gate's own scripts. A reviewer can
/// pass an edit to one of them on its merits and still be wrong to, because
/// the point of the file is that nobody edits it unseen. With
/// `approveReviewPassedRuns` on, two such edits merged with nobody involved.
///
/// Not the retired `protectedPaths` setting, which refused a run outright
/// unless its item claimed the path with `touches:`. This refuses nothing: the
/// run's work stands, and only the gate's clearing itself is withheld.
package enum ApprovalPaths {

    /// What a project holds until it says otherwise.
    package static let defaults = ["**/PREREG*.md"]

    /// The first of `changed` that one of `globs` matches, or nil. Globs are
    /// `VerifyCoverage.matches`'s: repo-relative, anchored, `**` spans `/`.
    package static func firstProtected(_ changed: [String], globs: [String]) -> String? {
        let globs = globs.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !globs.isEmpty else { return nil }
        return changed.first { path in globs.contains { VerifyCoverage.matches(glob: $0, path: path) } }
    }

    /// The reason a run waits, as the log, the Notes and the gate say it.
    package static func reason(_ path: String) -> String {
        "touches a protected path: \(path)"
    }

    /// Why `globs` can't be saved, or nil. An empty list is allowed — it is
    /// how a project says none of its files need a person.
    package static func problem(with globs: [String]) -> String? {
        if globs.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return "an approval path must not be blank"
        }
        if let absolute = globs.first(where: { $0.hasPrefix("/") }) {
            return "an approval path is repo-relative; \"\(absolute)\" starts with /"
        }
        return nil
    }
}
