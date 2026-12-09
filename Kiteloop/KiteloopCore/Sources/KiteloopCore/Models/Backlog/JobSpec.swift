import Foundation

/// What a `flow:job` item runs, read off its detail file's frontmatter:
///
/// ```yaml
/// ---
/// run: "./scripts/full-lint-pass.sh --all"
/// commit:
///   - reports/lint-pass.json
///   - reports/LINT.md
/// minFreeGB: 20
/// timeout: 6h
/// ---
/// ```
///
/// A job is one shell command with no agent: a pass that takes hours, which a
/// worker's turn cannot hold — a background process a worker starts dies with
/// its run. Kiteloop starts the command at the project root, watches it, runs
/// the item's verify when it exits 0 and commits only the `commit:` paths.
package struct JobSpec: Codable, Equatable, Sendable {
    /// The one shell command, run by `/bin/sh -c` at the project root.
    package var run: String
    /// The paths committed on success, and nothing else. Empty commits nothing.
    package var commitPaths: [String]
    /// Free space, in gigabytes, the project's volume must have before the
    /// job starts. Nil checks nothing.
    package var minFreeGB: Double?
    /// How long the job may run before it is stopped and the item blocked.
    /// Nil lets it run until it exits.
    package var timeout: TimeInterval?

    package init(run: String, commitPaths: [String] = [], minFreeGB: Double? = nil,
                 timeout: TimeInterval? = nil) {
        self.run = run
        self.commitPaths = commitPaths
        self.minFreeGB = minFreeGB
        self.timeout = timeout
    }

    /// `90m`, `6h`, `2h30m`, `45s`, or a bare number of minutes. Nil for
    /// anything else, and for zero.
    package static func duration(_ text: String) -> TimeInterval? {
        let written = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let minutes = Double(written) { return minutes > 0 ? minutes * 60 : nil }
        guard let total = unitTotal(written), total > 0 else { return nil }
        return total
    }

    /// The seconds `written` adds up to as amounts each followed by `h`, `m`
    /// or `s`; nil for anything else, a trailing bare number included.
    private static func unitTotal(_ written: String) -> TimeInterval? {
        let units: [Character: Double] = ["h": 3600, "m": 60, "s": 1]
        var total = 0.0
        var digits = ""
        for character in written {
            if character.isNumber || character == "." { digits.append(character); continue }
            guard let unit = units[character], let amount = Double(digits) else { return nil }
            total += amount * unit
            digits = ""
        }
        return digits.isEmpty ? total : nil
    }
}
