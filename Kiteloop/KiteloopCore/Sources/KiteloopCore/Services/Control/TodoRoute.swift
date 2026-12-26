import Foundation
import KiteloopRoutines

/// The `/v1/todos…` endpoints — what the person has to do themselves, kept
/// by a project — and `GET /v1/overview`, a project at a glance.
package enum TodoRoute: Equatable, Sendable {
    case listTodos
    case addTodo
    case todoDone(id: String)
    case reopenTodo(id: String)
    case removeTodo(id: String)
    case overview

    /// Reading is `read`; adding one, ticking it and taking it away are
    /// `operate` — an agent that finds something only the person can do adds
    /// it here, and another app ticks it off.
    package var scope: ControlScope {
        switch self {
        case .listTodos, .overview: return .read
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
        case .overview: return overviewDetail()
        }
    }

    private static var projectQuery: QueryParameter {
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

    private static func overviewDetail() -> Detail {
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
        return Detail(
            id: "projectOverview",
            summary: "A project at a glance",
            description: """
            What the project's Overview page shows, in one read: the rows of the waiting list that \
            are this project's, its to-dos, each agent with the routines it carries, the last thing \
            each routine or script said, and the backlog's open work where the project keeps one.
            """,
            query: [projectQuery],
            responses: [
                Status(code: 200, description: "The overview.", schema: object([
                    "project": string,
                    "summary": string,
                    "waiting": described(array(of: object([:], required: [])), "This project's rows of GET /v1/attention, in its shape."),
                    "todos": array(of: todoSchema),
                    "onDuty": array(of: agent),
                    "latest": described(array(of: object([:], required: [])), "The newest notice from each routine or source, in GET /v1/notices' shape."),
                    "work": nullable(object([
                        "ready": integer, "inProgress": integer, "atApproval": integer, "blocked": integer,
                        "running": bool
                    ], required: ["ready", "inProgress", "atApproval", "blocked", "running"]))
                ], required: ["project", "summary", "waiting", "todos", "onDuty", "latest", "work"])),
                errorStatus(404, "No such open project.")
            ])
    }
}
