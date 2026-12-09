import XCTest
import KiteloopCore
import KiteloopTestSupport
@testable import Kiteloop

/// The reviewer prompt for an agent whose runtime cannot use tools — a
/// Copilot or Ollama reviewer — and the evidence it is handed in place of the
/// tree it cannot read.
///
/// The ordinary prompt tells the reviewer where the branch is checked out and
/// to read the diff and run the verify there. Said to a runtime with no tools,
/// that is an instruction it cannot follow, and it approved a diff it never saw.
@MainActor
final class ToollessReviewerPromptTests: XCTestCase {

    private func reviewerPrompt(canUseTools: Bool?) throws -> String {
        let graph = canUseTools.map {
            BacklogAutopilot.buildWorkflowGraph(workerAgentID: "engineer", reviewerAgentID: "reviewer",
                                                maxIterations: 3, reviewerCanUseTools: $0)
        } ?? BacklogAutopilot.buildWorkflowGraph(workerAgentID: "engineer", reviewerAgentID: "reviewer",
                                                 maxIterations: 3)
        return try XCTUnwrap(graph.nodes["reviewer"]?.prompt)
    }

    // MARK: - Which prompt a reviewer gets

    func testAToolCapableReviewerKeepsThePromptItAlwaysHad() throws {
        XCTAssertEqual(try reviewerPrompt(canUseTools: nil), BacklogAutopilot.reviewerNodePrompt)
        XCTAssertEqual(try reviewerPrompt(canUseTools: true), BacklogAutopilot.reviewerNodePrompt)
    }

    func testAToollessReviewerGetsTheToollessPrompt() throws {
        XCTAssertEqual(try reviewerPrompt(canUseTools: false), BacklogAutopilot.toollessReviewerNodePrompt)
    }

    func testTheFollowUpAskIsTheSameForEitherReviewer() {
        let graph = BacklogAutopilot.buildWorkflowGraph(workerAgentID: "engineer", reviewerAgentID: "reviewer",
                                                        maxIterations: 3, reviewerCanUseTools: false)
        XCTAssertEqual(graph.nodes[BacklogAutopilot.reviewerClarifyNodeID]?.prompt,
                       BacklogAutopilot.reviewerClarifyPrompt)
    }

    // MARK: - What the tool-less prompt says

    /// Each rewording replaces a fragment of the ordinary prompt. One that is
    /// no longer there replaces nothing, and the tool-less reviewer is told to
    /// run commands again — so a reword of the ordinary prompt fails here.
    func testEveryRewordedFragmentIsStillInTheOrdinaryPrompt() {
        for rewording in BacklogAutopilot.toollessReviewerRewordings {
            XCTAssertTrue(BacklogAutopilot.reviewerNodePrompt.contains(rewording.original),
                          "no longer in reviewerNodePrompt: \(rewording.original.prefix(60))")
        }
    }

    func testTheToollessPromptNeverAsksForAToolOrTheTree() {
        let prompt = BacklogAutopilot.toollessReviewerNodePrompt
        for fragment in ["{{state.worktreePath}}", "run the verify commands there", "Run each verify command",
                         "(run each one)", "and run each verify command"] {
            XCTAssertFalse(prompt.contains(fragment), "still asks for a tool: \(fragment)")
        }
    }

    func testTheToollessPromptSaysTheEvidenceIsInlinedAndWhatAGapMeans() {
        let flowed = BacklogAutopilot.toollessReviewerNodePrompt
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        XCTAssertTrue(flowed.contains("You cannot open files or run commands"))
        XCTAssertTrue(flowed.contains("{{#if state.reviewerEvidence}}{{state.reviewerEvidence}}{{/if}}"))
        XCTAssertTrue(flowed.contains("unconfirmed, which is blocking, never passed"))
    }

    func testTheToollessPromptKeepsTheRubricAndTheVerdictShape() {
        let prompt = BacklogAutopilot.toollessReviewerNodePrompt
        for fragment in ["Rubric 2, first", "## Validation (acceptance criteria)", "{{state.acceptanceCriteria}}",
                         "{{state.verifyCommands}}", "Respond with a JSON object", "\"blocking\"", "\"advisory\""] {
            XCTAssertTrue(prompt.contains(fragment), "the tool-less prompt lost: \(fragment)")
        }
    }

