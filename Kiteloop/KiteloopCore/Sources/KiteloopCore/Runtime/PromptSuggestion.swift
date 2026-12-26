import Foundation

/// The reply Claude Code predicts a person will send next — the grey text its
/// own terminal offers after a turn. A session started with `--prompt-suggestions`
/// writes one line of it after a turn's `result`:
/// `{"type":"prompt_suggestion","suggestion":"Yes, move it to 70%"}`. It
/// belongs to no turn, so the runtime reads it off stdout by itself and the
/// phone offers it as a one-tap reply.
package enum PromptSuggestion {
    /// The flag that asks a session for them.
    package static let argument = "--prompt-suggestions"

    /// Whether the installed Claude Code knows the flag, read off its own
    /// `--help`. A CLI given a flag it does not know refuses to start, so a
    /// session is only asked for suggestions when its CLI lists the flag; no
    /// version number is compared, since nothing here knows which one added it.
    package static func isOffered(inHelp help: String) -> Bool {
        help.split(whereSeparator: \.isWhitespace).contains { $0 == argument }
    }

    /// The suggested reply `line` carries, or nil when the line is anything
    /// else or suggests nothing.
    package static func text(inLine line: String) -> String? {
        guard line.contains("\"prompt_suggestion\""), let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["type"] as? String == "prompt_suggestion",
              let suggestion = (json["suggestion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !suggestion.isEmpty else { return nil }
        return suggestion
    }
}
