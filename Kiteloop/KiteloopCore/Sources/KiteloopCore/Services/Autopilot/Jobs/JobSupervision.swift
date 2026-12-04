import Foundation

/// The decisions a job's supervisor makes, apart from the process and the
/// files they are about — so each is a function of what was observed.
package enum JobSupervision {

    /// What a look at a running job found.
    package enum Observation: Equatable, Sendable {
        case running
        /// It ended, and the wrapper recorded how.
        case exited(Int32)
        /// It ran past its `timeout:`.
        case timedOut
        /// Its process is gone with no exit recorded.
        case lost
    }

    /// What a running job's state amounts to now. A recorded exit wins over
    /// everything: a job that ended while the app was away ended, it was not lost.
    package static func observe(_ state: JobState, isRunning: Bool, recordedExit: Int32?,
                                timeout: TimeInterval?, now: Date) -> Observation {
        if let recordedExit { return .exited(recordedExit) }
        guard isRunning else { return .lost }
        if let timeout, state.elapsed(now: now) > timeout { return .timedOut }
        return .running
    }

    /// Why the job must not start, or nil when the volume has room.
    package static func diskRefusal(freeGB: Double?, minFreeGB: Double?) -> String? {
        guard let minFreeGB, let freeGB, freeGB < minFreeGB else { return nil }
        return String(format: "only %.1f GB free, the job asks for %.0f GB (minFreeGB)", freeGB, minFreeGB)
    }

    /// The Notes entry written when the job starts — the exact command, so
    /// what ran is on the item whatever the detail file says later. The Notes
    /// writer dates it.
    package static func startedNote(command: String, at date: Date) -> String {
        "job started \(clock(date)): `\(command)`"
    }

    /// The Notes entry written when the job ends, with its last log lines.
    package static func endedNote(_ state: JobState, logTail: [String], now: Date) -> String {
        let seconds = Int(state.elapsed(now: now).rounded())
        let exit = state.exitCode.map { "exit \($0)" } ?? "no exit recorded"
        var line = "job \(state.phase.rawValue) \(clock(now)) after \(duration(seconds)) (\(seconds)s), \(exit)"
        if let reason = state.reason, !reason.isEmpty { line += " — \(reason)" }
        // A job that did not succeed never commits its outputs, even when only a
        // cross-check failed and the data is fine. Saying which paths were left
        // is what lets a person decide whether to commit them by hand.
        if state.phase != .succeeded, let paths = state.commitPaths, !paths.isEmpty {
            line += " — its commit: paths were NOT committed and are left in the working tree"
                + " for a person to check and commit or discard: \(paths.joined(separator: ", "))"
        }
        guard !logTail.isEmpty else { return line }
        return line + "\n\n```\n" + logTail.joined(separator: "\n") + "\n```"
    }

    /// Whether the autopilot may start a job on its own, given its last run.
    /// Not when that run failed, timed out, was lost or was cancelled and the
    /// `run:` is the command it ran: the same command fails the same way, and a
    /// job may be hours long — one that failed its verify was started again
    /// on a reload and had to be cancelled. A person may still start it, and a
    /// changed command is a new job.
    package static func mayStartOnItsOwn(lastRun: JobState?, command: String?) -> Bool {
        guard let lastRun, lastRun.phase.isFinished, lastRun.phase != .succeeded else { return true }
        return lastRun.command != command
    }

    /// `3h 12m`, `4m 05s`, `12s`.
    package static func duration(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = (seconds % 3600) / 60, rest = seconds % 60
        if hours > 0 { return "\(hours)h \(String(format: "%02d", minutes))m" }
        if minutes > 0 { return "\(minutes)m \(String(format: "%02d", rest))s" }
        return "\(rest)s"
    }

    /// `14:02:11Z` — the time of day; the Notes writer puts the date.
    private static func clock(_ date: Date) -> String {
        date.formatted(.iso8601.time(includingFractionalSeconds: false)) + "Z"
    }
}
