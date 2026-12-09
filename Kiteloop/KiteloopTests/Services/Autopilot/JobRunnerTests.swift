import XCTest
import KiteloopCore
import KiteloopTestSupport
@testable import Kiteloop

/// The project's job runner over a real git repository and real `/bin/sh`
/// children: when a ready `flow:job` item starts, what it runs, and how each
/// way a job can end lands on the item — and on its state file, which is what
/// a relaunched app reads.
@MainActor
final class JobRunnerTests: XCTestCase {

    /// The backlog as the runner sees it, recording what it was told.
    private final class Backlog: JobBacklog {
        var backlogFile: BacklogFile?
        let root: URL
        var notes: [String: [String]] = [:]
        var blocked: [String: String] = [:]
        var done: Set<String> = []

        init(root: URL, items: [BacklogItem]) {
            self.root = root
            backlogFile = BacklogFile(project: "p", sections: [BacklogSection(name: "E", items: items)])
        }

        func item(withID id: String) -> BacklogItem? {
            backlogFile?.sections.flatMap(\.items).first { $0.id == id }
        }
        func loadDetail(for item: BacklogItem) -> BacklogItemDetail? {
            detailURL(for: item).flatMap { BacklogParser.parseDetail(at: $0) }
        }
        func detailURL(for item: BacklogItem) -> URL? {
            item.detailPath.map { root.appending(path: $0) }
        }
        func updateItemStatus(itemID: String, newStatus: BacklogItemStatus) {
            mutate(itemID) { $0.status = newStatus }
        }
        func block(itemID: String, reason: String) {
            blocked[itemID] = reason
            mutate(itemID) { $0.status = .blocked; $0.blockedReason = reason }
        }
        func markDone(itemID: String, queries: Int?, cost: Double?) {
            done.insert(itemID)
            mutate(itemID) { $0.status = .done }
        }
        func appendNote(itemID: String, _ note: String) -> Bool {
            notes[itemID, default: []].append(note)
            return true
        }
        private func mutate(_ id: String, _ change: (inout BacklogItem) -> Void) {
            guard var file = backlogFile else { return }
            for s in file.sections.indices {
                if let i = file.sections[s].items.firstIndex(where: { $0.id == id }) { change(&file.sections[s].items[i]) }
            }
            backlogFile = file
        }
    }

    private var root: URL!

    /// A repository with `backlog/<id>.md` committed for each job, running `run`.
    private func repo(jobs: [String: String], verify: String? = nil, timeouts: [String: String] = [:]) throws -> URL {
        let root = try makeTemporaryDirectory(prefix: "job-runner")
        let path = root.path(percentEncoded: false)
        try FileManager.default.createDirectory(at: root.appending(path: "backlog"), withIntermediateDirectories: true)
        for (id, run) in jobs {
            var front = "---\nrun: \(BacklogParser.doubleQuotedScalarLiteral(run))\ncommit: out/\(id).txt\n"
            if let timeout = timeouts[id] { front += "timeout: \(timeout)\n" }
            if let verify { front += "verify:\n  - name: v\n    cmd: \(BacklogParser.doubleQuotedScalarLiteral(verify))\n" }
            try (front + "---\n## What\nA pass.\n").write(to: root.appending(path: "backlog/\(id).md"),
                                                         atomically: true, encoding: .utf8)
        }
        try ".kiteloop/\n".write(to: root.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"],
                     ["add", "."], ["commit", "-qm", "base"]] {
            XCTAssertEqual(SubprocessOutput.git(["-C", path] + args).status, 0, "git \(args)")
        }
        return root
    }

    private func job(_ id: String, status: BacklogItemStatus = .ready, needs: [String] = []) -> BacklogItem {
        BacklogItem(id: id, title: "Pass \(id)", status: status, type: .local, flow: .job,
                    detailPath: "backlog/\(id).md", needs: needs)
    }

    private func runner(_ backlog: Backlog, autonomy: AutopilotAutonomy = .land) -> JobRunner {
        let runner = JobRunner(projectRoot: backlog.root, backlog: backlog)
        runner.autonomy = { autonomy }
        return runner
    }

    /// Looks until the job's item leaves `active`, as the timer would.
    private func lookUntilEnded(_ runner: JobRunner, _ backlog: Backlog, _ id: String) async throws {
        try await eventually(timeout: .seconds(20), interval: .milliseconds(100), "\(id) ends") {
            await runner.look()
            return runner.states[id]?.phase.isFinished == true
        }
    }

