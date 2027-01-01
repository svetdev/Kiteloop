import Foundation
import KiteloopCore

/// To-dos in the control API — `GET`/`POST /v1/todos`, done, reopen and
/// remove — `GET /v1/overview`, a project as its Overview page shows it,
/// `GET /v1/overviews`, every open project that way, and `/v1/numbers`, the
/// numbers a project measures itself by.
@MainActor
struct TodoEndpoints {
    let server: KiteloopControlServer
    /// The name of the credential that called: who a new to-do is added by.
    let caller: String

    func answer(_ route: TodoRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        if route == .overviews { return await overviews() }
        let body = KiteloopControlServer.jsonBody(req.body)
        guard let name = req.query["project"] ?? body["project"] as? String else {
            return .error("Missing project", status: 400)
        }
        guard let entry = server.registry.entry(forProject: name) else {
            return .error("Project not open in Kiteloop: \(name)", status: 404)
        }
        do {
            if let numbers = try await NumberEndpoints(server: server, caller: caller).answer(route, body, in: entry) {
                return numbers
            }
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
        default: return .json(await overview(of: entry))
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

    /// Every open project, in the Mac's tab order.
    private func overviews() async -> HTTPServer.Response {
        var projects: [[String: Any]] = []
        for entry in server.registry.openProjects { projects.append(await overview(of: entry)) }
        return .json(["projects": projects])
    }

    private func overview(of entry: ControlSessionRegistry.Entry) async -> [String: Any] {
        let session = entry.session
        await server.todos.reload(session.project.rootURL).value
        let runner = server.routines
        let reading = session.overviewReading(
            routines: runner?.routines ?? [], runs: runner?.runs ?? [],
            running: entry.autopilot.isExecutingRun, board: server.todos,
            next: { [runner] in runner?.next(for: $0) })
        let overview = ProjectOverview.capture(reading, notices: server.notices.log.all(now: server.notices.now()))
        let waiting = await server.attentionPayload(for: [entry])["rows"] as? [[String: Any]] ?? []
        let numbers = await NumberEndpoints(server: server, caller: caller).numbers(in: session.project.rootURL)
        return overview.json(project: session.project.rootURL.lastPathComponent, waiting: waiting, numbers: numbers,
                             today: reading.today, calendar: reading.calendar)
    }
}

/// `GET`/`POST /v1/numbers` and `DELETE /v1/numbers/{name}`: the readings a
/// project keeps of what it measures itself by. The files are read and
/// written off the main actor.
@MainActor
struct NumberEndpoints {
    let server: KiteloopControlServer
    let caller: String

    /// Nil for a route that is not one of these.
    func answer(_ route: TodoRoute, _ body: [String: Any],
                in entry: ControlSessionRegistry.Entry) async throws -> HTTPServer.Response? {
        let root = entry.session.project.rootURL
        switch route {
        case .listNumbers: return .json(["numbers": await numbers(in: root).map(\.json)])
        case .recordNumber: return try await record(body, in: root)
        case .removeNumber(let name):
            let store = NumberStore(projectRoot: root)
            let removed = try await Task.detached { try store.remove(name) }.value
            return removed ? .json(["removed": name]) : .error("No number \(name)", status: 404)
        default: return nil
        }
    }

    func numbers(in root: URL) async -> [ProjectNumber] {
        let store = NumberStore(projectRoot: root), now = server.notices.now(), calendar = server.todos.calendar()
        return await Task.detached { store.numbers(now: now, calendar: calendar) }.value
    }

    private func record(_ body: [String: Any], in root: URL) async throws -> HTTPServer.Response {
        let name = body["name"] as? String ?? ""
        let value = (body["value"] as? NSNumber)?.doubleValue
        let said = Self.said(body)
        if let problem = Self.problem(name: name, body: body, hasValue: value != nil, saysSomething: said != nil) {
            return .error(problem, status: 400)
        }
        let store = NumberStore(projectRoot: root), now = server.notices.now(), by = caller
        try await Task.detached {
            if let said {
                var defined = store.definitions()
                defined[name] = said(defined[name] ?? NumberDefinition())
                try store.save(defined)
            }
            if let value { try store.record(NumberReading(name: name, value: value, at: now, by: by)) }
        }.value
        await NumberCrossings.tell(in: root, center: server.notices, calendar: server.todos.calendar())
        guard let number = await numbers(in: root).first(where: { $0.name == name }) else {
            return .json(["name": name, "defined": true])
        }
        return .json(number.json)
    }

    private static func problem(name: String, body: [String: Any], hasValue: Bool, saysSomething: Bool) -> String? {
        if !NumberStore.isValidName(name) { return "\"name\" is letters, digits, - and _" }
        if body["value"] != nil, !hasValue { return "\"value\" is a number" }
        return hasValue || saysSomething ? nil : "Send a value, or a label, a goal or a floor"
    }

    /// What the body says about the number, as a change to what is already
    /// said: a key sent replaces, `null` takes away, a key absent stands.
    private static func said(_ body: [String: Any]) -> (@Sendable (NumberDefinition) -> NumberDefinition)? {
        let keys = ["label", "goal", "floor"].filter { body[$0] != nil }
        guard !keys.isEmpty else { return nil }
        let label = body["label"] as? String
        let goal = (body["goal"] as? NSNumber)?.doubleValue, floor = (body["floor"] as? NSNumber)?.doubleValue
        return { old in
            var new = old
            if keys.contains("label") { new.label = label }
            if keys.contains("goal") { new.goal = goal }
            if keys.contains("floor") { new.floor = floor }
            return new
        }
    }
}

/// Tells the person when one of a project's numbers has crossed its goal or
/// its floor — looked for when a reading arrives over the API and when a
/// routine's check has run in the project, which is when a script adds one.
enum NumberCrossings {
    @MainActor
    static func tell(in root: URL, center: NoticeCenter, calendar: Calendar = .current) async {
        let store = NumberStore(projectRoot: root), now = center.now()
        guard FileManager.default.fileExists(atPath: store.definitionsURL.path(percentEncoded: false)) else { return }
        let texts = await Task.detached { (try? store.crossings(now: now, calendar: calendar)) ?? [] }.value
        let project = root.lastPathComponent
        for text in texts {
            await center.raise(Notice(at: now, title: project, text: text, source: "number", project: project))
        }
    }
}
