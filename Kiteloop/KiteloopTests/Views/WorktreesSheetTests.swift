import AppKit
import KiteloopCore
import SwiftUI
import XCTest
@testable import Kiteloop

/// The Worktrees sheet: what it says of each worktree, how it counts them,
/// and that it draws with the list it was given.
@MainActor
final class WorktreesSheetTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func worktree(_ branch: String?, _ standing: WorktreeEntry.Standing, committedDaysAgo days: Double? = 3) -> WorktreeEntry {
        WorktreeEntry(path: "/hand/\(branch ?? "detached")", branch: branch, head: "abc", isManaged: false,
                      lastCommit: days.map { now.addingTimeInterval(-$0 * 86_400) }, commitsAhead: 0,
                      uncommittedFiles: 0, standing: standing)
    }

    private var sample: [WorktreeEntry] {
        [worktree("main", .main), worktree("fix/landed", .removable), worktree("old/landed", .removable),
         worktree("try/ahead", .keep(reason: "2 commits not on main")), worktree("kiteloop/item", .inUse)]
    }

    func testTheSummaryCountsThemAndTheOnesThatCanGo() {
        XCTAssertEqual(WorktreesSheet.summary(sample), "5 worktrees · 2 can be removed")
        XCTAssertEqual(WorktreesSheet.summary([worktree("main", .main)]), "1 worktree · none can be removed")
        XCTAssertEqual(WorktreesSheet.removableCount(sample), 2)
        XCTAssertEqual(WorktreesSheet.removableCount(nil), 0)
        XCTAssertEqual(WorktreesSheet.counted(1), "1 worktree")
    }

    func testEachWorktreeSaysWhereItStandsAndWhenItWasLastCommittedTo() {
        let lines = sample.map { WorktreeRow.standingLine(for: $0, now: now) }

        XCTAssertTrue(lines[0].hasPrefix("The project's own checkout · last commit "), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("Can be removed · last commit "), lines[1])
        XCTAssertTrue(lines[3].hasPrefix("Kept — 2 commits not on main · last commit "), lines[3])
        XCTAssertTrue(lines[4].hasPrefix("In use by a run"), lines[4])
        XCTAssertEqual(WorktreeRow.standingLine(for: worktree(nil, .removable, committedDaysAgo: nil), now: now),
                       "Can be removed", "no date is said when git gave none")
    }

    func testOnlyAKeptWorktreeIsMarkedAsNeedingAttention() {
        XCTAssertEqual(WorktreeRow.tint(of: .keep(reason: "locked")), .orange)
        XCTAssertEqual(WorktreeRow.tint(of: .removable), .green)
        XCTAssertEqual(WorktreeRow.tint(of: .main), .secondary)
        XCTAssertEqual(WorktreeRow.tint(of: .inUse), .secondary)
    }

    func testARowIsDrawnForEachKindOfWorktree() {
        for entry in sample + [worktree(nil, .removable)] {
            let host = NSHostingView(rootView: WorktreeRow(worktree: entry, isBusy: false, remove: {}).frame(width: 560))
            host.layoutSubtreeIfNeeded()

            XCTAssertGreaterThan(host.fittingSize.height, 0, entry.path)
        }
    }

    func testTheSheetReadsItsListAndRemovesThroughWhatItWasGiven() async throws {
        let list = sample
        var removedPaths: [String] = []
        let sheet = WorktreesSheet(
            projectName: "alpha",
            load: { list },
            remove: { path in removedPaths.append(path); return nil },
            removeAll: { 2 })
        let host = NSHostingView(rootView: sheet)
        host.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(host.fittingSize.width, 0)
        _ = await sheet.remove("/hand/fix/landed")
        let count = await sheet.removeAll()
        XCTAssertEqual(removedPaths, ["/hand/fix/landed"])
        XCTAssertEqual(count, 2)
    }
}
