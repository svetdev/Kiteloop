import Foundation

/// A routine filled in for a common job, for a person to adjust and save:
/// the form's fields, not a routine anyone has agreed to.
package enum RoutineStarter {
    /// The repositories named in what a person typed — `owner/name`, apart by
    /// commas or spaces. Anything else is left out: the names go into a shell
    /// command, so only what a repository can be called is taken.
    package static func repositories(in typed: String) -> [String] {
        typed.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init).filter(isRepository)
    }

    static func isRepository(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
        }
    }

    /// The check a pull-request watch runs: every open pull request of each
    /// repository on a line that changes when the pull request does — a new
    /// commit, a review decision, a draft made ready — and not otherwise.
    package static func pullRequestCheck(_ repositories: [String]) -> String {
        "for r in \(repositories.joined(separator: " ")); do r=$r \(pullRequestList); done"
    }

    /// One repository's open pull requests, a line each; `$r` names it.
    static let pullRequestList = #"""
        gh pr list -R $r --json number,title,isDraft,reviewDecision,headRefOid --jq '.[] | "\(env.r)#\(.number) \(.title) [\(if .isDraft then "draft" else (.reviewDecision // "") end)] \(.headRefOid[0:7])"'
        """#

    static let pullRequestPrompt = """
        Under this prompt is every open pull request in the repositories I watch, one per line: \
        repository, number, title, review state and head commit. Compare it with what you last \
        reported and tell me, in at most five short lines, only what is new: a pull request opened \
        or closed, new commits, a review decision. Name the repository and number on each line.
        """

    /// A draft that watches `repositories` for pull requests: every quarter
    /// of an hour in working hours, only when the list changed, a fresh chat
    /// each run, and silence when the agent has nothing new.
    package static func pullRequestWatch(_ repositories: [String], agent: String) -> RoutineDraft {
        var draft = RoutineDraft(agent: agent)
        draft.name = "PR watch"
        draft.prompt = pullRequestPrompt
        draft.precheck = pullRequestCheck(repositories)
        draft.whenChanged = true
        draft.pattern = .interval
        draft.everyMinutes = 15
        draft.conversation = .fresh
        draft.notify = .quiet
        return draft
    }
}
