import Foundation
import KiteloopFoundation

/// A project's to-dos, in `.kiteloop/todos.md`: a checklist a person can read
/// and edit by hand, one line each with its fields after ` | ` as a backlog
/// line has them, and an indented line under it for a note.
///
///     - [ ] Order paint for the playground | id:order-paint | due:2026-12-28 | nag:urgent | added:2026-12-24
///       exterior white, 2 gallons
///
/// A line this cannot read is kept as it is and written back where it was.
package struct TodoStore: Sendable {
    package let url: URL

    package init(projectRoot: URL) {
        url = projectRoot.appending(path: ".kiteloop/todos.md")
    }

    package static let heading = "# To do"

    // MARK: - Reading

    package func all() -> [Todo] { Self.parse(text()).compactMap(\.todo) }

    private func text() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    /// A line of the file: a to-do, or text kept as written.
    enum Line: Equatable {
        case todo(Todo)
        case other(String)

        var todo: Todo? { if case .todo(let todo) = self { todo } else { nil } }
    }

    static func parse(_ text: String) -> [Line] {
        var lines: [Line] = []
        var taken = Set<String>()
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if let todo = todo(from: raw, taken: taken) {
                taken.insert(todo.id)
                lines.append(.todo(todo))
            } else if raw.hasPrefix("  "), !raw.trimmingCharacters(in: .whitespaces).isEmpty,
                      case .todo(var above)? = lines.last {
                above.note = [above.note, raw.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty }.joined(separator: " ")
                lines[lines.count - 1] = .todo(above)
            } else {
                lines.append(.other(raw))
            }
        }
        return lines
    }

    /// A checklist line as a to-do. One written by hand with no fields gets
    /// an id from its title and counts as added on no day at all, so it is
    /// open from the start.
    private static func todo(from raw: String, taken: Set<String>) -> Todo? {
        let boxes = ["- [ ] ": false, "- [x] ": true, "- [X] ": true]
        guard let (prefix, ticked) = boxes.first(where: { raw.hasPrefix($0.key) }) else { return nil }
        let parts = raw.dropFirst(prefix.count).components(separatedBy: " | ")
        let title = parts[0].trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        var fields: [String: String] = [:]
        for part in parts.dropFirst() {
            let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2 { fields[pair[0]] = pair[1] }
        }
        let id = fields["id"].flatMap { taken.contains($0) ? nil : $0 } ?? Todo.id(forTitle: title, taken: taken)
        var todo = Todo(id: id, title: title, due: fields["due"].flatMap { RoutineSchedule.isDate($0) ? $0 : nil },
                        nag: fields["nag"].flatMap { Todo.Nag(rawValue: $0) } ?? .daily, addedBy: fields["by"],
                        added: fields["added"] ?? "",
                        done: fields["done"] ?? (ticked ? (fields["added"] ?? "") : nil))
        todo.recurrence = fields["repeat"].flatMap(Todo.Repeat.parse)
        return todo
    }

    // MARK: - Writing

    static func render(_ lines: [Line]) -> String {
        lines.flatMap { line -> [String] in
            switch line {
            case .other(let raw): return [raw]
            case .todo(let todo): return [Self.line(for: todo)] + (todo.note.isEmpty ? [] : ["  " + todo.note])
            }
        }.joined(separator: "\n")
    }

    /// The box is ticked for one done and not coming back; a repeating one
    /// keeps an open box and says when it was last done.
    static func line(for todo: Todo) -> String {
        let ticked = todo.done != nil && todo.recurrence == nil
        return (["- [\(ticked ? "x" : " ")] \(todo.title)"] + fields(of: todo)).joined(separator: " | ")
    }

    /// A to-do's fields as its line carries them: the ones it has, in a fixed order.
    private static func fields(of todo: Todo) -> [String] {
        let named: [(String, String?)] = [
            ("id", todo.id), ("due", todo.due), ("repeat", todo.recurrence?.text),
            ("nag", todo.nag == .daily ? nil : todo.nag.rawValue), ("by", todo.addedBy),
            ("added", todo.added), ("done", todo.done)
        ]
        return named.compactMap { name, value in value.flatMap { $0.isEmpty ? nil : "\(name):\($0)" } }
    }

    private func write(_ lines: [Line]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var text = Self.render(lines)
        if !text.hasSuffix("\n") { text += "\n" }
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Changes the file's lines and writes them back; answers what `change` does.
    private func edit<T>(_ change: (inout [Line]) -> T) throws -> T {
        var lines = Self.parse(text())
        if lines.last == .other("") { lines.removeLast() }
        let answer = change(&lines)
        try write(lines)
        return answer
    }

    package func add(_ todo: Todo) throws {
        try edit { lines in
            if lines.isEmpty { lines = [.other(Self.heading), .other("")] }
            lines.append(.todo(todo))
        }
    }

    /// Marks one done on `day`, or open again with `day` nil. Nil for no such to-do.
    @discardableResult
    package func setDone(_ id: String, on day: String?) throws -> Todo? {
        try edit { lines in
            guard let index = lines.firstIndex(where: { $0.todo?.id == id }), var todo = lines[index].todo else { return nil }
            todo.done = day
            lines[index] = .todo(todo)
            return todo
        }
    }

    /// Takes one out of the file. False for no such to-do.
    @discardableResult
    package func remove(_ id: String) throws -> Bool {
        try edit { lines in
            let before = lines.count
            lines.removeAll { $0.todo?.id == id }
            return lines.count < before
        }
    }
}
