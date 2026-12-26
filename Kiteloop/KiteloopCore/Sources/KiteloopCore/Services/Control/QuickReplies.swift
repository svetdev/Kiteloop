import Foundation
import KiteloopSettings

/// The phone's one-tap replies, kept on the Mac so every paired phone offers
/// the same ones (`GET /v1/quick-replies`, edited in Settings → Control API).
package enum QuickReplies {
    /// What a list never set reads as: none. A reply worth a tap depends on
    /// who the agent is — "Run the tests" means nothing to one that watches a
    /// room's air — so the list is the person's to write, and the phone
    /// offers Yes and No by itself when the agent has just asked something.
    package static let starters: [String] = []

    /// The list in effect: the saved one, else the starters.
    package static func effective(_ config: GlobalConfig) -> [String] {
        config.quickReplies ?? starters
    }

    /// Settings' text, one reply per line, as the list it saves: each line
    /// trimmed, blank lines dropped.
    package static func list(from text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
