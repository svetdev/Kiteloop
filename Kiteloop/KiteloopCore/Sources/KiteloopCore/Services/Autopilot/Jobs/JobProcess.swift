import Darwin
import Foundation
import KiteloopAgents
import KiteloopFoundation

/// The operating-system side of a job: starting its command detached, telling
/// whether it still runs, and stopping it.
///
/// A job is started in a session of its own (`POSIX_SPAWN_SETSID`), so it is
/// the leader of its own process group: it outlives the app — a relaunch
/// mid-pass does not cost the pass — and one signal to the group reaches the
/// command and everything it started.
package enum JobProcess {

    package struct Launched: Equatable, Sendable {
        package let pid: Int32
        /// The kernel's start time for `pid`; nil when it could not be read.
        package let startedAt: Date?
    }

    package struct LaunchError: Error, CustomStringConvertible {
        package let description: String
    }

    /// Starts `command` with `/bin/sh -c` in `directory`, its stdout and
    /// stderr appended to `files.log`, stdin from `/dev/null`.
    ///
    /// A wrapper shell runs it and writes its exit status to
    /// `files.exitStatus` when it ends: the app is the job's parent only until
    /// it quits, and a relaunched app cannot wait for a process it did not
    /// start — the file is how it learns how the job ended.
    package static func launch(command: String, directory: URL, files: JobFiles) throws -> Launched {
        try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: files.exitStatus)
        let wrapper = #"/bin/sh -c "$1"; status=$?; printf '%s' "$status" > "$2"; exit "$status""#
        let arguments = ["/bin/sh", "-c", wrapper, "kiteloop-job", command,
                         files.exitStatus.path(percentEncoded: false)]
        let pid = try spawn(arguments, directory: directory, log: files.log, environment: environment(projectRoot: directory))
        return Launched(pid: pid, startedAt: kernelStartTime(pid: pid))
    }

    /// The app's environment with `PATH` as an agent's spawn gets it — the
    /// login shell's, plus the project's and the app's extra directories. An
    /// app opened from the Dock has a `PATH` of the system directories alone,
    /// which finds no Homebrew tool a job's script calls.
    package static func environment(projectRoot: URL) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment[ExecutableSearchPath.pathVariable] = ExecutableSearchPath.resolved(projectRoot: projectRoot).joined
        return environment
    }

    private static func spawn(_ arguments: [String], directory: URL, log: URL,
                              environment: [String: String]) throws -> Int32 {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path(percentEncoded: false),
                                         O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        // A named project's job runs in the folder its root sits in (ADR-0006).
        posix_spawn_file_actions_addchdir_np(&actions, ProjectFolder.working(directory).path(percentEncoded: false))

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))

        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, arguments[0], &actions, &attributes, argv, envp)
        guard status == 0 else {
            throw LaunchError(description: "could not start the job: \(String(cString: strerror(status)))")
        }
        return pid
    }

    /// When the kernel says `pid` started, or nil when no such process runs.
    package static func kernelStartTime(pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec)
                    + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
    }

    /// Whether the job `state` describes is still running: its pid is alive
    /// and — when its start time was recorded — is the same process, not a
    /// later one the number was given to.
    ///
    /// Reaps it first when this app is its parent, since an exited child left
    /// unreaped still answers to its pid.
    package static func isRunning(_ state: JobState) -> Bool {
        var status: Int32 = 0
        if waitpid(state.pid, &status, WNOHANG) == state.pid { return false }
        guard let started = kernelStartTime(pid: state.pid) else { return false }
        guard let recorded = state.processStartedAt else { return true }
        return abs(started.timeIntervalSince(recorded)) < 2
    }

    /// SIGTERM to the job's process group, then SIGKILL to whatever is left
    /// after `grace`.
    package static func terminate(_ state: JobState, grace: Duration = .seconds(10)) async {
        guard isRunning(state) else { return }
        kill(-state.pid, SIGTERM)
        let deadline = ContinuousClock.now + grace
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
            if !isRunning(state) { return }
        }
        kill(-state.pid, SIGKILL)
        var status: Int32 = 0
        _ = waitpid(state.pid, &status, WNOHANG)
    }

    /// Free space on the volume holding `url`, in gigabytes, or nil when the
    /// volume does not say.
    package static func freeGigabytes(at url: URL) -> Double? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage.map { Double($0) / 1_000_000_000 }
    }
}
