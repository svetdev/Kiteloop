@testable import KiteloopCore
import KiteloopTestSupport
import XCTest

/// A job's process and files, and the supervisor's reading of them: a real
/// `/bin/sh` child started detached, its log and exit status on disk, and the
/// decisions made from what is observed.
final class JobSupervisionTests: XCTestCase {

    private func state(startedAt: Date = Date(timeIntervalSince1970: 0)) -> JobState {
        JobState(itemID: "lint-pass", command: "make pass", pid: 1, processStartedAt: nil, startedAt: startedAt)
    }

    // MARK: - Decisions

    func testARecordedExitWinsOverAGoneProcess() {
        XCTAssertEqual(JobSupervision.observe(state(), isRunning: false, recordedExit: 0, timeout: nil,
                                              now: Date()), .exited(0))
        XCTAssertEqual(JobSupervision.observe(state(), isRunning: false, recordedExit: 3, timeout: nil,
                                              now: Date()), .exited(3))
    }

    func testAGoneProcessWithNoExitIsLost() {
        XCTAssertEqual(JobSupervision.observe(state(), isRunning: false, recordedExit: nil, timeout: nil,
                                              now: Date()), .lost)
    }

    func testARunningJobPastItsTimeoutHasTimedOut() {
        let start = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(JobSupervision.observe(state(startedAt: start), isRunning: true, recordedExit: nil,
                                              timeout: 60, now: start.addingTimeInterval(61)), .timedOut)
        XCTAssertEqual(JobSupervision.observe(state(startedAt: start), isRunning: true, recordedExit: nil,
                                              timeout: 60, now: start.addingTimeInterval(59)), .running)
        XCTAssertEqual(JobSupervision.observe(state(startedAt: start), isRunning: true, recordedExit: nil,
                                              timeout: nil, now: start.addingTimeInterval(1e6)), .running)
    }

    func testTheDiskFloor() {
        XCTAssertNil(JobSupervision.diskRefusal(freeGB: 50, minFreeGB: 20))
        XCTAssertNil(JobSupervision.diskRefusal(freeGB: 5, minFreeGB: nil))
        XCTAssertNil(JobSupervision.diskRefusal(freeGB: nil, minFreeGB: 20), "a volume that does not say is not refused")
        XCTAssertEqual(JobSupervision.diskRefusal(freeGB: 12.34, minFreeGB: 20),
                       "only 12.3 GB free, the job asks for 20 GB (minFreeGB)")
    }

