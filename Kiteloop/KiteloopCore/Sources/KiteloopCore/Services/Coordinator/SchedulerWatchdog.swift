import Foundation

/// When an armed run scheduler has stopped looking, and which of its reserved
/// slots are no longer backed by a run.
///
/// The scheduler's loop is one task: look, start or hold, sleep, look again.
/// After a relaunch it was seen to stop — the switch on, items ready, and no
/// new decision until a person switched it off and on again, which does
/// nothing but tear the loop down and build it again. This is the reading
/// that does that without the person: a loop that has not looked for two of
/// its own intervals, with no run of its own legitimately in flight, is deaf,
/// and is rebuilt.
///
/// A run in flight is not deafness. With one run at a time the loop awaits the
/// run it started, so an hour-long run is an hour without a look — that is the
/// loop working. Only a slot whose project's autopilot is idle is stale: the
/// run it was reserved for is not running.
package enum SchedulerWatchdog {

    /// How many check intervals without a look make the loop deaf.
    package static let intervalsBeforeRearm: Double = 2

    /// The paths among `startsInFlight` whose project is not running anything.
    package static func staleSlots(startsInFlight: Set<String>,
                                   isBusy: (String) -> Bool) -> Set<String> {
        startsInFlight.filter { !isBusy($0) }
    }

    /// Whether the loop should be torn down and built again now.
    ///
    /// `lastLookAt` is the last look, or when the loop was armed if it has not
    /// looked since. `busySlots` counts the reserved slots whose run is really
    /// running.
    package static func needsRearm(enabled: Bool, armed: Bool,
                                   lastLookAt: Date?, busySlots: Int,
                                   checkInterval: TimeInterval, now: Date) -> Bool {
        guard enabled, armed, busySlots == 0, let lastLookAt else { return false }
        return now.timeIntervalSince(lastLookAt) > checkInterval * intervalsBeforeRearm
    }
}
