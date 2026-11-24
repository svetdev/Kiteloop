import KiteloopTestSupport
import XCTest
@testable import KiteloopCore
@testable import KiteloopGit

/// A repository's worktrees as git lists them, where each stands, and what a
/// removal will and will not take.
final class WorktreeInventoryTests: XCTestCase {

    private let mainHead = String(repeating: "a", count: 40)
    private let context = WorktreeInventory.Context(
        projectRoot: URL(filePath: "/repo"), inUse: ["/repo/.kiteloop/worktrees/running"])

    /// A repository with its own checkout and five worktrees: one landed and
    /// clean, one with commits of its own, one with uncommitted files, one a
    /// run is in, and one git cannot read.
    private final class Repository: @unchecked Sendable {
        var removed: Set<String> = []
        var refusesRemoval = false
        let mainHead: String

        init(mainHead: String) { self.mainHead = mainHead }

        private var worktrees: [(path: String, head: String, branch: String)] {
            [("/hand/landed", "b1", "fix/landed"), ("/hand/ahead", "b2", "try/ahead"), ("/hand/dirty", "b3", "wip/dirty"),
             ("/repo/.kiteloop/worktrees/running", "b4", "kiteloop/running"), ("/hand/unread", "b5", "odd/unread")]
                .filter { !removed.contains($0.path) }
        }

        var porcelain: String {
            (["worktree /repo\nHEAD \(mainHead)\nbranch refs/heads/main"]
             + worktrees.map { "worktree \($0.path)\nHEAD \($0.head)\nbranch refs/heads/\($0.branch)" })
                .joined(separator: "\n\n") + "\n"
        }

        func answer(_ call: ScriptedSubprocessRunner.Call) -> ScriptedSubprocessRunner.Answer {
            let arguments = call.arguments
            if arguments.contains("list") { return .init(output: porcelain) }
            if arguments.contains("rev-list") { return aheadAnswer(arguments.last ?? "") }
            if arguments.contains("status") { return statusAnswer(arguments[1]) }
            if arguments.contains("log") { return .init(output: "1800000000\n") }
            if arguments.contains("remove"), !refusesRemoval { removed.insert(arguments.last ?? "") }
            return .init(status: arguments.contains("remove") && refusesRemoval ? 1 : 0)
        }

        private func aheadAnswer(_ range: String) -> ScriptedSubprocessRunner.Answer {
            if range.hasSuffix("b5") { return .init(status: 128) }
            return .init(output: range.hasSuffix("b2") ? "3\n" : "0\n")
        }

        private func statusAnswer(_ path: String) -> ScriptedSubprocessRunner.Answer {
            .init(output: path == "/hand/dirty" ? " M a.swift\n?? b.swift\n" : "")
        }
    }

    private func scripted<T>(_ repository: Repository, _ body: () -> T) async -> (T, [ScriptedSubprocessRunner.Call]) {
        let runner = ScriptedSubprocessRunner { repository.answer($0) }
        let result = await withScriptedSubprocesses(runner) { body() }
        return (result, runner.calls)
    }

    // MARK: - What git lists

    func testEachBlockOfTheListingIsOneWorktree() {
        let listed = WorktreeInventory.parse("""
        worktree /repo
        HEAD aaaa
        branch refs/heads/main

        worktree /hand/detached
        HEAD bbbb
        detached

        worktree /hand/locked
        HEAD cccc
        branch refs/heads/keep/this
        locked on a removable disk

        worktree /hand/gone
        HEAD dddd
        branch refs/heads/old
        prunable gitdir file points to non-existent location

        """)

        XCTAssertEqual(listed.map(\.path), ["/repo", "/hand/detached", "/hand/locked", "/hand/gone"])
        XCTAssertEqual(listed.map(\.branch), ["main", nil, "keep/this", "old"])
        XCTAssertEqual(listed[2].locked, "on a removable disk")
        XCTAssertNil(listed[1].locked)
        XCTAssertNotNil(listed[3].prunable)
        XCTAssertEqual(WorktreeInventory.parse(""), [])
    }