    func testTheEvidenceIsRenderedIntoThePrompt() {
        let state: [String: AnyCodable] = ["title": .string("Do it"),
                                           "reviewerEvidence": .string("## Evidence\n+the new line")]
        let rendered = WorkflowStateTemplater.render(template: BacklogAutopilot.toollessReviewerNodePrompt,
                                                     state: state).rendered
        XCTAssertTrue(rendered.contains("## Evidence\n+the new line"))
    }

    // MARK: - A reviewer that is gone

    func testAReviewerStillOnTheTeamIsNotMissing() {
        XCTAssertNil(BacklogAutopilot.missingReviewerSignal(reviewerID: "r", teamIDs: ["w", "r"]))
    }

    func testAReviewerRemovedMidRunIsNamedAtTheGate() throws {
        let signal = try XCTUnwrap(BacklogAutopilot.missingReviewerSignal(reviewerID: "1878FEEA", teamIDs: ["w"]))
        XCTAssertTrue(signal.contains("1878FEEA"))
        XCTAssertTrue(signal.contains("no longer on the team"))
    }

    // MARK: - Which model reviewed, and how many Copilot requests it cost

    private func record() -> TaskMetricRecord {
        TaskMetricRecord(projectPath: "/p", projectName: "p", itemID: "i", title: "t", epic: nil,
                         declaredSize: nil, startedAt: Date(), completedAt: Date(), durationSeconds: 1,
                         costUSD: 0, reviewerRetries: 0, outcome: "done", workerAgent: nil, reviewerAgent: nil,
                         executionID: "e", toolErrors: nil)
    }

    func testARunsCopilotTurnsAreCountedWithTheModelsThatAnswered() {
        var record = record()
        BacklogAutopilot.noteCopilotRequests(["gpt-4.1", "gpt-4.1", "gpt-4o"], on: &record)
        XCTAssertEqual(record.copilotRequests, 3)
        XCTAssertEqual(record.copilotModels, ["gpt-4.1", "gpt-4o"])
    }

    func testARunWithNoCopilotTurnsLeavesBothFieldsNil() {
        var record = record()
        BacklogAutopilot.noteCopilotRequests([], on: &record)
        XCTAssertNil(record.copilotRequests)
        XCTAssertNil(record.copilotModels)
    }

    // MARK: - Reading the evidence off a tree

    func testTheEvidenceIsTheDiffFromBaseTheNewFilesAndTheNamedFilesNotAlreadyInIt() throws {
        let root = try makeTemporaryDirectory(prefix: "toolless-evidence")
        let path = root.path(percentEncoded: false)
        try "one\n".write(to: root.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appending(path: "notes"), withIntermediateDirectories: true)
        try "pre\n".write(to: root.appending(path: "notes/PREREG.md"), atomically: true, encoding: .utf8)
        for args in [["init", "-q"], ["config", "user.email", "t@t"], ["config", "user.name", "T"],
                     ["add", "."], ["commit", "-qm", "base"]] {
            XCTAssertEqual(SubprocessOutput.git(["-C", path] + args).status, 0, "git \(args)")
        }
        let base = SubprocessOutput.git(["-C", path, "rev-parse", "HEAD"]).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try "one\ntwo\n".write(to: root.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        _ = SubprocessOutput.git(["-C", path, "commit", "-qam", "work"])
        try "verdict\n".write(to: root.appending(path: "notes/RESULTS.md"), atomically: true, encoding: .utf8)
        try Data([0x61, 0x00]).write(to: root.appending(path: "blob.bin"))

        let (diffs, files) = BacklogAutopilot.readEvidence(
            root: path, base: base, namedPaths: ["notes/RESULTS.md", "notes/PREREG.md", "missing.txt"])

        XCTAssertEqual(diffs.map(\.path), ["a.txt", "notes/RESULTS.md"], "binary blob left out")
        XCTAssertTrue(diffs[0].patch.contains("+two"), "a committed change since base is in the diff")
        XCTAssertTrue(diffs[1].patch.contains("+verdict"), "an untracked file reads as added")
        XCTAssertEqual(files, [.init(path: "notes/PREREG.md", contents: "pre\n")],
                       "a named file already in the diff is not repeated, and a missing one is skipped")
    }
}
