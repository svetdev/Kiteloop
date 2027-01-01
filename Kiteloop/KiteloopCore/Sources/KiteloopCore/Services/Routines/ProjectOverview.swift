import Foundation

/// A project at a glance, as its Overview page draws it: who is on duty and
/// for what, which alarms nobody has acknowledged, the last thing each source
/// said, and the backlog's work where the project has one. Captured from what
/// the app already holds — nothing here reads a file or asks anyone.
package struct ProjectOverview: Equatable, Sendable {

    /// An agent of the project's team, as the page needs it.
    package struct Member: Equatable, Sendable {
        package enum State: String, Sendable { case working, idle, stopped }

        package let id: String
        package let name: String
        package let state: State

        package init(id: String, name: String, state: State) {
            self.id = id
            self.name = name
            self.state = state
        }
    }

    /// One routine an agent carries: when it next falls and how it last went.
    package struct Duty: Equatable, Sendable, Identifiable {
        package let routine: Routine
        package let next: Date?
        package let last: RoutineRun?

        package var id: String { routine.id }

        /// Whether its last run ended somewhere a person should look: it
        /// failed, was refused, or is waiting on an agent it cannot reach.
        package var needsALook: Bool {
            switch last?.outcome {
            case .failed, .refused, .waiting: return true
            default: return false
            }
        }
    }

    /// One agent on the page, with what it is on duty for. An agent with no
    /// routine is on call: there when spoken to.
    package struct Card: Equatable, Sendable, Identifiable {
        package let id: String
        package let name: String
        /// Nil for an agent a routine names that the team does not have.
        package let state: Member.State?
        package let duties: [Duty]

        package var isOnCall: Bool { duties.isEmpty }
        package var needsALook: Bool { state == nil || duties.contains(where: \.needsALook) }

        /// When the first of its armed routines next falls.
        package var next: Date? { duties.filter(\.routine.armed).compactMap(\.next).min() }

        /// The line under the name.
        package var standing: String {
            switch state {
            case nil: return "Not in this team"
            case .working: return "Working now"
            case .stopped: return "Stopped"
            case .idle: return isOnCall ? "On call" : Self.count(duties.count)
            }
        }

        private static func count(_ duties: Int) -> String { duties == 1 ? "1 routine" : "\(duties) routines" }
    }

    /// The backlog's open work, for a project that keeps one.
    package struct Work: Equatable, Sendable {
        package var ready = 0
        package var inProgress = 0
        package var atApproval = 0
        package var blocked = 0
        /// Whether autopilot is on an item now.
        package var running = false

        package init(ready: Int = 0, inProgress: Int = 0, atApproval: Int = 0, blocked: Int = 0, running: Bool = false) {
            self.ready = ready
            self.inProgress = inProgress
            self.atApproval = atApproval
            self.blocked = blocked
            self.running = running
        }

        /// Nothing open and nothing running: the page leaves the section out.
        package var isEmpty: Bool { ready + inProgress + atApproval + blocked == 0 && !running }

        /// The counts that are not zero, in the order the work moves.
        package var counts: [(label: String, count: Int)] {
            [("ready", ready), ("in progress", inProgress), ("at approval", atApproval), ("blocked", blocked)]
                .filter { $0.1 > 0 }
        }
    }

    /// A to-do still open, with where it stands today.
    package struct OpenTodo: Equatable, Sendable, Identifiable {
        package let todo: Todo
        package let isDue: Bool
        package let detail: String

        package var id: String { todo.id }
    }

    package let cards: [Card]
    /// The person's open to-dos: the due first, longest-waiting first, then
    /// the ones whose day has not come.
    package let todos: [OpenTodo]
    /// The project's alarms nobody has acknowledged, newest first.
    package let alarms: [Notice]
    /// The last thing each routine or script said about the project, newest
    /// first; an alarm still waiting is in `alarms` and not here.
    package let recent: [Notice]
    package let work: Work?

    /// The line under the project's name. `waiting` is how many rows of the
    /// waiting list are this project's, its alarms among them; the to-dos
    /// are counted apart.
    package func summary(waiting: Int) -> String {
        let onDuty = cards.filter { !$0.isOnCall }.count
        let armed = cards.flatMap(\.duties).filter(\.routine.armed).count
        var parts = [cards.count == 1 ? "1 agent" : "\(cards.count) agents"]
        if onDuty > 0 { parts.append("\(armed) of \(cards.flatMap(\.duties).count) routines armed") }
        let open = waiting
        if !todos.isEmpty { parts.append("\(todos.count) to do") }
        parts.append(open == 0 ? "nothing waiting on you" : "\(open) waiting on you")
        return parts.joined(separator: " · ")
    }

    // MARK: - Capture

    /// What goes into a capture: the team, the routines that name this
    /// project with their runs, every notice kept, and the names a notice may
    /// call the project by (its folder's name and its path).
    package struct Reading {
        package var members: [Member]
        package var routines: [Routine]
        package var runs: [RoutineRun]
        package var projectNames: Set<String>
        package var work: Work?
        package var next: (Routine) -> Date?
        /// The project's to-dos, and the day they are read on.
        package var todos: [Todo]
        package var today: String
        package var calendar: Calendar

        package init(members: [Member], routines: [Routine], runs: [RoutineRun], projectNames: Set<String>,
                     work: Work?, todos: [Todo] = [], today: String = "", calendar: Calendar = .current,
                     next: @escaping (Routine) -> Date?) {
            self.todos = todos
            self.today = today
            self.calendar = calendar
            self.members = members
            self.routines = routines
            self.runs = runs
            self.projectNames = projectNames
            self.work = work
            self.next = next
        }
    }

    package static func capture(_ reading: Reading, notices: [Notice]) -> ProjectOverview {
        let mine = Self.notices(notices, for: reading)
        return ProjectOverview(
            cards: cards(for: reading),
            todos: openTodos(in: reading),
            alarms: mine.filter(\.awaitsAcknowledgement),
            recent: latestPerSource(mine.filter { !$0.awaitsAcknowledgement }),
            work: reading.work.flatMap { $0.isEmpty ? nil : $0 })
    }

    private static func openTodos(in reading: Reading) -> [OpenTodo] {
        reading.todos.compactMap { todo -> (String, OpenTodo)? in
            guard let since = todo.openSince(today: reading.today, calendar: reading.calendar) else { return nil }
            return (since, OpenTodo(todo: todo, isDue: since <= reading.today,
                                    detail: todo.detail(today: reading.today, calendar: reading.calendar)))
        }
        .sorted { ($0.0, $0.1.todo.title) < ($1.0, $1.1.todo.title) }
        .map(\.1)
    }

    /// The agents with something to do first, soonest first; then an agent a
    /// routine names that the team lacks; then the rest of the team, in its order.
    private static func cards(for reading: Reading) -> [Card] {
        var unclaimed = reading.routines
        var cards: [Card] = reading.members.map { member in
            let own = unclaimed.filter { names($0.agent, member) }
            unclaimed.removeAll { names($0.agent, member) }
            return Card(id: member.id, name: member.name, state: member.state,
                        duties: own.map { duty(for: $0, in: reading) })
        }
        for (agent, routines) in Dictionary(grouping: unclaimed, by: \.agent).sorted(by: { $0.key < $1.key }) {
            cards.append(Card(id: "absent:\(agent)", name: agent, state: nil,
                              duties: routines.map { duty(for: $0, in: reading) }))
        }
        return cards.enumerated().sorted { precedes($0, $1) }.map(\.element)
    }

    private static func duty(for routine: Routine, in reading: Reading) -> Duty {
        Duty(routine: routine, next: reading.next(routine), last: reading.runs.last { $0.routine == routine.id })
    }

    /// A routine names its agent by id or by name, in any case — as the
    /// control API takes one.
    private static func names(_ agent: String, _ member: Member) -> Bool {
        let key = agent.lowercased()
        return member.id.lowercased() == key || member.name.lowercased() == key
    }

    private static func precedes(_ lhs: (offset: Int, element: Card), _ rhs: (offset: Int, element: Card)) -> Bool {
        let ranks = (rank(lhs.element), rank(rhs.element))
        guard ranks.0 == ranks.1 else { return ranks.0 < ranks.1 }
        let dates = (lhs.element.next ?? .distantFuture, rhs.element.next ?? .distantFuture)
        return dates.0 == dates.1 ? lhs.offset < rhs.offset : dates.0 < dates.1
    }

    private static func rank(_ card: Card) -> Int {
        if card.isOnCall { return 2 }
        return card.state == nil ? 1 : 0
    }

    /// The notices about this project: one of its routines fired, or the
    /// notice names the project.
    private static func notices(_ notices: [Notice], for reading: Reading) -> [Notice] {
        let routines = Set(reading.routines.map(\.id))
        return notices
            .filter { notice in
                notice.routine.map(routines.contains) ?? false
                    || notice.project.map(reading.projectNames.contains) ?? false
            }
            .sorted { $0.at > $1.at }
    }

    /// The newest notice from each routine or source, newest first.
    private static func latestPerSource(_ newestFirst: [Notice]) -> [Notice] {
        var seen = Set<String>()
        return newestFirst.filter { seen.insert($0.routine.map { "routine:\($0)" } ?? "source:\($0.source)").inserted }
    }

    // MARK: - As JSON

    /// The overview as `GET /v1/overview` returns it. `waiting` is this
    /// project's rows of the waiting list, already written out.
    package func json(project: String, waiting: [[String: Any]], numbers: [ProjectNumber] = [], today: String,
                      calendar: Calendar) -> [String: Any] {
        [
            "numbers": numbers.map(\.json),
            "project": project,
            // A due to-do is a waiting row and a to-do both; the line counts it once, as the page does.
            "summary": summary(waiting: waiting.filter { $0["kind"] as? String != "todo" }.count),
            "waiting": waiting,
            "todos": todos.map { entry in
                var out = entry.todo.json(today: today, calendar: calendar)
                out["detail"] = entry.detail
                return out
            },
            "onDuty": cards.map(Self.json(for:)),
            "latest": recent.map(\.json),
            "work": work.map { ["ready": $0.ready, "inProgress": $0.inProgress, "atApproval": $0.atApproval,
                                "blocked": $0.blocked, "running": $0.running] as [String: Any] } ?? NSNull()
        ]
    }

    private static func json(for card: Card) -> [String: Any] {
        [
            "id": card.id, "name": card.name, "state": card.state?.rawValue ?? NSNull(),
            "standing": card.standing, "onCall": card.isOnCall, "needsALook": card.needsALook,
            "duties": card.duties.map { duty -> [String: Any] in
                [
                    "routine": duty.routine.id, "name": duty.routine.name,
                    "trigger": duty.routine.trigger.words ?? NSNull(), "armed": duty.routine.armed,
                    "next": duty.next.map { $0.formatted(.iso8601) } ?? NSNull(),
                    "lastOutcome": duty.last?.outcome.rawValue ?? NSNull(),
                    "lastAt": duty.last.map { $0.at.formatted(.iso8601) } ?? NSNull(),
                    "needsALook": duty.needsALook
                ]
            }
        ]
    }
}
