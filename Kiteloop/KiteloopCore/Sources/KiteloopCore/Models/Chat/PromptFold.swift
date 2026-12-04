import Foundation

/// The head of a long prompt, drawn in the chat in place of the whole of it
/// until it is expanded.
///
/// An autopilot prompt runs to thousands of lines — a tool-less reviewer's
/// carries the run's diff inline — and SwiftUI lays out and compares a `Text`
/// in full on every pass over the message list, which a streaming turn makes
/// several times a second. A folded prompt costs what its head costs.
package struct PromptFold: Equatable, Sendable {
    /// How many lines of a prompt show before the fold.
    package static let lineLimit = 40
    /// How many characters show before the fold, for a prompt whose lines are long.
    package static let characterLimit = 4_000

    /// The lines that show.
    package let head: String
    /// How many lines the whole prompt has.
    package let totalLines: Int

    /// The fold for `text`, or nil when the whole of it is short enough to show.
    package static func of(_ text: String, lineLimit: Int = lineLimit,
                           characterLimit: Int = characterLimit) -> PromptFold? {
        let scan = scan(text, lineLimit: lineLimit, characterLimit: characterLimit)
        let totalLines = scan.newlines + (text.hasSuffix("\n") || text.isEmpty ? 0 : 1)
        guard var cut = scan.cut else { return nil }
        // Back to the start of the character the cut landed in, so a letter
        // is never shown without the accent that follows it.
        while cut.samePosition(in: text) == nil { cut = text.unicodeScalars.index(before: cut) }
        guard text[cut...].contains(where: { !$0.isWhitespace }) else { return nil }
        return PromptFold(head: String(text[..<cut]), totalLines: totalLines)
    }

    /// Where the first limit reached falls in `text`, and how many newlines
    /// the whole of it holds — one pass over its scalars.
    private static func scan(_ text: String, lineLimit: Int,
                             characterLimit: Int) -> (cut: String.Index?, newlines: Int) {
        var newlines = 0
        var cut: String.Index?
        for (seen, index) in text.unicodeScalars.indices.enumerated() {
            let isNewline = text.unicodeScalars[index] == "\n"
            if isNewline { newlines += 1 }
            if cut == nil, seen == characterLimit || (isNewline && newlines == lineLimit) { cut = index }
        }
        return (cut, newlines)
    }

    /// The control under the head: "… N lines — show all".
    package var expandLabel: String {
        "… \(totalLines) \(totalLines == 1 ? "line" : "lines") — show all"
    }
}
