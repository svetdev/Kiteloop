import Foundation

/// Which of a project's two job slots a job runs in.
package enum JobSlot: String, Codable, Sendable, CaseIterable {
    /// A job with no `timeout:`, or one longer than the project's short limit.
    case long
    /// A job whose `timeout:` is at or under the project's short limit.
    case short
}

/// How a project's jobs share it: at most one long job and one short job run
/// at once, so a five-minute probe does not wait behind a pass of hours.
///
/// A job's class is fixed when it starts, from the `timeout:` it was started
/// with, and recorded in its state — a limit changed mid-run does not move a
/// running job into the other slot.
package enum JobSlots {
    /// Thirty minutes: a probe or a quick report is short; a pass over a whole
    /// codebase is not.
    package static let defaultShortJobMaxMinutes = 30
    /// What `shortJobMaxMinutes` may be. 0 turns the short slot off — one job
    /// per project, whatever its timeout. A day is past any job that could be
    /// called short.
    package static let shortJobMaxMinutesRange = 0...1440

    package static func clamp(_ minutes: Int) -> Int {
        min(max(minutes, shortJobMaxMinutesRange.lowerBound), shortJobMaxMinutesRange.upperBound)
    }

    /// The slot a job with `timeout` runs in. With no timeout, or with the
    /// short slot off, every job is long.
    package static func slot(timeout: TimeInterval?, shortJobMaxMinutes: Int) -> JobSlot {
        guard shortJobMaxMinutes > 0, let timeout, timeout <= TimeInterval(shortJobMaxMinutes * 60) else {
            return .long
        }
        return .short
    }

    /// The running job that holds the slot a job of class `slot` needs, or
    /// nil when it may start. With the short slot off, any running job holds
    /// the project's one slot.
    package static func occupant(for slot: JobSlot, running: [JobState], shortJobMaxMinutes: Int) -> JobState? {
        guard shortJobMaxMinutes > 0 else { return running.first }
        return running.first { $0.slotOrLong == slot }
    }

    /// Why a job cannot start while `occupant` holds its slot.
    package static func busyReason(_ occupant: JobState, shortJobMaxMinutes: Int) -> String {
        guard shortJobMaxMinutes > 0 else { return "another job is running (\(occupant.itemID))" }
        return "another \(occupant.slotOrLong.rawValue) job is running (\(occupant.itemID))"
    }
}

extension JobState {
    /// The slot it runs in; a state written before there were two is long.
    package var slotOrLong: JobSlot { slot ?? .long }
}

/// One project's job landings, one at a time: two jobs finishing together
/// would otherwise race for the repository's index and each commit the
/// other's paths, or fail on its lock.
///
/// An actor running synchronous work: nothing inside `run` suspends, so the
/// next landing starts only when the one before has returned.
package actor JobLandingQueue {
    package init() {}

    package func run<T: Sendable>(_ work: @Sendable () -> T) -> T {
        work()
    }
}
