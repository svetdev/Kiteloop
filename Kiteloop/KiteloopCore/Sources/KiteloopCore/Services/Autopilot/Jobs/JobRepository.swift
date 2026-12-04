import Foundation
import KiteloopBacklog
import KiteloopFoundation

/// What a job reads from and writes to the project's repository: the command,
/// from the committed detail file only; the verify, run at the project root;
/// and the commit of the `commit:` paths and nothing else.
///
/// Synchronous — each call runs git or a verify to completion — so call it
/// off the main actor.
package enum JobRepository {

    /// The job the detail file at `detail` describes as committed on the
    /// branch its repository has checked out — for a detail kept in the
    /// project, the branch runs land on.
    ///
    /// Never the working copy: a job runs a shell command unattended for
    /// hours, so what runs is what was committed and could be reviewed, not
    /// an edit made since — by a person or by an agent's run.
    package static func committedSpec(detail: URL) -> Result<JobSpec, Refusal> {
        let directory = detail.deletingLastPathComponent().path(percentEncoded: false)
        let name = detail.lastPathComponent
        let branch = SubprocessOutput.git(["-C", directory, "symbolic-ref", "--quiet", "--short", "HEAD"])
        guard branch.status == 0 else {
            return .failure(Refusal("the repository holding \(name) is not on a branch — check out the branch runs land on"))
        }
        // `HEAD:./name` is the path relative to `-C`, so it needs no repository root.
        let shown = SubprocessOutput.git(["-C", directory, "show", "HEAD:./\(name)"])
        guard shown.status == 0 else {
            return .failure(Refusal("\(name) is not committed on \(trimmed(branch.output)) — commit it first"))
        }
        guard let spec = BacklogParser.parseDetail(shown.output, fallbackID: "job")?.job else {
            return .failure(Refusal("the committed \(name) has no `run:` in its frontmatter"))
        }
        return .success(spec)
    }

    /// The verify commands of the detail file as committed — the same file
    /// and the same rule as `committedSpec(detail:)`. Empty when it has none
    /// or cannot be read; `committedSpec` is what refuses an unreadable one.
    package static func committedVerify(detail: URL) -> [String] {
        let directory = detail.deletingLastPathComponent().path(percentEncoded: false)
        let shown = SubprocessOutput.git(["-C", directory, "show", "HEAD:./\(detail.lastPathComponent)"])
        guard shown.status == 0 else { return [] }
        return BacklogParser.parseDetail(shown.output, fallbackID: "job")?.verifyCommands.map(\.cmd) ?? []
    }

    /// Runs each verify command at `root` with `/bin/sh -c`, stopping at the
    /// first that fails. Nil when every one passed — or there were none.
    package static func verify(_ commands: [String], root: URL, timeout: TimeInterval) -> Refusal? {
        for command in commands where !command.trimmingCharacters(in: .whitespaces).isEmpty {
            let result = SubprocessOutput.runWithDeadline(executable: "/bin/sh", arguments: ["-c", command],
                                                          directory: root,
                                                          environment: JobProcess.environment(projectRoot: root),
                                                          timeout: timeout)
            guard result.status != 0 else { continue }
            let how = result.timedOut ? "timed out after \(Int(timeout))s" : "exited \(result.status)"
            let tail = result.output.split(separator: "\n").suffix(5).joined(separator: "\n")
            return Refusal("verify `\(command)` \(how)" + (tail.isEmpty ? "" : ":\n\(tail)"))
        }
        return nil
    }

    /// Commits `paths` at `root` with `message`, and only them — other
    /// changes in the tree, staged or not, are left as they were.
    ///
    /// Success with nil when the paths hold no change: a pass whose output
    /// matched the last one has nothing to commit, and that is not a failure.
    package static func commit(_ paths: [String], root: URL, message: String) -> Result<String?, Refusal> {
        guard !paths.isEmpty else { return .success(nil) }
        let path = root.path(percentEncoded: false)
        let added = SubprocessOutput.git(["-C", path, "add", "--"] + paths)
        guard added.status == 0 else {
            return .failure(Refusal("git add of \(paths.joined(separator: ", ")) failed — is each path there?"))
        }
        let staged = SubprocessOutput.git(["-C", path, "diff", "--cached", "--quiet", "--"] + paths)
        guard staged.status != 0 else { return .success(nil) }
        let committed = SubprocessOutput.git(["-C", path, "commit", "--quiet", "-m", message, "--"] + paths)
        guard committed.status == 0 else { return .failure(Refusal("git commit of the job's output failed")) }
        let head = SubprocessOutput.git(["-C", path, "rev-parse", "--short", "HEAD"])
        return .success(trimmed(head.output))
    }

    /// Why a step did not go ahead, in a sentence for the item's Notes.
    package struct Refusal: Error, Equatable, CustomStringConvertible {
        package let description: String
        package init(_ description: String) { self.description = description }
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