    // MARK: - Starting

    func testAtLandAReadyJobStartsRunsVerifiesCommitsAndIsDone() async throws {
        let root = try repo(jobs: ["pass": "mkdir -p out && echo result > out/pass.txt && echo working"],
                            verify: "test -s out/pass.txt")
        let backlog = Backlog(root: root, items: [job("pass")])
        let runner = runner(backlog)

        await runner.look()
        XCTAssertEqual(runner.states["pass"]?.phase, .running)
        XCTAssertEqual(backlog.item(withID: "pass")?.status, .active)
        XCTAssertTrue(backlog.notes["pass"]?.first?.contains("`mkdir -p out && echo result > out/pass.txt && echo working`") == true)
        XCTAssertTrue(backlog.notes["pass"]?.first?.contains("started by autopilot") == true)

        try await lookUntilEnded(runner, backlog, "pass")
        XCTAssertEqual(runner.states["pass"]?.phase, .succeeded, runner.states["pass"]?.reason ?? "")
        XCTAssertEqual(backlog.done, ["pass"])
        let ended = try XCTUnwrap(backlog.notes["pass"]?.last)
        XCTAssertTrue(ended.contains("job succeeded"), ended)
        XCTAssertTrue(ended.contains("exit 0"), ended)
        XCTAssertTrue(ended.contains("working"), "the log tail is in the Notes: \(ended)")
        let committed = SubprocessOutput.git(["-C", root.path(percentEncoded: false), "show", "--name-only",
                                              "--format=%s", "HEAD"]).output
        XCTAssertTrue(committed.contains("pass: Pass pass — job output"), committed)
        XCTAssertTrue(committed.contains("out/pass.txt"), committed)
    }

    func testBelowLandAJobWaitsForAPersonAndTheirStartIsTheApproval() async throws {
        let backlog = Backlog(root: try repo(jobs: ["pass": "true"]), items: [job("pass")])
        let runner = runner(backlog, autonomy: .propose)

        await runner.look()
        XCTAssertNil(runner.states["pass"])
        XCTAssertEqual(runner.waitingReason(for: try XCTUnwrap(backlog.item(withID: "pass"))),
                       "waiting for a person to start it — the project's autonomy is below land")

        let started = await runner.start(itemID: "pass", by: "app")
        XCTAssertEqual(try started.get().phase, .running)
        XCTAssertTrue(backlog.notes["pass"]?.first?.contains("started by app") == true)
    }

    func testAPausedProjectStartsNothingOnItsOwn() async throws {
        let backlog = Backlog(root: try repo(jobs: ["pass": "true"]), items: [job("pass")])
        let runner = runner(backlog)
        runner.isHeld = { true }
        await runner.look()
        XCTAssertNil(runner.states["pass"])
    }

    func testTheCommandIsTheCommittedOneNotAnEditSince() async throws {
        let root = try repo(jobs: ["pass": "echo committed"])
        try "---\nrun: echo edited\n---\n".write(to: root.appending(path: "backlog/pass.md"),
                                                atomically: true, encoding: .utf8)
        let backlog = Backlog(root: root, items: [job("pass")])
        let state = try await runner(backlog).start(itemID: "pass", by: "app").get()
        XCTAssertEqual(state.command, "echo committed")
    }

    func testAnUncommittedDetailANonJobAnUnmetNeedAndASecondCopyAreRefused() async throws {
        let root = try repo(jobs: ["pass": "sleep 30", "other": "true"])
        try "---\nrun: true\n---\n".write(to: root.appending(path: "backlog/fresh.md"), atomically: true, encoding: .utf8)
        let agentItem = BacklogItem(id: "code", title: "Code", status: .ready, type: .local)
        let backlog = Backlog(root: root, items: [job("pass"), job("other"), job("fresh"), agentItem,
                                                  job("waits", needs: ["code"])])
        let runner = runner(backlog, autonomy: .propose)

        func refusal(_ id: String) async -> String? {
            if case .failure(let refusal) = await runner.start(itemID: id, by: "app") { return refusal.description }
            return nil
        }
        let fresh = await refusal("fresh")
        XCTAssertEqual(fresh, "fresh.md is not committed on main — commit it first")
        let code = await refusal("code")
        XCTAssertEqual(code, "code is not a job item (flow:job)")
        let waits = await refusal("waits")
        XCTAssertTrue(waits?.hasPrefix("not ready:") == true, waits ?? "")

        _ = await runner.start(itemID: "pass", by: "app")
        let second = await refusal("other")
        XCTAssertEqual(second, "another long job is running (pass)")
        _ = await runner.cancel(itemID: "pass", by: "test")
    }