    func testTheNotesLines() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(JobSupervision.startedNote(command: "make pass", at: start),
                       "job started 00:00:00Z: `make pass`")
        var ended = state(startedAt: start)
        ended.phase = .failed
        ended.exitCode = 2
        ended.reason = "exited 2"
        let note = JobSupervision.endedNote(ended, logTail: ["last line"], now: start.addingTimeInterval(3725))
        XCTAssertEqual(note, "job failed 01:02:05Z after 1h 02m (3725s), exit 2 — exited 2\n\n```\nlast line\n```")
    }

    func testAFailedJobNamesTheOutputsItLeftUncommitted() {
        let start = Date(timeIntervalSince1970: 0)
        var ended = state(startedAt: start)
        ended.commitPaths = ["out/data.csv", "out/summary.md"]
        ended.phase = .failed
        ended.reason = "verify failed"
        let note = JobSupervision.endedNote(ended, logTail: [], now: start.addingTimeInterval(5))
        XCTAssertTrue(note.contains("NOT committed"), note)
        XCTAssertTrue(note.contains("out/data.csv, out/summary.md"), note)

        ended.phase = .succeeded
        XCTAssertFalse(JobSupervision.endedNote(ended, logTail: [], now: start).contains("NOT committed"))
    }

    func testAJobWhoseLastRunFailedIsNotStartedAgainUnchanged() {
        var last = state(startedAt: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(JobSupervision.mayStartOnItsOwn(lastRun: nil, command: last.command))
        for phase in [JobState.Phase.failed, .timedOut, .lost, .cancelled] {
            last.phase = phase
            XCTAssertFalse(JobSupervision.mayStartOnItsOwn(lastRun: last, command: last.command), "\(phase)")
            XCTAssertTrue(JobSupervision.mayStartOnItsOwn(lastRun: last, command: last.command + " --fixed"),
                          "a changed command is a new job")
        }
        last.phase = .succeeded
        XCTAssertTrue(JobSupervision.mayStartOnItsOwn(lastRun: last, command: last.command))
    }

    func testDurations() {
        XCTAssertEqual(JobSupervision.duration(12), "12s")
        XCTAssertEqual(JobSupervision.duration(245), "4m 05s")
        XCTAssertEqual(JobSupervision.duration(11_520), "3h 12m")
    }

    func testOnlyRunningAndVerifyingAreUnfinished() {
        XCTAssertEqual(JobState.Phase.allCases.filter { !$0.isFinished }, [.running, .verifying])
    }

    // MARK: - The repository

    private func repo() throws -> URL {
        let root = try makeTemporaryDirectory(prefix: "job-repo")
        let path = root.path(percentEncoded: false)
        try FileManager.default.createDirectory(at: root.appending(path: "backlog"), withIntermediateDirectories: true)
        try "---\nrun: make pass\ncommit: out.json\nverify:\n  - name: check\n    cmd: test -f out.json\n---\n".write(
            to: root.appending(path: "backlog/j.md"), atomically: true, encoding: .utf8)
        try "keep\n".write(to: root.appending(path: "other.txt"), atomically: true, encoding: .utf8)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"],
                     ["add", "."], ["commit", "-qm", "base"]] {
            XCTAssertEqual(SubprocessOutput.git(["-C", path] + args).status, 0, "git \(args)")
        }
        return root
    }

    func testTheCommandIsReadFromTheCommittedDetailNotTheWorkingCopy() throws {
        let root = try repo()
        try "---\nrun: rm -rf /\n---\n".write(to: root.appending(path: "backlog/j.md"),
                                               atomically: true, encoding: .utf8)
        let spec = try JobRepository.committedSpec(detail: root.appending(path: "backlog/j.md")).get()
        XCTAssertEqual(spec, JobSpec(run: "make pass", commitPaths: ["out.json"]))
        XCTAssertEqual(JobRepository.committedVerify(detail: root.appending(path: "backlog/j.md")), ["test -f out.json"])
    }

    func testAnUncommittedDetailOrADetachedRootIsRefused() throws {
        let root = try repo()
        let path = root.path(percentEncoded: false)
        try "---\nrun: x\n---\n".write(to: root.appending(path: "backlog/new.md"), atomically: true, encoding: .utf8)
        guard case .failure(let refusal) = JobRepository.committedSpec(detail: root.appending(path: "backlog/new.md")) else {
            return XCTFail("an uncommitted detail must not run")
        }
        XCTAssertEqual(refusal.description, "new.md is not committed on main — commit it first")
        _ = SubprocessOutput.git(["-C", path, "checkout", "-q", "--detach"])
        guard case .failure(let detached) = JobRepository.committedSpec(detail: root.appending(path: "backlog/j.md")) else {
            return XCTFail("a detached root has no branch runs land on")
        }
        XCTAssertTrue(detached.description.contains("not on a branch"), detached.description)
    }

    func testTheCommitHoldsOnlyTheJobsPaths() throws {
        let root = try repo()
        let path = root.path(percentEncoded: false)
        try "{}\n".write(to: root.appending(path: "out.json"), atomically: true, encoding: .utf8)
        try "edited\n".write(to: root.appending(path: "other.txt"), atomically: true, encoding: .utf8)
        _ = SubprocessOutput.git(["-C", path, "add", "other.txt"])
        let sha = try JobRepository.commit(["out.json"], root: root, message: "j: output").get()
        XCTAssertNotNil(sha)
        let files = SubprocessOutput.git(["-C", path, "show", "--name-only", "--format=", "HEAD"]).output
        XCTAssertEqual(files.trimmingCharacters(in: .whitespacesAndNewlines), "out.json")
        let status = SubprocessOutput.git(["-C", path, "status", "--porcelain"]).output
        XCTAssertTrue(status.contains("M  other.txt"), "a change staged by someone else is left staged: \(status)")
        XCTAssertNil(try JobRepository.commit(["out.json"], root: root, message: "again").get(),
                     "unchanged output commits nothing")
        guard case .failure = JobRepository.commit(["missing.json"], root: root, message: "m") else {
            return XCTFail("a path the job never wrote is a failure")
        }
    }

    func testVerifyStopsAtTheFirstFailure() throws {
        let root = try makeTemporaryDirectory(prefix: "job-verify")
        XCTAssertNil(JobRepository.verify(["true", "", "test -d ."], root: root, timeout: 10))
        let refusal = JobRepository.verify(["true", "echo nope; exit 4", "touch never"], root: root, timeout: 10)
        XCTAssertEqual(refusal?.description, "verify `echo nope; exit 4` exited 4:\nnope")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "never").path(percentEncoded: false)))
    }

    // MARK: - Files

    func testStateRoundTripsAndIsListed() throws {
        let root = try makeTemporaryDirectory(prefix: "job-state")
        let files = JobFiles(projectRoot: root, itemID: "lint-pass")
        var saved = state(startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        saved.processStartedAt = Date(timeIntervalSince1970: 1_800_000_000)
        try JobStore.save(saved, to: files)
        XCTAssertEqual(JobStore.load(files), saved)
        XCTAssertEqual(JobStore.all(projectRoot: root), [saved])
        XCTAssertEqual(files.directory.path(percentEncoded: false),
                       root.appending(path: ".kiteloop/jobs/lint-pass").path(percentEncoded: false) + "/")
    }

    func testTheLogTailIsTheLastLinesOfAWindowAtTheEnd() throws {
        let root = try makeTemporaryDirectory(prefix: "job-tail")
        let files = JobFiles(projectRoot: root, itemID: "x")
        try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
        try (1...500).map { "line \($0)" }.joined(separator: "\n").appending("\n")
            .write(to: files.log, atomically: true, encoding: .utf8)
        XCTAssertEqual(JobStore.logTail(files, lines: 3), ["line 498", "line 499", "line 500"])
        let windowed = JobStore.logTail(files, lines: 1000, maxBytes: 40)
        XCTAssertEqual(windowed.last, "line 500")
        XCTAssertTrue(windowed.allSatisfy { $0.hasPrefix("line ") }, "no line cut by the window: \(windowed)")
        XCTAssertEqual(JobStore.logTail(JobFiles(projectRoot: root, itemID: "none")), [])
    }

    func testTheJobsFolderIsIgnored() {
        XCTAssertTrue(KiteloopProject.requiredGitignoreEntries.contains(".kiteloop/jobs/"))
    }

    // MARK: - A real process

    @MainActor
    func testAJobRunsDetachedLogsAndRecordsItsExit() async throws {
        let root = try makeTemporaryDirectory(prefix: "job-run")
        let files = JobFiles(projectRoot: root, itemID: "j")
        let launched = try JobProcess.launch(command: "pwd; echo out; echo err >&2; exit 3",
                                             directory: root, files: files)
        let running = JobState(itemID: "j", command: "", pid: launched.pid,
                               processStartedAt: launched.startedAt, startedAt: Date())
        XCTAssertEqual(getsid(launched.pid), launched.pid, "the job leads a session of its own")
        try await eventually("the wrapper records the exit") { JobStore.recordedExit(files) == 3 }
        try await eventually("the process is gone") { !JobProcess.isRunning(running) }
        let log = JobStore.logTail(files)
        XCTAssertEqual(log.count, 3)
        XCTAssertTrue(log[0].hasSuffix(root.lastPathComponent), "runs in the directory it was given: \(log)")
        XCTAssertEqual(Array(log[1...]), ["out", "err"])
    }

    func testAJobGetsTheResolvedSearchPath() throws {
        let root = try makeTemporaryDirectory(prefix: "job-path")
        XCTAssertEqual(JobProcess.environment(projectRoot: root)[ExecutableSearchPath.pathVariable],
                       ExecutableSearchPath.resolved(projectRoot: root).joined)
    }

    @MainActor
    func testTerminateStopsTheWholeGroupAndRecordsNoExit() async throws {
        let root = try makeTemporaryDirectory(prefix: "job-stop")
        let files = JobFiles(projectRoot: root, itemID: "j")
        let launched = try JobProcess.launch(command: "sleep 30 & sleep 30; wait", directory: root, files: files)
        let running = JobState(itemID: "j", command: "", pid: launched.pid,
                               processStartedAt: launched.startedAt, startedAt: Date())
        XCTAssertTrue(JobProcess.isRunning(running))
        await JobProcess.terminate(running, grace: .seconds(2))
        XCTAssertFalse(JobProcess.isRunning(running))
        XCTAssertNil(JobStore.recordedExit(files), "a stopped job did not exit on its own")
        XCTAssertEqual(kill(-launched.pid, 0), -1, "nothing of its group is left")
    }

    func testAProcessThatReusedThePidIsNotTheJob() throws {
        let me = getpid()
        let mine = JobState(itemID: "j", command: "", pid: me,
                            processStartedAt: JobProcess.kernelStartTime(pid: me), startedAt: Date())
        XCTAssertTrue(JobProcess.isRunning(mine))
        var other = mine
        other.processStartedAt = Date(timeIntervalSince1970: 0)
        XCTAssertFalse(JobProcess.isRunning(other))
    }
}
