import Foundation
import KiteloopFoundation

/// A job's `verify:` read before the job runs, so a verify that cannot pass is
/// found in seconds rather than after a run of hours.
///
/// A job's verify runs only once its command has finished. A verify that named
/// a flag its script does not have (`--check`) failed only then — and nearly
/// had forty-four runs of a long job started again to reach it. Two checks
/// that run nothing of the project's own:
///
/// - the shell parses it (`bash -n`);
/// - a Python script that reads its options with `argparse` lists every
///   `--flag` the verify passes it, in its own `--help`. Only such scripts:
///   `--help` is how argparse answers without doing anything, and any other
///   program might simply run.
///
/// Anything it cannot read — a `cd` to a computed directory, a script that is
/// not there yet, a `--help` that fails — is passed, not refused: this finds
/// mistakes, it does not judge commands it does not understand.
package enum VerifyPreflight {

    /// Why one of `commands` cannot pass, or nil.
    package static func problem(commands: [String], root: URL) -> String? {
        for command in commands {
            if let problem = syntaxProblem(command) ?? flagProblem(command, root: root) { return problem }
        }
        return nil
    }

    static func syntaxProblem(_ command: String) -> String? {
        let result = SubprocessOutput.runWithDeadline(executable: "/bin/bash", arguments: ["-n", "-c", command],
                                                      timeout: 10)
        guard result.status != 0, !result.timedOut else { return nil }
        let first = result.output.split(whereSeparator: \.isNewline).first.map(String.init) ?? "a syntax error"
        return "verify `\(command)` is not valid shell: \(first)"
    }

    /// One argparse script's call in `command`, checked against its `--help`.
    static func flagProblem(_ command: String, root: URL) -> String? {
        var directory = ProjectFolder.working(root)
        for segment in segments(command) {
            guard let program = segment.first else { continue }
            if program == "cd" {
                guard let next = cd(segment, from: directory, root: root) else { return nil }
                directory = next
                continue
            }
            guard let call = ScriptCall(segment), let help = argparseHelp(call.script, in: directory) else { continue }
            if let flag = call.flags.first(where: { !lists(help, $0) }) {
                return "verify passes \(flag) to \(call.script), whose --help lists no such option"
            }
        }
        return nil
    }

    /// Where a `cd` goes: a plain relative path, or the repository's top level
    /// the way a verify is told to write it. Nil for anything computed.
    static func cd(_ segment: [String], from directory: URL, root: URL) -> URL? {
        let target = segment.dropFirst().joined(separator: " ")
        if target == "$(git rev-parse --show-toplevel)" { return ProjectFolder.working(root) }
        guard segment.count == 2, !target.contains("$") else { return nil }
        return directory.appending(path: target)
    }

    /// A Python script and the long options passed to it.
    struct ScriptCall {
        let script: String
        let flags: [String]

        init?(_ tokens: [String]) {
            var rest = ArraySlice(tokens)
            if let first = rest.first, (first as NSString).lastPathComponent.hasPrefix("python") {
                rest = rest.dropFirst()
                while let option = rest.first, option.hasPrefix("-") {
                    rest = rest.dropFirst(["-X", "-W", "-c", "-m"].contains(option) ? 2 : 1)
                }
            }
            guard let script = rest.first, script.hasSuffix(".py") else { return nil }
            self.script = script
            flags = rest.dropFirst().filter { $0.hasPrefix("--") && $0.count > 2 }
                .map { String($0.split(separator: "=", maxSplits: 1)[0]) }
        }
    }

    /// The script's `--help`, when it is a script here that uses argparse.
    static func argparseHelp(_ script: String, in directory: URL) -> String? {
        let url = directory.appending(path: script)
        guard let source = try? String(contentsOf: url, encoding: .utf8), source.contains("argparse") else { return nil }
        let result = SubprocessOutput.runWithDeadline(executable: "/usr/bin/env",
                                                      arguments: ["python3", url.path(percentEncoded: false), "--help"],
                                                      directory: directory, timeout: 20)
        return result.status == 0 && !result.timedOut ? result.output : nil
    }

    /// Whether `help` lists `flag` as an option of its own, not as the start
    /// of a longer one.
    static func lists(_ help: String, _ flag: String) -> Bool {
        var search = help[...]
        while let range = search.range(of: flag) {
            let next = search[range.upperBound...].first
            if next.map({ !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) ?? true { return true }
            search = search[range.upperBound...]
        }
        return false
    }

    /// `command` as the simple commands it chains — split on `|`, `&&`, `||`
    /// and `;` — each as its words, quotes removed. Good enough to find a
    /// script and its options; not a shell parser.
    static func segments(_ command: String) -> [[String]] {
        var pieces = [command]
        for separator in ["&&", "||", "|", ";"] {
            pieces = pieces.flatMap { $0.components(separatedBy: separator) }
        }
        return pieces.map { piece in
            piece.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
        }.filter { !$0.isEmpty }
    }
}
