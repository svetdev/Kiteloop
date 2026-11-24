import Foundation

/// Why a run has no score. Decided from the judge's own output — never
/// inferred from a score being low, which would throw away the genuine
/// failures the judge exists to catch.
package enum JudgeUnavailability: String, Sendable, Equatable, CaseIterable {
    /// The judge was switched off for the project — nothing was asked. No
    /// longer produced; kept so a record written while the switch existed
    /// still reads.
    case disabled
    /// The item was cancelled; there is no finished work to score.
    case cancelled
    /// No runtime to run the judge with (the app isn't configured for it).
    case notConfigured = "not-configured"
    /// The judge session failed or ended without emitting anything. This is
    /// the infrastructure failure the score used to be blamed for.
    case noReply = "no-reply"
    /// A reply arrived carrying no JSON verdict object.
    case unparseable
    /// A verdict object arrived, but with no scores in it.
    case incomplete

    /// True when the judge was actually asked and didn't deliver. The other
    /// cases mean nobody asked, which is not a fault and not worth reporting
    /// as one.
    package var isFailure: Bool {
        switch self {
        case .disabled, .cancelled: return false
        case .notConfigured, .noReply, .unparseable, .incomplete: return true
        }
    }

    /// One clause, for a log line or a tooltip — what a reader needs to tell
    /// an infrastructure problem from a quality one.
    package var explanation: String {
        switch self {
        case .disabled: return "the quality judge is off for this project"
        case .cancelled: return "the item was cancelled, so there was nothing to score"
        case .notConfigured: return "no runtime was available to run the judge"
        case .noReply: return "the judge produced no output"
        case .unparseable: return "the judge's reply contained no verdict"
        case .incomplete: return "the judge's verdict contained no scores"
        }
    }
}