    // MARK: - Two slots

    func testALongAndAShortJobRunTogetherAndASecondOfAKindWaits() async throws {
        let root = try repo(jobs: ["lint": "sleep 30", "probe": "sleep 30", "probe2": "sleep 30", "lint2": "sleep 30"],
                            timeouts: ["probe": "5m", "probe2": "10m"])
        let backlog = Backlog(root: root, items: [job("lint"), job("probe"), job("probe2"), job("lint2")])
        let runner = runner(backlog, autonomy: .propose)

        let lint = try await runner.start(itemID: "lint", by: "app").get()
        let probe = try await runner.start(itemID: "probe", by: "app").get()
        XCTAssertEqual(lint.slot, .long)
        XCTAssertEqual(probe.slot, .short)
        XCTAssertEqual(runner.runningJobs.map(\.itemID), ["lint", "probe"])
        XCTAssertTrue(backlog.notes["probe"]?.first?.contains("short slot") == true)

        let waitsForShort = try XCTUnwrap(backlog.item(withID: "probe2"))
        let waitsForLong = try XCTUnwrap(backlog.item(withID: "lint2"))
        XCTAssertEqual(runner.waitingReason(for: waitsForShort), "another short job is running (probe)")
        XCTAssertEqual(runner.waitingReason(for: waitsForLong), "another long job is running (lint)")
        if case .success = await runner.start(itemID: "probe2", by: "app") { XCTFail("the short slot is taken") }

        _ = await runner.cancel(itemID: "probe", by: "test")
        XCTAssertEqual(runner.waitingReason(for: waitsForShort),
                       "waiting for a person to start it — the project's autonomy is below land",
                       "the short slot is free again while the long job runs on")
        _ = await runner.cancel(itemID: "lint", by: "test")
    }

    func testWithTheShortSlotOffAShortJobWaitsForTheLongOne() async throws {
        let backlog = Backlog(root: try repo(jobs: ["lint": "sleep 30", "probe": "true"], timeouts: ["probe": "5m"]),
                              items: [job("lint"), job("probe")])
        let runner = runner(backlog, autonomy: .propose)
        runner.shortJobMaxMinutes = { 0 }

        _ = await runner.start(itemID: "lint", by: "app")
        let refused = await runner.start(itemID: "probe", by: "app")
        guard case .failure(let refusal) = refused else { return XCTFail("one job at a time") }
        XCTAssertEqual(refusal.description, "another job is running (lint)")
        _ = await runner.cancel(itemID: "lint", by: "test")
    }

    func testAtLandOneLookStartsALongAndAShortJobPastAWaitingLongOne() async throws {
        let root = try repo(jobs: ["lint": "sleep 30", "lint2": "sleep 30", "probe": "sleep 30"],
                            timeouts: ["probe": "30m"])
        let backlog = Backlog(root: root, items: [job("lint"), job("lint2"), job("probe")])
        let runner = runner(backlog)

        await runner.look()
        XCTAssertEqual(Set(runner.runningJobs.map(\.itemID)), ["lint", "probe"],
                       "probe, at the limit, is short and starts past lint2, which waits on the long slot")
        XCTAssertEqual(backlog.item(withID: "lint2")?.status, .ready)
        for id in ["lint", "probe"] { _ = await runner.cancel(itemID: id, by: "test") }
    }

