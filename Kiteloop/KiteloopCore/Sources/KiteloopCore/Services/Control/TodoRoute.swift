import Foundation
import KiteloopRoutines

/// The `/v1/todos…` endpoints — what the person has to do themselves, kept
/// by a project — `GET /v1/overview`, a project at a glance,
/// `GET /v1/overviews`, every open project that way in one read, and
/// `/v1/numbers…`, the numbers a project measures itself by.
package enum TodoRoute: Equatable, Sendable {
    case listTodos
    case addTodo
    case todoDone(id: String)
    case reopenTodo(id: String)
    case removeTodo(id: String)
    case overview
    case overviews
    case listNumbers
    case recordNumber
    case removeNumber(name: String)

    /// Reading is `read`; adding one, ticking it and taking it away are
    /// `operate` — an agent that finds something only the person can do adds
    /// it here, and another app ticks it off.
    package var scope: ControlScope {
        switch self {
        case .listTodos, .overview, .overviews, .listNumbers: return .read
        default: return .operate
        }
    }
}

/// What each `TodoRoute` accepts and returns.
extension ControlAPISpec {
    static func todoDetail(for route: TodoRoute) -> Detail {
        switch route {
        case .listTodos: return listTodosDetail()
        case .addTodo: return addTodoDetail()
        case .todoDone: return changeTodoDetail(id: "todoDone", summary: "Mark a to-do done", description: """
            Done today. One that repeats comes back the next time its day falls; any other is \
            finished. Marking one already done answers it as it stands.
            """)
        case .reopenTodo: return changeTodoDetail(id: "reopenTodo", summary: "Open a to-do again", description: """
            Takes back that it was done.
            """)
        case .removeTodo: return removeTodoDetail()
        case .listNumbers, .recordNumber, .removeNumber: return numberDetail(for: route)
        default: return overviewDetail(for: route)
        }
    }

    private static func overviewDetail(for route: TodoRoute) -> Detail {
        route == .overviews ? overviewsDetail() : overviewDetail()
    }

    static var projectQuery: QueryParameter {
        QueryParameter(name: "project", required: true, schema: string, description: "The project, by name or path.")
    }

    static var todoSchema: [String: Any] {
        object([
            "id": string, "title": string, "note": string,
            "nag": described(enumOf(Todo.Nag.allCases.map(\.rawValue)), """
                quiet is shown on the project's pages only. daily, the default, is named in the morning's \
                push once it is due. urgent has that push shown through a Focus.
                """),
            "dueOn": described(string, "The day a one-off is due, yyyy-MM-dd."),
            "repeat": described(string, "How it comes back: daily, weekly:mon,thu or monthly:1,last."),
            "addedBy": described(string, "Who added it: the credential's name."),
            "added": described(string, "The day it was added, yyyy-MM-dd."),
            "doneOn": described(string, "The day it was last done, yyyy-MM-dd."),
            "open": described(bool, "Whether it is still to do."),
            "due": described(bool, "Whether its day has come: an open one with no date is due at once."),
            "openSince": described(string, "The day it has been waiting since, yyyy-MM-dd.")
        ], required: ["id", "title", "nag", "added", "open", "due"])
    }

    private static func listTodosDetail() -> Detail {
        Detail(
            id: "listTodos",
            summary: "A project's to-dos",
            description: """
            What the person has to do themselves, as the project keeps it in `.kiteloop/todos.md`: \
            the open ones, the due first. `all=true` adds the ones done.
            """,
            query: [projectQuery,
                    QueryParameter(name: "all", required: false, schema: bool,
                                   description: "true includes the to-dos that are done.")],
            responses: [
                Status(code: 200, description: "The to-dos.", schema: object([
                    "todos": array(of: todoSchema),
                    "open": described(integer, "How many are still to do."),
                    "due": described(integer, "How many of those have their day come.")
                ], required: ["todos", "open", "due"])),
                errorStatus(404, "No such open project.")
            ])
    }

