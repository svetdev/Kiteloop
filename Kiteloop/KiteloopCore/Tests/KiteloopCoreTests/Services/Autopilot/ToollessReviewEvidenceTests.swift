@testable import KiteloopCore
import XCTest

/// `ToollessReviewEvidence` — what a reviewer that cannot open files or run
/// commands is handed in its prompt instead.
final class ToollessReviewEvidenceTests: XCTestCase {

    // MARK: - Which runtimes need it

    func testOnlyClaudeCanUseTools() {
        XCTAssertTrue(RuntimeKind.claude.canUseTools)
        XCTAssertFalse(RuntimeKind.copilot.canUseTools)
        XCTAssertFalse(RuntimeKind.ollama.canUseTools)
    }

    // MARK: - Splitting a diff

    func testASplitDiffHasOneSectionPerFileKeyedByItsNewPath() {
        let raw = """
            diff --git a/a.swift b/a.swift
            --- a/a.swift
            +++ b/a.swift
            @@ -1 +1 @@
            -old
            +new
            diff --git a/old/b.md b/new/b.md
            rename from old/b.md
            """
        let files = ToollessReviewEvidence.splitUnifiedDiff(raw)
        XCTAssertEqual(files.map(\.path), ["a.swift", "new/b.md"])
        XCTAssertTrue(files[0].patch.hasPrefix("diff --git a/a.swift b/a.swift"))
        XCTAssertTrue(files[0].patch.hasSuffix("+new"))
        XCTAssertFalse(files[0].patch.contains("rename from"))
    }

    func testTextBeforeTheFirstHeaderBelongsToNoFile() {
        XCTAssertEqual(ToollessReviewEvidence.splitUnifiedDiff("warning: something\n"), [])
        XCTAssertEqual(ToollessReviewEvidence.splitUnifiedDiff(""), [])
    }

    func testAnUntrackedFileReadsAsAnAddedFile() {
        let file = ToollessReviewEvidence.newFileDiff(path: "r/RESULTS.md", contents: "one\ntwo\n")
        XCTAssertEqual(file.path, "r/RESULTS.md")
        XCTAssertEqual(file.patch, "diff --git a/r/RESULTS.md b/r/RESULTS.md\nnew file\n--- /dev/null\n+++ b/r/RESULTS.md\n+one\n+two")
    }

    // MARK: - Paths the item names

    func testPathsAreReadOffVerifyCommandsAndValidationInOrderOnce() {
        let paths = ToollessReviewEvidence.namedPaths(in: [
            "/venv/bin/python tools/check.py sitebuilder/results/rescore.json --keys a,b --md sitebuilder/RESULTS.md",
            "`sitebuilder/RESULTS.md` states the verdict, and PREREG-rescore.md is locked.",
        ])
        XCTAssertEqual(paths, ["tools/check.py", "sitebuilder/results/rescore.json",
                               "sitebuilder/RESULTS.md", "PREREG-rescore.md"])
    }

    func testOptionsUrlsAbsolutePathsGlobsAndClimbingPathsAreNotFilesOfTheRun() {
        let paths = ToollessReviewEvidence.namedPaths(in: [
            "--json=out.json https://example.com/a.json /usr/bin/env ~/x.txt *.swift $DIR/a.txt v1.2 e.g. .gitignore",
            "../secrets/key.json docs/../../etc/passwd.txt",
        ])
        XCTAssertEqual(paths, ["out.json"])
    }

    // MARK: - The block

    func testTheBlockCarriesTheVerifyTheDetailTheDiffAndTheNamedFiles() {
        let block = ToollessReviewEvidence.block(
            diffs: [.init(path: "a.swift", patch: "diff --git a/a.swift b/a.swift\n+new")],
            detail: "## What\nDo it.",
            namedFiles: [.init(path: "RESULTS.md", contents: "verdict: yes")],
            verifyNote: "verify passed (exit 0) — `make check`")
        XCTAssertTrue(block.contains("you cannot open files or run commands"))
        XCTAssertTrue(block.contains("verify passed (exit 0) — `make check`"))
        XCTAssertTrue(block.contains("## What\nDo it."))
        XCTAssertTrue(block.contains("+new"))
        XCTAssertTrue(block.contains("`RESULTS.md`\n```\nverdict: yes\n```"))
        XCTAssertFalse(block.contains("truncated:"))
    }

    func testAFileThatDoesNotFitIsLeftOutAndCountedNotCut() {
        let big = String(repeating: "+line\n", count: 100)
        let block = ToollessReviewEvidence.block(
            diffs: [.init(path: "small.swift", patch: "+tiny"), .init(path: "big.swift", patch: big),
                    .init(path: "after.swift", patch: "+also tiny")],
            detail: nil, namedFiles: [.init(path: "huge.json", contents: big)], verifyNote: nil, budget: 300)
        XCTAssertTrue(block.contains("+tiny"))
        XCTAssertTrue(block.contains("+also tiny"), "a smaller file after one that did not fit still fits")
        XCTAssertFalse(block.contains("+line"))
        XCTAssertTrue(block.contains("truncated: 2 files / 200 lines omitted to fit the prompt (big.swift, huge.json)"))
    }

    func testAnEmptyDiffSaysSoRatherThanLookingLikeAMissingSection() {
        let block = ToollessReviewEvidence.block(diffs: [], detail: nil, namedFiles: [], verifyNote: nil)
        XCTAssertTrue(block.contains("### The diff\n(no changes)"))
    }

    func testContentHoldingAFenceIsFencedLonger() {
        let block = ToollessReviewEvidence.block(
            diffs: [], detail: "```swift\nx\n```", namedFiles: [], verifyNote: nil)
        XCTAssertTrue(block.contains("````markdown\n```swift\nx\n```\n````"))
    }

    func testNothingOmittedWritesNoTruncationLine() {
        XCTAssertNil(ToollessReviewEvidence.truncationLine(diffOmitted: [], filesOmitted: []))
    }
}
