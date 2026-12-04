import XCTest
import KiteloopTestSupport
@testable import KiteloopCore
@testable import KiteloopFoundation
@testable import KiteloopSettings
@testable import KiteloopBacklog
@testable import KiteloopRoutines

/// Several projects in one folder (ADR-0006): a named project's root is a
/// state folder inside the folder it works in, and only a path that *is* such
/// a root is ever read as its folder.
final class ProjectFolderTests: XCTestCase {

    // MARK: - Paths

    func testANamedRootWorksInItsFolder() {
        let root = ProjectFolder.root(folder: URL(fileURLWithPath: "/work/notes"), name: "assistant")
        XCTAssertEqual(root.path(percentEncoded: false), "/work/notes/.kiteloop/projects/assistant/")
        XCTAssertEqual(ProjectFolder.working(root).path(percentEncoded: false), "/work/notes/")
        XCTAssertEqual(ProjectFolder.name(of: root), "assistant")
        XCTAssertTrue(ProjectFolder.isNamedRoot(root))
        XCTAssertEqual(ProjectFolder.working("/work/notes/.kiteloop/projects/assistant"), "/work/notes")
        XCTAssertEqual(ProjectFolder.working("/work/notes/.kiteloop/projects/assistant/"), "/work/notes")
    }

    func testAnyOtherPathIsItself() {
        for path in ["/work/notes", "/work/notes/.kiteloop", "/work/notes/.kiteloop/projects",
                     "/.kiteloop/projects/assistant", "relative/path"] {
            XCTAssertEqual(ProjectFolder.working(path), path, path)
            XCTAssertNil(ProjectFolder.split(path), path)
        }
    }

    /// A worktree or a file in a named project's state is a real path: mapping
    /// it to the folder would put a run's work in the wrong tree.
    func testAPathUnderANamedRootIsNotMapped() {
        let worktree = "/work/notes/.kiteloop/projects/assistant/.kiteloop/worktrees/item-1"
        XCTAssertEqual(ProjectFolder.working(worktree), worktree)
    }

    func testNamedProjectsAreNotNested() {
        XCTAssertNil(ProjectFolder.split("/work/notes/.kiteloop/projects/a/.kiteloop/projects/b"))
    }

    func testAnInvalidNameIsNoNamedRoot() {
        for name in ["Assistant", "-lead", "has space", "dot.name", "", String(repeating: "a", count: 65)] {
            XCTAssertFalse(ProjectFolder.isValidName(name), name)
            XCTAssertNil(ProjectFolder.split("/work/notes/.kiteloop/projects/\(name)"), name)
        }
        XCTAssertTrue(ProjectFolder.isValidName("team-2"))
    }

    func testOnlyAnArgumentThatIsANamedRootIsReplaced() {
        let root = "/work/notes/.kiteloop/projects/assistant"
        XCTAssertEqual(ProjectFolder.working(arguments: ["-C", root, "status", "\(root)/.kiteloop/worktrees/x"]),
                       ["-C", "/work/notes", "status", "\(root)/.kiteloop/worktrees/x"])
    }

    func testTheNamedProjectsOfAFolderAreItsValidSubdirectories() throws {
        let folder = try makeTemporaryDirectory()
        for name in ["zeta", "assistant", "Bad Name"] {
            try FileManager.default.createDirectory(at: folder.appending(path: ".kiteloop/projects/\(name)"),
                                                    withIntermediateDirectories: true)
        }
        try Data().write(to: folder.appending(path: ".kiteloop/projects/file"))
        XCTAssertEqual(ProjectFolder.names(in: folder), ["assistant", "zeta"])
        XCTAssertEqual(ProjectFolder.names(in: folder.appending(path: "missing")), [])
    }

    // MARK: - Branches and refs

    func testANamedProjectsBranchesAndRefsCarryItsName() {
        let named = ProjectFolder.root(folder: URL(fileURLWithPath: "/work/notes"), name: "assistant")
        XCTAssertEqual(ProjectFolder.branchPrefix(projectRoot: named), "kiteloop-assistant/")
        XCTAssertEqual(ProjectFolder.refNamespace(projectRoot: named), "refs/kiteloop-assistant")
        XCTAssertEqual(BacklogBranch.branchName(projectRoot: named), "kiteloop-assistant/backlog")
    }

    func testTheFoldersOwnProjectKeepsTheBranchesItAlwaysHad() {
        let folder = URL(fileURLWithPath: "/work/notes")
        XCTAssertEqual(ProjectFolder.branchPrefix(projectRoot: folder), "kiteloop/")
        XCTAssertEqual(ProjectFolder.branchPrefix(projectRoot: nil), "kiteloop/")
        XCTAssertEqual(ProjectFolder.refNamespace(projectRoot: folder), "refs/kiteloop")
        XCTAssertEqual(BacklogBranch.branchName(projectRoot: folder), BacklogBranch.branchName)
    }

