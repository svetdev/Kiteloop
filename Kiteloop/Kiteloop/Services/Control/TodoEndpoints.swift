import Foundation
import KiteloopCore

/// To-dos in the control API — `GET`/`POST /v1/todos`, done, reopen and
/// remove — and `GET /v1/overview`, a project as its Overview page shows it.
@MainActor
struct TodoEndpoints {
    let server: KiteloopControlServer
    /// The name of the credential that called: who a new to-do is added by.
    let caller: String

    func answer(_ route: TodoRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        let body = KiteloopControlServer.jsonBody(req.body)
        guard let name = req.query["project"] ?? body["project"] as? String else {
            return .error("Missing project", status: 400)
        }
        guard let entry = server.registry.entry(forProject: name) else {
            return .error("Project not open in Kiteloop: \(name)", status: 404)
        }
        do {
            return try await answer(route, body: body, all: req.query["all"] == "true", in: entry)
        } catch {
            return .error("Could not write the project's to-dos: \(error.localizedDescription)", status: 500)
        }
    }

    private func answer(_ route: TodoRoute, body: [String: Any], all: Bool,
                        in entry: ControlSessionRegistry.Entry) async throws -> HTTPServer.Response {
        let root = entry.session.project.rootURL
        switch route {
        case .listTodos: return await list(in: root, all: all)
        case .addTodo: return try await add(body, in: root)
        case .todoDone(let id): return json(try await server.todos.setDone(id, true, in: root), id: id)
        case .reopenTodo(let id): return json(try await server.todos.setDone(id, false, in: root), id: id)
        case .removeTodo(let id):
            return try await server.todos.remove(id, in: root) ? .json(["removed": id]) : Self.missing(id)
        case .overview: return await overview(of: entry)
        }
    }

    private static func missing(_ id: String) -> HTTPServer.Response { .error("No to-do \(id)", status: 404) }

    private func json(_ todo: Todo?, id: String) -> HTTPServer.Response {
        guard let todo else { return Self.missing(id) }
        return .json(todo.json(today: server.todos.today, calendar: server.todos.calendar()))
    }

    private func add(_ body: [String: Any], in root: URL) async throws -> HTTPServer.Response {
        switch try await server.todos.add(body, by: caller, in: root) {
        case .failure(let refusal): return .error(refusal.reason, status: 400)
        case .success(let todo): return json(todo, id: todo.id)
        }
    }

    /// The open ones, the due first; with `all`, the done ones after them.
    private func list(in root: URL, all: Bool) async -> HTTPServer.Response {
        await server.todos.reload(root).value
        let today = server.todos.today
        let calendar = server.todos.calendar()
        let todos = server.todos.todos(in: root)
        let open = todos.filter { $0.isOpen(today: today, calendar: calendar) }
            .sorted { Self.rank($0, today, calendar) < Self.rank($1, today, calendar) }
        let listed = open + (all ? todos.filter { !$0.isOpen(today: today, calendar: calendar) } : [])
        return .json([
            "todos": listed.map { $0.json(today: today, calendar: calendar) },
            "open": open.count,
            "due": open.filter { $0.isDue(today: today, calendar: calendar) }.count
        ])
    }

    private static func rank(_ todo: Todo, _ today: String, _ calendar: Calendar) -> String {
        (todo.openSince(today: today, calendar: calendar) ?? "") + " " + todo.title
    }

    private func overview(of entry: ControlSessionRegistry.Entry) async -> HTTPServer.Response {
        let session = entry.session
        await server.todos.reload(session.project.rootURL).value
        let runner = server.routines
        let reading = session.overviewReading(
            routines: runner?.routines ?? [], runs: runner?.runs ?? [],
            running: entry.autopilot.isExecutingRun, board: server.todos,
            next: { [runner] in runner?.next(for: $0) })
        let overview = ProjectOverview.capture(reading, notices: server.notices.log.all(now: server.notices.now()))
        let waiting = await server.attentionPayload(for: [entry])["rows"] as? [[String: Any]] ?? []
        return .json(overview.json(project: session.project.rootURL.lastPathComponent, waiting: waiting,
                                   today: reading.today, calendar: reading.calendar))
    }
}
