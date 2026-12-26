import Foundation
import KiteloopCore

extension ProjectSession {

    /// This project, read down to what `WaitingOnYou` needs: its gated items,
    /// the agents holding something only a person can answer, its stale flags
    /// and the inbox notices that dress them.
    ///
    /// The one place that reading is built — the waiting drawer and
    /// `GET /v1/attention` both call it, so the two cannot disagree about
    /// which rows exist. `pending` is passed in rather than read here: the
    /// store is an actor, and the drawer reads this on `body`'s path.
    func waitingReading(pending: [NotificationItem], notices: NoticeCenter = .shared,
                        board: TodoBoard = .shared) -> WaitingOnYou.ProjectReading {
        let agents = orchestrator.agents
        let today = board.today
        let calendar = board.calendar()
        return WaitingOnYou.ProjectReading(
            id: project.id,
            name: project.rootURL.lastPathComponent,
            path: project.rootURL.path(percentEncoded: false),
            gatedItems: backlogViewModel.gatedItemsForDrawer,
            // An agent holding an `ask_human`, an unanswered plan card or
            // a card its session is stopped on — the same flags its chat
            // draws the answer box and the cards' buttons from, so the
            // row goes the moment each is answered.
            askingAgents: chatViewModels
                .filter { $0.value.pendingHumanToolCallID != nil || $0.value.hasOpenPlanCard || $0.value.openPromptCount > 0 }
                .map { agentID, _ in
                    .init(id: agentID,
                          name: agents.first { $0.id == agentID }?.name ?? agentID)
                },
            // Read from the cache `refreshStaleFlags` keeps current, not
            // recomputed here: the drawer reads this on `body`'s own path, and
            // a live git log per open item is exactly the synchronous I/O it
            // must never do.
            staleItems: backlogViewModel.staleFlags.map { flag in
                .init(id: flag.itemID, title: flag.title, status: flag.status, lastTouched: flag.lastTouched)
            },
            pending: pending,
            alarms: notices.alarms(about: projectNames).map { alarm in
                .init(id: alarm.id, title: alarm.title, detail: alarm.body, since: alarm.at, source: alarm.source)
            },
            // Only the ones whose day has come: a to-do due next week is on
            // the Overview, not in the list of what waits.
            todos: board.todos(in: project.rootURL).filter { $0.isDue(today: today, calendar: calendar) }.map { todo in
                .init(id: todo.id, title: todo.title, detail: todo.detail(today: today, calendar: calendar),
                      since: todo.openSince(today: today, calendar: calendar)
                          .flatMap { RoutineSchedule.date($0, calendar: calendar) })
            }
        )
    }

    /// What a notice may call this project: its folder's name, its path, its id.
    var projectNames: Set<String> {
        [project.rootURL.lastPathComponent, project.rootURL.path(percentEncoded: false), project.id]
    }
}

extension ChatViewModel {
    /// What the chat holds open, in the order its answer box takes them: an
    /// `ask_human`, then a plan card, then any other card.
    var attentionWait: AttentionReport.AgentWait {
        if pendingHumanToolCallID != nil { return .question }
        return hasOpenPlanCard ? .plan : .prompt
    }
}

/// Where a clicked row of the waiting list goes: one of three places, and
/// exactly one of them.
enum WaitingGateRoute {
    @MainActor
    static func take(_ row: WaitingOnYou.Row, change: (String) -> Void, acknowledge: (String) -> Void,
                     open: (String) -> Void) {
        switch row.gate {
        // A held configuration change belongs to no tab: its card opens over
        // whatever is in front.
        case .configChange(let requestID):
            change(requestID)
        // An alarm that names no open project has no page to be acknowledged
        // on, so its row is the button.
        case .alarm(let noticeID) where row.projectID.isEmpty:
            acknowledge(noticeID)
        default:
            open(row.projectID)
        }
    }
}
