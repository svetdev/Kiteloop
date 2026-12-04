import Foundation

/// The models that answered each run's Copilot bridge turns, one entry a
/// turn, by execution — what a run's record says about which model reviewed
/// it and how many Copilot requests it spent.
///
/// An agent on plain `copilot` gets whichever model Copilot chooses, and each
/// turn spends a request from the GitHub Copilot allowance that no dollar
/// figure covers, so the run's record is where both are written down.
package struct BridgeRequestTally: Sendable {
    private var modelsByExecution: [String: [String]] = [:]

    package init() {}

    /// One bridge turn of `executionID`, answered by `model`.
    package mutating func note(executionID: String, model: String) {
        modelsByExecution[executionID, default: []].append(model)
    }

    /// The run's bridge turns in the order they came, removed as they are
    /// read: a run's record is written once, and the tally should not outlive
    /// the runs it describes. Empty for no execution, or one with none.
    package mutating func take(executionID: String?) -> [String] {
        guard let executionID else { return [] }
        return modelsByExecution.removeValue(forKey: executionID) ?? []
    }
}
