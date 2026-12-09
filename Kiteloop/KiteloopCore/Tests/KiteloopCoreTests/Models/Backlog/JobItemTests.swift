@testable import KiteloopCore
import XCTest

/// A `flow:job` item — one shell command run as a supervised process instead
/// of an agent's turn — as the line, the detail file and the Definition of
/// Ready read it.
final class JobItemTests: XCTestCase {

    // MARK: - The line

    func testFlowJobParsesAndWritesBack() throws {
        let item = try XCTUnwrap(BacklogParser.parseItemLine("- [ ] lint-pass | Full lint pass | flow:job | ready",
                                                             verifyDefault: nil))
        XCTAssertEqual(item.flow, .job)
        let line = BacklogSerializer.serializeItem(item)
        XCTAssertTrue(line.contains("| flow:job"), line)
        XCTAssertEqual(BacklogParser.parseItemLine(line, verifyDefault: nil)?.flow, .job)
    }

    func testFlowStandardIsNotAFlowALineWrites() {
        let parsed = BacklogParser.parseItemLineWithUnrecognisedFields("- [ ] a | A | flow:standard | ready",
                                                                       verifyDefault: nil)
        XCTAssertEqual(parsed?.item.flow, .standard)
        XCTAssertEqual(parsed?.unreadable, [BacklogParser.UnreadableValue(field: "flow:standard", kind: .flow)])
    }

    // MARK: - The spec

    func testTheDetailFrontmatterDescribesTheJob() throws {
        let detail = try XCTUnwrap(BacklogParser.parseDetail("""
            ---
            id: lint-pass
            run: "./scripts/lint-pass.sh --all --out \\"reports\\""
            commit:
              - reports/lint.json
              - reports/LINT.md
            minFreeGB: 20
            timeout: 2h30m
            ---
            ## What
            A full pass.
            """))
        XCTAssertEqual(detail.job, JobSpec(run: #"./scripts/lint-pass.sh --all --out "reports""#,
                                           commitPaths: ["reports/lint.json", "reports/LINT.md"],
                                           minFreeGB: 20, timeout: 9000))
    }

    func testCommitPathsMayBeOneCommaSeparatedValue() {
        let spec = BacklogParser.frontmatterJob(["run: make pass", "commit: a.json, b/c.md"])
        XCTAssertEqual(spec?.commitPaths, ["a.json", "b/c.md"])
    }

    func testNoRunIsNoJob() {
        XCTAssertNil(BacklogParser.frontmatterJob(["commit: a.json", "timeout: 1h"]))
        XCTAssertNil(BacklogParser.frontmatterJob(["run:   "]))
    }

    func testAnUnreadableTimeoutOrDiskFloorIsLeftUnset() {
        let spec = BacklogParser.frontmatterJob(["run: x", "timeout: soon", "minFreeGB: lots"])
        XCTAssertNil(spec?.timeout)
        XCTAssertNil(spec?.minFreeGB)
    }

    func testDurations() {
        XCTAssertEqual(JobSpec.duration("90m"), 5400)
        XCTAssertEqual(JobSpec.duration("6h"), 21600)
        XCTAssertEqual(JobSpec.duration("1h30m15s"), 5415)
        XCTAssertEqual(JobSpec.duration("45"), 2700, "a bare number is minutes")
        XCTAssertNil(JobSpec.duration("0"))
        XCTAssertNil(JobSpec.duration("5d"))
        XCTAssertNil(JobSpec.duration("h"))
        XCTAssertNil(JobSpec.duration("30m5"))
    }

    func testTheFrontmatterWrittenReadsBackAsTheSameJob() {
        let spec = JobSpec(run: #"./pass.sh --out "a b""#, commitPaths: ["r/out.json", "r/OUT.md"],
                           minFreeGB: 12.5, timeout: 5400)
        let written = BacklogSerializer.jobFrontmatter(spec)
        XCTAssertTrue(written.hasPrefix("---\nrun: "), written)
        XCTAssertEqual(BacklogParser.parseDetail(written + "## What\nX\n", fallbackID: "j")?.job, spec)
        XCTAssertEqual(BacklogSerializer.jobFrontmatter(JobSpec(run: "make")), "---\nrun: \"make\"\n---\n")
    }

    // MARK: - Ready

    private func jobItem(needs: [String] = []) -> BacklogItem {
        BacklogItem(id: "lint-pass", title: "Full lint pass", status: .ready, type: .local, flow: .job, needs: needs)
    }

    func testAJobNeedsOnlyItsRunCommand() {
        let detail = BacklogParser.parseDetail("---\nrun: make pass\n---\n", fallbackID: "lint-pass")
        let verdict = DefinitionOfReady.evaluate(item: jobItem(), detail: detail)
        XCTAssertTrue(verdict.isReady, "no How, Validation, verify or size asked of a job: \(verdict.summary)")
    }

    func testAJobWithNoRunIsNotReady() {
        let detail = BacklogParser.parseDetail("## What\nA pass.\n", fallbackID: "lint-pass")
        XCTAssertEqual(DefinitionOfReady.evaluate(item: jobItem(), detail: detail).unmet, [.jobCommand])
        XCTAssertEqual(DefinitionOfReady.evaluate(item: jobItem(), detail: nil).unmet, [.detail])
    }

    func testAJobWaitsOnItsNeedsLikeAnyItem() {
        let detail = BacklogParser.parseDetail("---\nrun: make pass\n---\n", fallbackID: "lint-pass")
        let file = BacklogFile(project: "p", sections: [BacklogSection(name: "E", items: [
            BacklogItem(id: "prep", title: "Prep", status: .ready, type: .local), jobItem(needs: ["prep"]),
        ])])
        let verdict = DefinitionOfReady.evaluate(item: jobItem(needs: ["prep"]), detail: detail,
                                                 dependencies: .init(file: file))
        XCTAssertEqual(verdict.unmet, [.dependency])
    }

    func testAStandardItemIsStillHeldToHowValidationVerifyAndSize() {
        let item = BacklogItem(id: "a", title: "A", status: .ready, type: .local)
        let detail = BacklogParser.parseDetail("---\nrun: make pass\n---\n## What\nX\n", fallbackID: "a")
        // …and told its `run:` needs `flow:job`, or it would run as an agent item.
        XCTAssertEqual(DefinitionOfReady.evaluate(item: item, detail: detail).unmet,
                       [.how, .validation, .verify, .size, .jobFlow])
    }

    func testAMissingRunCommandReadsAsUngroomed() {
        XCTAssertEqual(QueueHealth.Clause(.jobCommand), .notGroomed)
    }
}
