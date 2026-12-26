import Foundation

/// Whether Kiteloop keeps the Mac from going to sleep when nobody is using
/// it, as `caffeinate -i` does: a routine fires only on a Mac that is awake.
package enum KeepAwake: String, Codable, Sendable, CaseIterable {
    /// The Mac sleeps as its own settings say.
    case never
    /// Awake for as long as a routine is armed.
    case routines
    /// Awake for as long as Kiteloop runs.
    case always

    /// Whether the Mac is held awake, given whether any routine is armed.
    package func holds(armedRoutines: Bool) -> Bool {
        switch self {
        case .never: return false
        case .routines: return armedRoutines
        case .always: return true
        }
    }

    /// The choice as Settings words it.
    package var label: String {
        switch self {
        case .never: return "Never"
        case .routines: return "While a routine is armed"
        case .always: return "Always"
        }
    }
}
