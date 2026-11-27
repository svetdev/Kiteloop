import XCTest
import KiteloopCore
@testable import Kiteloop

/// The state a rescue run starts from: the prompt the worker and reviewer are
/// handed, built by the autopilot from the item and the merge gate's refusal.
final class RescueRunInitialStateTests: XCTestCase {

    // MARK: - buildRescueInitialState

    private func item(id: String = "item-1", title: String = "Some item") -> BacklogItem {
        BacklogItem(id: id, title: title, status: .awaitingApproval, type: .local)
    }

    /// AC: a rescue run is spawned with the conflicted paths in its prompt.
    func testConflictedPathsAppearInTheWorkerAndReviewerPrompt() {
        let state = BacklogAutopilot.buildRescueInitialState(
            item: item(), detail: nil, worktree: URL(fileURLWithPath: "/tmp/rescue"),
            exclusionReason: "merge conflict in: CHANGELOG.md",
            conflictedPaths: ["CHANGELOG.md", "Sources/Foo.swift"])

        let what = state["what"]?.stringValue ?? ""
        XCTAssertTrue(what.contains("CHANGELOG.md"), what)
        XCTAssertTrue(what.contains("Sources/Foo.swift"), what)
        XCTAssertTrue(what.contains("merge conflict in: CHANGELOG.md"), what)
    }

    /// AC: a rescue diff touching files outside the conflicted/integration
    /// surface is rejected by the reviewer round — checked here at the input
    /// the reviewer is actually handed, since `reviewerNodePrompt` renders
    /// `state.what` under "## What was requested".
    func testTheScopeConstraintNamesTheConflictedSurfaceForTheReviewer() {
        let state = BacklogAutopilot.buildRescueInitialState(
            item: item(), detail: nil, worktree: URL(fileURLWithPath: "/tmp/rescue"),
            exclusionReason: "merge conflict in: CHANGELOG.md",
            conflictedPaths: ["CHANGELOG.md"])

        let what = state["what"]?.stringValue ?? ""
        XCTAssertTrue(what.contains("Change nothing outside"), what)
        let acceptanceCriteria = state["acceptanceCriteria"]?.stringValue ?? ""
        XCTAssertTrue(acceptanceCriteria.contains("Nothing changes outside"), acceptanceCriteria)
        XCTAssertTrue(acceptanceCriteria.contains("CHANGELOG.md"), acceptanceCriteria)
    }

    /// The verify-red case has no conflicted paths to name — the constraint
    /// still reads sensibly, naming the verify's own surface instead.
    func testWithNoConflictedPathsTheScopeConstraintNamesTheVerifyInstead() {
        let state = BacklogAutopilot.buildRescueInitialState(
            item: item(), detail: nil, worktree: URL(fileURLWithPath: "/tmp/rescue"),
            exclusionReason: "verify failed on merged tree (merge-verify: swift build)",
            conflictedPaths: [])

        let what = state["what"]?.stringValue ?? ""
        XCTAssertTrue(what.contains("what the failing verify names"), what)
        XCTAssertFalse(what.contains("- \n"), "an empty conflicted-paths list must not leave a bare bullet")
    }

    /// The item's own `## Notes` are handed to the run through the same
    /// `previousFeedback` field a regroomed item's feedback already uses.
    func testTheItemsNotesReachTheRunAsPreviousFeedback() {
        var detail = BacklogItemDetail(id: "item-1", title: "Some item",
                                       verifyCommands: [], acceptanceCriteria: [], outOfScope: [])
        detail.notes = "- 2026-09-04 — merge conflict in: CHANGELOG.md"

        let state = BacklogAutopilot.buildRescueInitialState(
            item: item(), detail: detail, worktree: URL(fileURLWithPath: "/tmp/rescue"),
            exclusionReason: "merge conflict in: CHANGELOG.md", conflictedPaths: ["CHANGELOG.md"])

        XCTAssertEqual(state["previousFeedback"]?.stringValue?.contains(detail.notes!), true)
    }

    func testNoNotesMeansNoPreviousFeedbackField() {
        let state = BacklogAutopilot.buildRescueInitialState(
            item: item(), detail: nil, worktree: URL(fileURLWithPath: "/tmp/rescue"),
            exclusionReason: "merge conflict in: CHANGELOG.md", conflictedPaths: ["CHANGELOG.md"])
        XCTAssertNil(state["previousFeedback"])
    }

    func testTheTitleIsMarkedAsARescue() {
        let state = BacklogAutopilot.buildRescueInitialState(
            item: item(title: "Fix the thing"), detail: nil, worktree: URL(fileURLWithPath: "/tmp/rescue"),
            exclusionReason: "merge conflict in: CHANGELOG.md", conflictedPaths: ["CHANGELOG.md"])
        XCTAssertEqual(state["title"]?.stringValue, "Rescue: Fix the thing")
    }
}
