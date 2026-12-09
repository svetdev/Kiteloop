import XCTest
import KiteloopCore
import KiteloopTestSupport
@testable import Kiteloop

/// A project tab and its Portfolio card name only the folder, so the hover text
/// is what tells two projects called "app" apart — the full path, with the home
/// folder shortened to `~`.
final class ProjectFolderHoverTextTests: XCTestCase {

    private let home = "/Users/alex"

    func testAPathUnderTheHomeFolderShortensToTilde() {
        XCTAssertEqual(MainWindow.projectFolderHoverText(forPath: "/Users/alex/work/app", home: home), "~/work/app")
    }

    func testTheHomeFolderItselfIsTilde() {
        XCTAssertEqual(MainWindow.projectFolderHoverText(forPath: "/Users/alex", home: home + "/"), "~")
    }

    func testAPathOutsideTheHomeFolderComesBackUnchanged() {
        XCTAssertEqual(MainWindow.projectFolderHoverText(forPath: "/Volumes/Code/app", home: home), "/Volumes/Code/app")
        // A sibling whose name starts with the home folder's is not under it.
        XCTAssertEqual(MainWindow.projectFolderHoverText(forPath: "/Users/alexa/app", home: home), "/Users/alexa/app")
    }

    func testTwoFoldersWithTheSameNameReadDifferently() {
        let work = MainWindow.projectFolderHoverText(forPath: "/Users/alex/work/app", home: home)
        let oss = MainWindow.projectFolderHoverText(forPath: "/Users/alex/oss/app", home: home)
        XCTAssertNotEqual(work, oss)
    }

    func testTheDefaultHomeIsTheCurrentUsersHomeFolder() {
        let path = FileManager.default.homeDirectoryForCurrentUser.appending(path: "work/app").path
        XCTAssertEqual(MainWindow.projectFolderHoverText(forPath: path), "~/work/app")
    }
}

/// New Project in <folder>… makes the named project's root under the folder,
/// or says why it could not — a name the folder layout cannot hold, or a
/// directory that cannot be made — and opens nothing.
@MainActor
final class NamedProjectCreationTests: XCTestCase {
    private var folder: URL!
    private var reported: [String] = []

    override func setUpWithError() throws {
        folder = try makeTemporaryDirectory(prefix: "named-project")
        reported = []
    }

    func testAValidNameMakesItsRootUnderTheFolder() throws {
        let root = try XCTUnwrap(MainWindow.makeNamedProject("assistant", in: folder) { reported.append($0) })
        XCTAssertEqual(root, ProjectFolder.root(folder: folder, name: "assistant"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path(percentEncoded: false)))
        XCTAssertEqual(reported, [])
    }

    func testANameTheLayoutCannotHoldIsRefusedAndNothingIsMade() {
        XCTAssertNil(MainWindow.makeNamedProject("My Project", in: folder) { reported.append($0) })
        XCTAssertEqual(reported, ["“My Project” can't name a project: use lowercase letters, digits and dashes."])
        XCTAssertEqual(ProjectFolder.names(in: folder), [])
    }

    func testARootThatCannotBeMadeIsReported() throws {
        // A file where the projects directory would go.
        try FileManager.default.createDirectory(at: folder.appending(path: ".kiteloop"), withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: ProjectFolder.component))
        XCTAssertNil(MainWindow.makeNamedProject("assistant", in: folder) { reported.append($0) })
        XCTAssertEqual(reported.count, 1)
        XCTAssertTrue(reported[0].hasPrefix("Couldn't make the project assistant:"), reported[0])
    }
}
