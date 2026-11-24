import Foundation

/// What happens to a run the reviewer passed — one value, so the two
/// halves of the decision (approve without a person; merge on approval)
/// cannot be set apart. `propose` parks it at the approval gate for a
/// person, and their approval does not merge; `land` approves it and
/// merges it. Independent of `autonomousWorkEnabled`, which decides who
/// starts runs: `land` with unattended runs off is "runs I start land
/// themselves".
package enum ApprovalGate: String, Codable, CaseIterable, Sendable {
    case propose
    case land

    /// A config or request written before the gate was one value carried
    /// two switches. Only both on spelled `land`; every half-set pair
    /// reads as `propose`, the side that asks a person.
    package nonisolated static func fromLegacy(approveReviewPassedRuns: Bool, autoMergeOnApproval: Bool) -> ApprovalGate {
        approveReviewPassedRuns && autoMergeOnApproval ? .land : .propose
    }
}

/// How far this project may go on its own — one dial over
/// `autonomousWorkEnabled` and `approvalGate`.
package enum AutopilotAutonomy: String, Codable, CaseIterable, Sendable {
    /// `autonomousWorkEnabled` off: the project is never picked up
    /// unattended.
    case off
    /// Runs start unattended, and every review-passed run parks at the
    /// human approval gate.
    case propose
    /// Runs start unattended, a review-passed run is approved without
    /// asking, and an approved item is merged.
    case land

    package var displayName: String {
        switch self {
        case .off: return "Off"
        case .propose: return "Propose"
        case .land: return "Land"
        }
    }
}
