import Foundation
import KiteloopCore

extension ProjectSession {

    /// This project read down to what its Overview shows. The one place that
    /// reading is built: the Overview page and `GET /v1/overview` both call
    /// it, so the two cannot disagree.
    func overviewReading(routines: [Routine], runs: [RoutineRun], running: Bool, board: TodoBoard = .shared,
                         next: @escaping (Routine) -> Date?) -> ProjectOverview.Reading {
        let path = project.rootURL.path(percentEncoded: false)
        let folder = project.rootURL.lastPathComponent
        return ProjectOverview.Reading(
            members: orchestrator.teamAgents.map { agent in
                Self.member(id: agent.id, name: agent.name, isStopped: orchestrator.isStoppedByPerson(agent.id),
                            isWorking: chatViewModels[agent.id]?.isStreaming ?? false)
            },
            // The routines that name this project: by its folder's name, as
            // the control API names a project, or by its path.
            routines: routines.filter { $0.project == folder || KiteloopProject.isSamePath($0.project, path) },
            runs: runs,
            projectNames: projectNames,
            work: Self.work(in: backlogViewModel.backlogFile, running: running),
            todos: board.todos(in: project.rootURL),
            today: board.today,
            calendar: board.calendar(),
            next: next)
    }

    /// An agent as the page needs it: stopped when the person stopped it,
    /// working while its turn runs, idle otherwise.
    static func member(id: String, name: String, isStopped: Bool, isWorking: Bool) -> ProjectOverview.Member {
        .init(id: id, name: name, state: isStopped ? .stopped : (isWorking ? .working : .idle))
    }

    /// The backlog's open work; nil for a project with no backlog.
    static func work(in file: BacklogFile?, running: Bool) -> ProjectOverview.Work? {
        guard let file else { return nil }
        let statuses = file.statusByItemID.values
        func count(_ wanted: BacklogItemStatus...) -> Int { statuses.filter(wanted.contains).count }
        return ProjectOverview.Work(ready: count(.ready), inProgress: count(.active, .inReview),
                                    atApproval: count(.awaitingApproval), blocked: count(.blocked), running: running)
    }
}
