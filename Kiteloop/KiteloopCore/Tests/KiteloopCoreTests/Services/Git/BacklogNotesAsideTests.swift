import XCTest
@testable import KiteloopCore
import KiteloopTestSupport
@testable import KiteloopFoundation
@testable import KiteloopGit

/// Kiteloop's uncommitted run notes, set aside for a merge that changes the
/// same detail file and put back after it — the by-hand sequence a person ran
/// before every such approval.
final class BacklogNotesAsideTests: XCTestCase {
    private var repo: URL!
    private var root: String { repo.path(percentEncoded: false) }

    override func setUpWithError() throws {
        repo = try makeTemporaryDirectory(prefix: "notes-aside")
        try git(["init", "-q", "-b", "main"])
        try git(["config", "user.name", "Test"])
        try git(["config", "user.email", "test@example.invalid"])
        try FileManager.default.createDirectory(at: repo.appending(path: "backlog"), withIntermediateDirectories: true)
        try write("## What\n\nMeasure it.\n\n## Notes\n\n- day 1 — filed\n", to: "backlog/item.md")
        try git(["add", "-A"])
        try git(["commit", "-q", "-m", "start"])
    }

    @discardableResult
    private func git(_ arguments: [String]) throws -> String {
        let result = SubprocessOutput.runWithDeadline(executable: "/usr/bin/git",
                                                      arguments: ["-C", root] + arguments, timeout: 60)
        XCTAssertEqual(result.status, 0, "git \(arguments.joined(separator: " ")): \(result.output)")
        return result.output
    }

    private func write(_ text: String, to path: String) throws {
        try text.write(to: repo.appending(path: path), atomically: true, encoding: .utf8)
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: repo.appending(path: path), encoding: .utf8)
    }

    func testOnlyTheBacklogAndDetailFilesAreKiteloops() {
        XCTAssertTrue(BacklogNotesAside.isBacklogFile("BACKLOG.md"))
        XCTAssertTrue(BacklogNotesAside.isBacklogFile("backlog/item.md"))
        XCTAssertTrue(BacklogNotesAside.isBacklogFile("sub/backlog/item.md"))
        XCTAssertFalse(BacklogNotesAside.isBacklogFile("README.md"))
        XCTAssertFalse(BacklogNotesAside.isBacklogFile("backlog/data.csv"))
    }

    func testNotesSurviveAMergeThatChangesTheSameDetailFile() throws {
        // The branch rewrites the What; the main tree holds an uncommitted note.
        try git(["checkout", "-q", "-b", "kiteloop/item"])
        try write("## What\n\nMeasure it twice.\n\n## Notes\n\n- day 1 — filed\n", to: "backlog/item.md")
        try git(["commit", "-q", "-am", "the item's work"])
        try git(["checkout", "-q", "main"])
        try write("## What\n\nMeasure it.\n\n## Notes\n\n- day 1 — filed\n- day 2 — run started\n", to: "backlog/item.md")

        let aside = try XCTUnwrap(BacklogNotesAside.setAside(["backlog/item.md"], root: root))
        XCTAssertTrue(try git(["status", "--porcelain"]).isEmpty, "the file is back at HEAD for the merge")
        try git(["merge", "-q", "--ff-only", "kiteloop/item"])
        XCTAssertTrue(BacklogNotesAside.restore(aside, root: root).isEmpty)

        XCTAssertEqual(try read("backlog/item.md"),
                       "## What\n\nMeasure it twice.\n\n## Notes\n\n- day 1 — filed\n- day 2 — run started\n")
    }

    func testNotesBothSidesAppendedAreBothKept() {
        let base = "## Notes\n\n- one\n"
        let merged = BacklogNotesAside.threeWay(ours: base + "- ours\n", base: base, theirs: base + "- theirs\n", union: true)
        XCTAssertEqual(merged.map { Set($0.split(separator: "\n").map(String.init)) }, Set(["## Notes", "- one", "- ours", "- theirs"]))
        XCTAssertNil(BacklogNotesAside.threeWay(ours: base + "- ours\n", base: base, theirs: base + "- theirs\n", union: false))
    }

    func testAMissingFileSetsNothingAside() {
        XCTAssertNil(BacklogNotesAside.setAside(["backlog/none.md"], root: root))
    }
}
