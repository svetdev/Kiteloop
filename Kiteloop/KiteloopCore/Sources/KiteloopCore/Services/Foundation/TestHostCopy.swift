import Foundation

/// The copy of Kiteloop the unit suite builds to run beside the real one
/// (`scripts/run-unit-suite.sh --beside-app`). It has the app's name and icon
/// and its own settings, so a person who opens it by hand finds none of their
/// projects. Opened that way it hands over to the real app.
package enum TestHostCopy {
    /// What `--beside-app` adds to the bundle identifier (`BESIDE_APP_SUFFIX`).
    package static let suffix = ".tests"

    /// The real app's identifier, when `identifier` is the suite's copy and no
    /// test is running it: a person opened it. Nil for the app itself, for a
    /// test run, and for a bundle with no identifier.
    package static func realIdentifier(for identifier: String?, isTesting: Bool) -> String? {
        guard !isTesting, let identifier, identifier.hasSuffix(suffix) else { return nil }
        let real = String(identifier.dropLast(suffix.count))
        return real.isEmpty ? nil : real
    }

    /// Which of the real app's copies to open: the installed one, under one
    /// of `installed`, before a build left in a build folder.
    package static func pick(from copies: [URL], installed: [URL]) -> URL? {
        let folders = installed.map { $0.standardizedFileURL.path(percentEncoded: false) }
        return copies.first { copy in
            folders.contains(copy.standardizedFileURL.deletingLastPathComponent().path(percentEncoded: false))
        } ?? copies.first
    }
}
