import Foundation

/// What started the turns a project has run since it last went quiet. A
/// routine tells the person about its own turn — or deliberately says nothing
/// — so work that was only a routine's needs no "agents finished" notice on
/// top; anything else that ran alongside still gets one.
package struct WorkSinceQuiet: Equatable, Sendable {
    private var routines = false
    private var others = false

    package init() {}

    package mutating func turnBegan(byRoutine: Bool) {
        if byRoutine { routines = true } else { others = true }
    }

    /// Whether everything that ran was a routine's, read as the project goes
    /// quiet — which starts the next stretch from nothing.
    package mutating func takeWasOnlyRoutines() -> Bool {
        defer { self = WorkSinceQuiet() }
        return routines && !others
    }
}
