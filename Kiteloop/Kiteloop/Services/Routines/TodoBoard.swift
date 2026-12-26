import Foundation
import KiteloopCore

/// Every open project's to-dos, held in memory so a page draws them without
/// reading a file, and the one place they are changed from: the Overview, the
/// control API and the morning's push all go through here.
@MainActor @Observable
final class TodoBoard {
    static let shared = TodoBoard()

    private(set) var byRoot: [String: [Todo]] = [:]
    @ObservationIgnored private var reading: Set<String> = []
    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored var calendar: () -> Calendar = { .current }

    init() {}

    /// Today, as a to-do's dates are written.
    var today: String { RoutineSchedule.dateKey(now(), calendar: calendar()) }

    /// One key for a folder however its URL was made: with or without the
    /// trailing slash a directory URL carries.
    static func key(_ root: URL) -> String {
        let path = root.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The project's to-dos as last read; the first ask starts the reading.
    func todos(in root: URL) -> [Todo] {
        let key = Self.key(root)
        if byRoot[key] == nil, !reading.contains(key) { reload(root) }
        return byRoot[key] ?? []
    }

    /// Reads the project's file again, off the main thread.
    @discardableResult
    func reload(_ root: URL) -> Task<Void, Never> {
        let key = Self.key(root)
        reading.insert(key)
        return Task {
            let todos = await Task.detached { TodoStore(projectRoot: root).all() }.value
            self.reading.remove(key)
            if self.byRoot[key] != todos { self.byRoot[key] = todos }
        }
    }

    /// Reads every project already read once again: the file may have been
    /// edited by hand, or by an agent.
    func reloadAll() {
        for key in byRoot.keys { reload(URL(fileURLWithPath: key, isDirectory: true)) }
    }

    /// Makes one change to the project's file off the main thread, then reads it again.
    private func change<T: Sendable>(in root: URL, _ work: @escaping @Sendable (TodoStore) throws -> T) async throws -> T {
        let answer = try await Task.detached { try work(TodoStore(projectRoot: root)) }.value
        await reload(root).value
        return answer
    }

    /// Adds a to-do from what a caller sent; answers it, or what is wrong.
    func add(_ body: [String: Any], by caller: String?, in root: URL) async throws -> Result<Todo, Routine.Refusal> {
        await reload(root).value
        let made = Todo.make(from: body, taken: Set(todos(in: root).map(\.id)), addedBy: caller, today: today)
        guard case .success(let todo) = made else { return made }
        try await change(in: root) { try $0.add(todo) }
        return made
    }

    /// Marks one done today, or open again. Nil for no such to-do.
    func setDone(_ id: String, _ done: Bool, in root: URL) async throws -> Todo? {
        let day = done ? today : nil
        return try await change(in: root) { try $0.setDone(id, on: day) }
    }

    func remove(_ id: String, in root: URL) async throws -> Bool {
        try await change(in: root) { try $0.remove(id) }
    }
}