    func testTwoJobsEndingTogetherEachCommitTheirOwnOutputAndAreDone() async throws {
        let root = try repo(jobs: ["lint": "mkdir -p out && echo l > out/lint.txt",
                                   "probe": "mkdir -p out && echo p > out/probe.txt"],
                            timeouts: ["probe": "5m"])
        let backlog = Backlog(root: root, items: [job("lint"), job("probe")])
        let runner = runner(backlog)

        await runner.look()
        try await eventually(timeout: .seconds(20), interval: .milliseconds(100), "both end") {
            await runner.look()
            return runner.states.count == 2 && runner.states.values.allSatisfy(\.phase.isFinished)
        }
        await runner.waitForLandings()
        XCTAssertEqual(backlog.done, ["lint", "probe"],
                       "\(runner.states.values.map { "\($0.itemID): \($0.reason ?? "")" })")
        let log = SubprocessOutput.git(["-C", root.path(percentEncoded: false), "log", "--name-only",
                                        "--format=%s"]).output
        XCTAssertTrue(log.contains("lint: Pass lint — job output\n\nout/lint.txt\n"), log)
        XCTAssertTrue(log.contains("probe: Pass probe — job output\n\nout/probe.txt\n"), log)
        let status = SubprocessOutput.git(["-C", root.path(percentEncoded: false), "status", "--porcelain"]).output
        XCTAssertEqual(status, "", "nothing left uncommitted, nothing committed twice")
    }

    // MARK: - Ending

    func testANonZeroExitBlocksTheItemWithTheExitAndTheLogTail() async throws {
        let backlog = Backlog(root: try repo(jobs: ["pass": "echo boom; exit 7"]), items: [job("pass")])
        let runner = runner(backlog)
        await runner.look()
        try await lookUntilEnded(runner, backlog, "pass")
        XCTAssertEqual(runner.states["pass"]?.phase, .failed)
        XCTAssertEqual(backlog.blocked["pass"], "job failed: the job exited 7")
        XCTAssertTrue(backlog.notes["pass"]?.last?.contains("boom") == true)
    }

    func testAFailedVerifyBlocksAndCommitsNothing() async throws {
        let root = try repo(jobs: ["pass": "mkdir -p out && touch out/pass.txt"], verify: "test -s out/pass.txt")
        let backlog = Backlog(root: root, items: [job("pass")])
        let runner = runner(backlog)
        await runner.look()
        try await lookUntilEnded(runner, backlog, "pass")
        XCTAssertEqual(runner.states["pass"]?.phase, .failed)
        XCTAssertTrue(backlog.blocked["pass"]?.contains("verify `test -s out/pass.txt` exited 1") == true,
                      backlog.blocked["pass"] ?? "")
        let log = SubprocessOutput.git(["-C", root.path(percentEncoded: false), "log", "--oneline"]).output
        XCTAssertEqual(log.split(separator: "\n").count, 1, "nothing committed")
    }

    func testCancellingStopsTheJobAndBlocksSayingWho() async throws {
        let backlog = Backlog(root: try repo(jobs: ["pass": "sleep 30"]), items: [job("pass")])
        let runner = runner(backlog)
        await runner.look()
        let pid = try XCTUnwrap(runner.states["pass"]?.pid)
        let cancelled = await runner.cancel(itemID: "pass", by: "operator")
        XCTAssertEqual(try cancelled.get().phase, .cancelled)
        XCTAssertEqual(backlog.blocked["pass"], "job cancelled: cancelled by operator")
        XCTAssertEqual(kill(pid, 0), -1, "the process is gone")
        let again = await runner.cancel(itemID: "pass", by: "operator")
        guard case .failure = again else { return XCTFail("nothing left to cancel") }
    }

    func testAJobPastItsTimeoutIsStopped() async throws {
        let root = try repo(jobs: [:])
        try "---\nrun: sleep 30\ntimeout: 1s\n---\n".write(to: root.appending(path: "backlog/pass.md"),
                                                          atomically: true, encoding: .utf8)
        _ = SubprocessOutput.git(["-C", root.path(percentEncoded: false), "add", "."])
        _ = SubprocessOutput.git(["-C", root.path(percentEncoded: false), "commit", "-qm", "job"])
        let backlog = Backlog(root: root, items: [job("pass")])
        let runner = runner(backlog)
        await runner.look()
        try await lookUntilEnded(runner, backlog, "pass")
        XCTAssertEqual(runner.states["pass"]?.phase, .timedOut)
        XCTAssertEqual(backlog.blocked["pass"], "job timed-out: ran past its timeout of 1s and was stopped")
    }

    // MARK: - Proposed by the Planner