    // MARK: - Where a worktree stands

    func testTheFirstRuleThatAppliesDecides() {
        func standing(_ change: (inout WorktreeInventory.Facts) -> Void) -> WorktreeEntry.Standing {
            var facts = WorktreeInventory.Facts()
            change(&facts)
            return WorktreeInventory.standing(facts)
        }

        XCTAssertEqual(standing { _ in }, .removable)
        XCTAssertEqual(standing { $0.isMain = true; $0.commitsAhead = 4 }, .main)
        XCTAssertEqual(standing { $0.inUse = true; $0.uncommittedFiles = 2 }, .inUse)
        XCTAssertEqual(standing { $0.holdsBacklog = true; $0.inUse = true },
                       .keep(reason: "it is the checkout of the project's backlog"),
                       "the backlog's own checkout is kept whatever else is true of it")
        XCTAssertEqual(standing { $0.locked = "" }, .keep(reason: "locked"))
        XCTAssertEqual(standing { $0.locked = "on a removable disk" }, .keep(reason: "locked: on a removable disk"))
        XCTAssertEqual(standing { $0.commitsAhead = 1; $0.base = "main" }, .keep(reason: "1 commit not on main"))
        XCTAssertEqual(standing { $0.commitsAhead = 3; $0.uncommittedFiles = 2; $0.base = "main" },
                       .keep(reason: "3 commits not on main"), "what is committed is named before what is not")
        XCTAssertEqual(standing { $0.uncommittedFiles = 2 }, .keep(reason: "2 uncommitted files"))
        XCTAssertEqual(standing { $0.commitsAhead = 2; $0.base = String(repeating: "a", count: 40) },
                       .keep(reason: "2 commits not on aaaaaaa"))
        XCTAssertEqual(standing { $0.gone = true }, .removable, "a record with no directory holds nothing")
    }

    func testWhatCouldNotBeReadIsKept() {
        var facts = WorktreeInventory.Facts()
        facts.commitsAhead = nil

        XCTAssertEqual(WorktreeInventory.standing(facts),
                       .keep(reason: "git could not read it, so what it holds is not known"))
    }

    // MARK: - Reading a repository

