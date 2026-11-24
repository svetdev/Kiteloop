import Foundation

/// What a `system` line of an agent's stream carries, kept as the JSON it
/// arrived as.
///
/// A line's fields are whatever the CLI wrote, so they are read as a
/// dictionary — but a dictionary of `Any` cannot cross from the task reading
/// the stream to the one showing it. The JSON text can, so that is what is
/// kept, and `json` reads it back when someone asks.
package struct SystemPayload: Sendable, ExpressibleByDictionaryLiteral {
    private let data: Data

    /// Keeps `json`. A value JSON cannot hold is left out, with its key.
    package init(_ json: [String: Any]) {
        let holdable = json.filter { JSONSerialization.isValidJSONObject([$0.key: $0.value]) }
        data = (try? JSONSerialization.data(withJSONObject: holdable)) ?? Data("{}".utf8)
    }

    package init(dictionaryLiteral elements: (String, Any)...) {
        self.init(Dictionary(elements, uniquingKeysWith: { first, _ in first }))
    }

    /// The line's fields.
    package var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// One field of the line.
    package subscript(key: String) -> Any? { json[key] }
}