    private static func addTodoDetail() -> Detail {
        Detail(
            id: "addTodo",
            summary: "Add a to-do for the person",
            description: """
            Something only the person can do — order the paint, review the month's summary. It \
            stays in front of them, on the project's Overview and in the waiting list, until it is \
            marked done. Not a backlog item: no agent runs it.
            """,
            requestBody: object([
                "project": described(string, "The project that keeps it, by name or path."),
                "title": described(string, "What there is to do, in one line."),
                "note": described(string, "Anything worth having beside it."),
                "due": described(string, "The day it is due, yyyy-MM-dd. Absent, it is due at once."),
                "repeat": described(string, "In place of due: daily, weekly:mon,thu or monthly:1,last."),
                "nag": described(enumOf(Todo.Nag.allCases.map(\.rawValue)), "How hard it tries to be seen. Defaults to daily.")
            ], required: ["project", "title"]),
            responses: [
                Status(code: 200, description: "Added.", schema: todoSchema),
                errorStatus(400, "No title, a date or a repeat that cannot be read, or both of them."),
                errorStatus(404, "No such open project.")
            ])
    }

    private static func changeTodoDetail(id: String, summary: String, description: String) -> Detail {
        Detail(
            id: id,
            summary: summary,
            description: description,
            query: [projectQuery],
            responses: [
                Status(code: 200, description: "The to-do as it now stands.", schema: todoSchema),
                errorStatus(404, "No such open project, or no such to-do in it.")
            ])
    }

    private static func removeTodoDetail() -> Detail {
        Detail(
            id: "removeTodo",
            summary: "Take a to-do off the list",
            description: "Removes its line from the project's file. For one that will not be done; one that was is marked done.",
            query: [projectQuery],
            responses: [
                Status(code: 200, description: "Removed.", schema: object(["removed": string], required: ["removed"])),
                errorStatus(404, "No such open project, or no such to-do in it.")
            ])
    }

    private static func overviewsDetail() -> Detail {
        Detail(
            id: "projectOverviews",
            summary: "Every open project at a glance",
            description: """
            What GET /v1/overview returns, for every open project in one read and in the order \
            the Mac shows its tabs — a front page across projects for a phone or another app.
            """,
            responses: [
                Status(code: 200, description: "The overviews.", schema: object([
                    "projects": array(of: overviewSchema)
                ], required: ["projects"]))
            ])
    }

    private static func overviewDetail() -> Detail {
        Detail(
            id: "projectOverview",
            summary: "A project at a glance",
            description: """
            What the project's Overview page shows, in one read: the rows of the waiting list that \
            are this project's, its to-dos, each agent with the routines it carries, the last thing \
            each routine or script said, and the backlog's open work where the project keeps one.
            """,
            query: [projectQuery],
            responses: [
                Status(code: 200, description: "The overview.", schema: overviewSchema),
                errorStatus(404, "No such open project.")
            ])
    }

    private static var overviewSchema: [String: Any] {
        let duty = object([
            "routine": string, "name": string, "trigger": nullable(string), "armed": bool,
            "next": nullable(["type": "string", "format": "date-time"]),
            "lastOutcome": nullable(string), "lastAt": nullable(["type": "string", "format": "date-time"]),
            "needsALook": bool
        ], required: ["routine", "name", "armed", "needsALook"])
        let agent = object([
            "id": string, "name": string,
            "state": described(nullable(enumOf(["working", "idle", "stopped"])),
                               "null for an agent a routine names that the team does not have."),
            "standing": string, "onCall": described(bool, "True for an agent that carries no routine."),
            "needsALook": bool, "duties": array(of: duty)
        ], required: ["id", "name", "standing", "onCall", "needsALook", "duties"])
        return object([
            "project": string,
            "summary": string,
            "waiting": described(array(of: object([:], required: [])), "This project's rows of GET /v1/attention, in its shape."),
            "todos": array(of: todoSchema),
            "numbers": described(array(of: numberSchema), "The numbers the project keeps, as GET /v1/numbers lists them."),
            "onDuty": array(of: agent),
            "latest": described(array(of: object([:], required: [])), "The newest notice from each routine or source, in GET /v1/notices' shape."),
            "work": nullable(object([
                "ready": integer, "inProgress": integer, "atApproval": integer, "blocked": integer,
                "running": bool
            ], required: ["ready", "inProgress", "atApproval", "blocked", "running"]))
        ], required: ["project", "summary", "waiting", "todos", "numbers", "onDuty", "latest", "work"])
    }
}