    func testAJobDraftNeedsOnlyItsWhatAndRunAndIsWrittenAsAJobItem() throws {
        let json = """
            {"items":[{"id":"Lint Pass","title":"Full lint pass","what":"A report of every finding.",
                       "job":{"run":"./scripts/lint.sh --all","commit":["reports/lint.json"],"timeout":"6h"}},
                      {"id":"no-run","title":"No command","what":"x","job":{"commit":["a"]}}]}
            """
        let drafts = QueueRefill.Draft.parse(json)
        XCTAssertEqual(drafts.map(\.id), ["lint-pass"], "a job draft with no run is dropped")
        let draft = try XCTUnwrap(drafts.first)
        XCTAssertEqual(draft.item(status: .draft).flow, .job)
        let spec = JobSpec(run: "./scripts/lint.sh --all", commitPaths: ["reports/lint.json"], timeout: 21600)
        XCTAssertEqual(BacklogParser.parseDetail(draft.detailMarkdown(), fallbackID: draft.id)?.job, spec)
        XCTAssertTrue(DefinitionOfReady.evaluate(item: draft.item(status: .ready), detail: draft.detail).isReady)
    }

    // MARK: - Across a relaunch

    func testAJobThatEndedWhileTheAppWasAwayIsFinishedFromItsRecordedExit() async throws {
        let root = try repo(jobs: ["pass": "true"])
        let files = JobFiles(projectRoot: root, itemID: "pass")
        try JobStore.save(JobState(itemID: "pass", command: "true", pid: 999_999, processStartedAt: nil,
                                   startedAt: Date().addingTimeInterval(-60)), to: files)
        try "0".write(to: files.exitStatus, atomically: true, encoding: .utf8)
        let backlog = Backlog(root: root, items: [job("pass", status: .active)])

        let runner = runner(backlog)
        await runner.look()
        await runner.waitForLandings()
        XCTAssertEqual(backlog.done, ["pass"])
    }

    func testAJobGoneWithNoExitRecordedIsLost() async throws {
        let root = try repo(jobs: ["pass": "true"])
        try JobStore.save(JobState(itemID: "pass", command: "true", pid: 999_999, processStartedAt: nil,
                                   startedAt: Date()), to: JobFiles(projectRoot: root, itemID: "pass"))
        let backlog = Backlog(root: root, items: [job("pass", status: .active)])

        await runner(backlog).look()
        XCTAssertEqual(backlog.blocked["pass"],
                       "job lost: lost (app restarted) — its process is gone and no exit was recorded")
    }

    func testAStillRunningJobIsWatchedAndItsItemKeptActive() async throws {
        let backlog = Backlog(root: try repo(jobs: ["pass": "sleep 30"]), items: [job("pass")])
        let first = runner(backlog)
        await first.look()
        backlog.updateItemStatus(itemID: "pass", newStatus: .ready)  // a relaunch's reconciliation

        let relaunched = runner(backlog)
        XCTAssertEqual(relaunched.runningJobs.map(\.itemID), ["pass"], "read back from the state file")
        await relaunched.look()
        XCTAssertEqual(backlog.item(withID: "pass")?.status, .active)
        XCTAssertEqual(relaunched.states.count, 1, "no second copy")
        _ = await relaunched.cancel(itemID: "pass", by: "test")
    }

    func testARelaunchPicksUpBothRunningJobsInTheirSlots() async throws {
        let root = try repo(jobs: ["lint": "sleep 30", "probe": "sleep 30", "probe2": "true"],
                            timeouts: ["probe": "5m", "probe2": "5m"])
        let backlog = Backlog(root: root, items: [job("lint"), job("probe"), job("probe2")])
        let first = runner(backlog, autonomy: .propose)
        _ = await first.start(itemID: "lint", by: "app")
        _ = await first.start(itemID: "probe", by: "app")
        for id in ["lint", "probe"] { backlog.updateItemStatus(itemID: id, newStatus: .ready) }

        let relaunched = runner(backlog)
        XCTAssertEqual(relaunched.runningJobs.map(\.itemID), ["lint", "probe"])
        XCTAssertEqual(relaunched.runningJobs.map(\.slot), [.long, .short])
        await relaunched.look()
        XCTAssertEqual(backlog.item(withID: "lint")?.status, .active)
        XCTAssertEqual(backlog.item(withID: "probe")?.status, .active)
        XCTAssertNil(relaunched.states["probe2"], "both slots are held, so nothing else starts")
        XCTAssertEqual(relaunched.waitingReason(for: try XCTUnwrap(backlog.item(withID: "probe2"))),
                       "another short job is running (probe)")
        for id in ["lint", "probe"] { _ = await relaunched.cancel(itemID: id, by: "test") }
    }
}