    // MARK: - Child processes

    func testAChildPointedAtANamedRootRunsInTheFolder() async throws {
        let root = "/work/notes/.kiteloop/projects/assistant"
        let runner = ScriptedSubprocessRunner()
        await withScriptedSubprocesses(runner) {
            _ = SubprocessOutput.git(["-C", root, "status"])
            _ = try? SubprocessOutput.run(executable: "/bin/echo", arguments: [], directory: URL(fileURLWithPath: root))
            _ = SubprocessOutput.runWithDeadline(executable: "/bin/echo", arguments: [],
                                                 directory: URL(fileURLWithPath: root), timeout: 5)
        }
        XCTAssertEqual(runner.calls.first?.arguments, ["-C", "/work/notes", "status"])
        XCTAssertEqual(runner.calls.dropFirst().map { $0.directory?.path(percentEncoded: false) },
                       ["/work/notes/", "/work/notes/"])
    }

    // MARK: - The project

    func testANamedProjectIsNamedAndReadsTheFoldersVerifyMap() {
        let folder = URL(fileURLWithPath: "/work/notes", isDirectory: true)
        let project = KiteloopProject(rootURL: ProjectFolder.root(folder: folder, name: "assistant"))
        XCTAssertTrue(project.isNamed)
        XCTAssertEqual(project.name, "assistant")
        XCTAssertEqual(project.workingURL.path(percentEncoded: false), "/work/notes/")
        XCTAssertEqual(project.verifyMapURL.path(percentEncoded: false), "/work/notes/kiteloop-verify.json")
        XCTAssertEqual(project.kiteloopDirURL.path(percentEncoded: false),
                       "/work/notes/.kiteloop/projects/assistant/.kiteloop")
        XCTAssertNotEqual(project.id, KiteloopProject(rootURL: folder).id)

        let own = KiteloopProject(rootURL: folder)
        XCTAssertFalse(own.isNamed)
        XCTAssertEqual(own.workingURL, folder)
        XCTAssertEqual(own.name, "notes")
    }

    /// The folder is the repository: a named project opened first — before the
    /// folder's own ever was — still has the folder ignore `.kiteloop/`, where
    /// its state is, and gets no `.gitignore` of its own.
    func testOpeningANamedProjectInARepositoryIgnoresItsStateInTheFolder() throws {
        let folder = try makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: folder.appending(path: ".git"), withIntermediateDirectories: true)
        let root = ProjectFolder.root(folder: folder, name: "assistant")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        try KiteloopProject(rootURL: root).ensureDirectoryExists()

        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: ".kiteloop").path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: ".gitignore").path(percentEncoded: false)))
        XCTAssertEqual(try String(contentsOf: folder.appending(path: ".gitignore"), encoding: .utf8), ".kiteloop/\n")
    }

    func testANamedProjectWatchesAFolderInTheFolderItWorksIn() throws {
        let folder = try makeTemporaryDirectory().resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder.appending(path: "Meetings"), withIntermediateDirectories: true)
        let root = ProjectFolder.root(folder: folder, name: "assistant")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        XCTAssertEqual(WatchedFolder.resolve("Meetings", in: root)?.path(percentEncoded: false),
                       folder.appending(path: "Meetings").path(percentEncoded: false))
    }

    // MARK: - The vault's backlog

    /// A vault backlog whose `repo:` names the folder is the folder's project's.
    /// The named project inside that folder would match it by prefix; it is
    /// found by its own name instead.
    func testANamedProjectDoesNotTakeTheFoldersVaultBacklog() throws {
        let vault = try makeTemporaryDirectory()
        let folder = try makeTemporaryDirectory()
        let projects = vault.appending(path: "Projects/Notes")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try "---\nrepo: \(folder.path(percentEncoded: false))\n---\n# Backlog\n"
            .write(to: projects.appending(path: "Backlog.md"), atomically: true, encoding: .utf8)
        let named = ProjectFolder.root(folder: folder, name: "assistant").path(percentEncoded: false)

        XCTAssertNotNil(BacklogParser.findBacklogPath(vaultURL: vault, repoPath: folder.path(percentEncoded: false)))
        XCTAssertNil(BacklogParser.findBacklogPath(vaultURL: vault, repoPath: named))

        let own = vault.appending(path: "Projects/Assistant")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try "# Backlog\n".write(to: own.appending(path: "Backlog.md"), atomically: true, encoding: .utf8)
        XCTAssertEqual(BacklogParser.findBacklogPath(vaultURL: vault, repoPath: named)?.lastPathComponent, "Backlog.md")
        XCTAssertEqual(BacklogParser.findBacklogPath(vaultURL: vault, repoPath: named)?
            .deletingLastPathComponent().lastPathComponent, "Assistant")
    }
}