/// What the `/v1/numbers…` endpoints accept and return.
extension ControlAPISpec {
    static func numberDetail(for route: TodoRoute) -> Detail {
        switch route {
        case .recordNumber: return recordNumberDetail()
        case .removeNumber: return removeNumberDetail()
        default: return listNumbersDetail()
        }
    }

    static var numberSchema: [String: Any] {
        object([
            "name": described(string, "What readings are filed under: letters, digits, - and _."),
            "label": described(string, "What the pages call it; the name where none was given."),
            "value": described(number, "The newest reading."),
            "at": described(["type": "string", "format": "date-time"], "When the newest reading was taken."),
            "change": described(nullable(number), "The newest reading less the one a week before it; null with one reading."),
            "goal": described(number, "Where it should get to, if the project said."),
            "floor": described(number, "What it should not fall under, if the project said."),
            "reachedGoal": bool, "belowFloor": bool,
            "points": described(array(of: object(["day": string, "value": number], required: ["day", "value"])),
                                "The last reading of each of the past \(NumberStore.daysDrawn) days that has one, oldest first.")
        ], required: ["name", "label", "value", "at", "change", "reachedGoal", "belowFloor", "points"])
    }

    private static func listNumbersDetail() -> Detail {
        Detail(
            id: "listNumbers",
            summary: "The numbers a project measures itself by",
            description: """
            Stars, visits, followers — whatever the project chose. Each is the newest reading, how \
            it moved over the week and a value a day to draw, read from `.kiteloop/numbers.jsonl`. \
            A project that keeps none answers an empty list.
            """,
            query: [projectQuery],
            responses: [
                Status(code: 200, description: "The numbers.", schema: object([
                    "numbers": array(of: numberSchema)
                ], required: ["numbers"])),
                errorStatus(404, "No such open project.")
            ])
    }

    private static func recordNumberDetail() -> Detail {
        Detail(
            id: "recordNumber",
            summary: "Write down a reading of one of a project's numbers",
            description: """
            Adds a reading, taken now. `label`, `goal` and `floor` say what to call the number, \
            where it should get to and what it should not fall under; sent once, they stand until \
            sent again, and `null` takes one away. The person is sent a notice the first time a \
            reading is at or over the goal, or under the floor. A script with no credential adds \
            a line to `.kiteloop/numbers.jsonl` in place of this call.
            """,
            requestBody: object([
                "project": described(string, "The project that keeps it, by name or path."),
                "name": described(string, "Letters, digits, - and _."),
                "value": described(number, "The reading. Absent, only what is said about the number changes."),
                "label": described(nullable(string), "What the pages call it."),
                "goal": described(nullable(number), "Where it should get to."),
                "floor": described(nullable(number), "What it should not fall under.")
            ], required: ["project", "name"]),
            responses: [
                Status(code: 200, description: "The number as it now stands.", schema: numberSchema),
                errorStatus(400, "No name, a name with other characters, a value that is not a number, or nothing to write down."),
                errorStatus(404, "No such open project.")
            ])
    }

    private static func removeNumberDetail() -> Detail {
        Detail(
            id: "removeNumber",
            summary: "Stop keeping one of a project's numbers",
            description: "Takes its readings and what was said about it out of the project's files.",
            query: [projectQuery],
            responses: [
                Status(code: 200, description: "Removed.", schema: object(["removed": string], required: ["removed"])),
                errorStatus(404, "No such open project, or no such number in it.")
            ])
    }
}
