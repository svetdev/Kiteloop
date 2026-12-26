import Foundation
import KiteloopCore

/// Keeps the Mac from idle sleep while the person's choice says to — what
/// `caffeinate -i` does, held by Kiteloop itself and let go when it quits.
/// The display may still sleep, and a closed lid on battery still sleeps the Mac.
@MainActor
final class WakeHold {
    static let shared = WakeHold()

    var begin: (String) -> NSObjectProtocol = {
        ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: $0)
    }
    var end: (NSObjectProtocol) -> Void = { ProcessInfo.processInfo.endActivity($0) }

    var choice = KeepAwake.never { didSet { refresh() } }
    var armedRoutines = false { didSet { refresh() } }

    private var held: NSObjectProtocol?
    var isHolding: Bool { held != nil }

    init() {}

    private func refresh() {
        let wanted = choice.holds(armedRoutines: armedRoutines)
        if wanted, held == nil { held = begin("Kiteloop routines fire only while this Mac is awake") }
        if !wanted, let token = held {
            end(token)
            held = nil
        }
    }
}
