import Foundation

/// When an item's empty attempts already say the next one will come back the
/// same, so the retry ceiling parks it before using up its attempts.
///
/// The ceiling counts attempts that produced no work and retires an item at
/// three. Two patterns made that a waste of a run or two each time:
///
/// - **The same block, twice.** An item blocked twice in a row for the same
///   stated reason will be blocked a third time for it; the third attempt
///   only costs a run.
/// - **An owner's decision.** A worker that correctly refuses because a
///   choice is the owner's — which dataset, which threshold, whether a locked
///   file may change — will refuse again, however many times it is asked.
package enum RepeatedBlock {

    /// How many identical block reasons in a row park an item.
    package static let sameReasonLimit = 2

    /// Phrases a worker uses when the choice is not its to make.
    package static let ownerDecisionPhrases = [
        "owner decision", "owner's decision", "decision from the owner", "needs the owner",
        "owner must decide", "owner needs to decide", "needs a human decision", "a person must decide",
        "needs a decision", "requires a decision"
    ]

    /// Why the item should not run again yet, from the outcomes of its no-work
    /// attempts since it last produced work, oldest first — or nil.
    package static func parkReason(noWorkOutcomes: [String]) -> String? {
        guard let last = noWorkOutcomes.last, last.hasPrefix("blocked:") else { return nil }
        // Read over the whole outcome: a worker's refusal may be recorded after
        // the generic empty-run reason.
        let stated = last.dropFirst("blocked:".count).trimmingCharacters(in: .whitespaces)
        if ownerDecisionPhrases.contains(where: { stated.lowercased().contains($0) }) {
            return "the last attempt says it needs an owner's decision: \(stated)"
        }
        guard let reason = blockReason(last) else { return nil }
        let recent = noWorkOutcomes.suffix(sameReasonLimit).compactMap(blockReason).map(normalized)
        guard recent.count == sameReasonLimit, Set(recent).count == 1 else { return nil }
        return "blocked \(sameReasonLimit) times in a row for the same reason: \(reason)"
    }

    /// Block reasons that state nothing about the item: the empty-run refusal
    /// the ceiling itself counts (`RunWorkEvidence.noWorkPrefix`), and a stall.
    /// Two of those in a row are the ceiling's to judge, at three.
    package static let unstatedReasonPrefixes = ["run produced no work", "stalled:"]

    /// The reason a `blocked:<reason>` outcome gives, or nil for any other.
    static func blockReason(_ outcome: String) -> String? {
        guard outcome.hasPrefix("blocked:") else { return nil }
        let reason = outcome.dropFirst("blocked:".count).trimmingCharacters(in: .whitespaces)
        return reason.isEmpty || unstatedReasonPrefixes.contains(where: reason.hasPrefix) ? nil : reason
    }

    /// A reason with what varies between two tellings of it — case, spacing,
    /// numbers such as durations and counts — taken out.
    static func normalized(_ reason: String) -> String {
        reason.lowercased().filter { !$0.isNumber }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
