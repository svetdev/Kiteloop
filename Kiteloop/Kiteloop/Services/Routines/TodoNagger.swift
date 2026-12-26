import Foundation
import KiteloopCore

/// The morning's push of what is yours to do: once a day, at the digest's
/// time, one notice for each open project that has a to-do due — and none
/// for a project that has nothing to name. What it already sent is read off
/// the notices themselves, so a relaunch does not send the morning twice.
@MainActor
final class TodoNagger {
    static let shared = TodoNagger()

    /// The open projects: what each is called, and where it is.
    var projects: () -> [(name: String, root: URL)] = { [] }
    var board = TodoBoard.shared
    var center = NoticeCenter.shared
    private var telling: Task<Void, Never>?

    init() {}

    /// Sends what the morning owes, unless a look before this one still is.
    @discardableResult
    func look(now: Date, schedule: RoutineSchedule) -> Task<Void, Never> {
        if let telling { return telling }
        let task = Task {
            await self.tell(now: now, schedule: schedule)
            self.telling = nil
        }
        telling = task
        return task
    }

    private func tell(now: Date, schedule: RoutineSchedule) async {
        let calendar = board.calendar()
        let log = center.log
        let notices = await Task.detached { log.all(now: now) }.value
        for project in projects()
        where Todo.morningOwed(project: project.name, schedule: schedule, notices: notices, now: now, calendar: calendar) {
            await board.reload(project.root).value
            let notice = Todo.morningNotice(project: project.name, todos: board.todos(in: project.root),
                                            today: RoutineSchedule.dateKey(now, calendar: calendar),
                                            calendar: calendar, at: now)
            if let notice { await center.raise(notice) }
        }
    }
}