    func testEveryWorktreeIsListedWithWhereItStands() async throws {
        let (entries, calls) = await scripted(Repository(mainHead: mainHead)) { WorktreeInventory.read(context) }

        let all = try XCTUnwrap(entries)
        XCTAssertEqual(all.map(\.standing), [
            .main, .removable, .keep(reason: "3 commits not on aaaaaaa"), .keep(reason: "2 uncommitted files"), .inUse,
            .keep(reason: "git could not read it, so what it holds is not known")])
        XCTAssertEqual(all.map(\.isManaged), [false, false, false, false, true, false])
        XCTAssertEqual(all[1].branch, "fix/landed")
        XCTAssertEqual(all[1].lastCommit, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(all[2].commitsAhead, 3)
        XCTAssertEqual(all[3].uncommittedFiles, 2)
        XCTAssertTrue(calls.contains { $0.arguments == ["-C", "/repo", "rev-list", "--count", "\(mainHead)..b2"] },
                      "with no base named, commits are counted against the project's own checkout")
    }

    func testANamedBaseIsWhatCommitsAreCountedAgainst() async {
        let named = WorktreeInventory.Context(projectRoot: URL(filePath: "/repo"), base: "develop")

        let (_, calls) = await scripted(Repository(mainHead: mainHead)) { WorktreeInventory.read(named) }

        XCTAssertTrue(calls.contains { $0.arguments.last == "develop..b1" })
    }

    func testAFolderGitCannotListHasNoInventory() async {
        let runner = ScriptedSubprocessRunner { _ in .init(status: 128) }

        let entries = await withScriptedSubprocesses(runner) { WorktreeInventory.read(context) }

        XCTAssertNil(entries)
    }

    func testAnEntryIsReportedWithItsReason() async throws {
        let (entries, _) = await scripted(Repository(mainHead: mainHead)) { WorktreeInventory.read(context) }
        let ahead = try XCTUnwrap(entries)[2].json

        XCTAssertEqual(ahead["standing"] as? String, "keep")
        XCTAssertEqual(ahead["reason"] as? String, "3 commits not on aaaaaaa")
        XCTAssertEqual(ahead["branch"] as? String, "try/ahead")
        XCTAssertEqual(ahead["commitsAhead"] as? Int, 3)
        XCTAssertEqual(ahead["lastCommit"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertEqual(try XCTUnwrap(entries)[1].json["standing"] as? String, "removable")
        XCTAssertNil(try XCTUnwrap(entries)[1].json["reason"])
    }

    // MARK: - Removing

    func testAWorktreeNothingWouldBeLostWithIsRemovedAndItsBranchKept() async throws {
        let repository = Repository(mainHead: mainHead)

        let (result, calls) = await scripted(repository) { WorktreeInventory.remove(path: "/hand/landed/", context) }

        XCTAssertEqual(try result.get().branch, "fix/landed")
        XCTAssertEqual(repository.removed, ["/hand/landed"])
        let removal = try XCTUnwrap(calls.first { $0.arguments.contains("remove") })
        XCTAssertEqual(removal.arguments, ["-C", "/repo", "worktree", "remove", "/hand/landed"])
        XCTAssertFalse(calls.contains { $0.arguments.contains("--force") || $0.arguments.contains("-D") },
                       "nothing is forced, and no branch is deleted")
    }

    func testAWorktreeThatHoldsSomethingIsRefusedWithWhat() async {
        func refusal(_ path: String) async -> String? {
            let repository = Repository(mainHead: mainHead)
            let (result, calls) = await scripted(repository) { WorktreeInventory.remove(path: path, context) }
            XCTAssertFalse(calls.contains { $0.arguments.contains("remove") }, path)
            guard case .failure(let refusal) = result else { return nil }
            return refusal.reason
        }

        let ahead = await refusal("/hand/ahead")
        let dirty = await refusal("/hand/dirty")
        let running = await refusal("/repo/.kiteloop/worktrees/running")
        let main = await refusal("/repo")
        let unknown = await refusal("/somewhere/else")

        XCTAssertEqual(ahead, "3 commits not on aaaaaaa")
        XCTAssertEqual(dirty, "2 uncommitted files")
        XCTAssertEqual(running, "a run is working in it")
        XCTAssertEqual(main, "it is the project's own checkout")
        XCTAssertEqual(unknown, "no worktree of this project is at /somewhere/else")
    }

    func testARemovalGitRefusesIsReportedAsNotDone() async {
        let repository = Repository(mainHead: mainHead)
        repository.refusesRemoval = true

        let (result, _) = await scripted(repository) { WorktreeInventory.remove(path: "/hand/landed", context) }

        XCTAssertEqual(result, .failure(WorktreeInventory.Refusal(reason: "git would not remove it")))
    }

    func testRemovingFromAFolderGitCannotListIsRefused() async {
        let runner = ScriptedSubprocessRunner { _ in .init(status: 128) }

        let result = await withScriptedSubprocesses(runner) { WorktreeInventory.remove(path: "/hand/landed", context) }

        XCTAssertEqual(result, .failure(WorktreeInventory.Refusal(reason: "git could not list this project's worktrees")))
    }

    func testRemovingAllTakesOnlyTheOnesNothingWouldBeLostWith() async throws {
        let repository = Repository(mainHead: mainHead)

        let (removed, _) = await scripted(repository) { WorktreeInventory.removeAllRemovable(context) }

        XCTAssertEqual(try XCTUnwrap(removed).map(\.path), ["/hand/landed"])
        XCTAssertEqual(repository.removed, ["/hand/landed"])
    }
}
