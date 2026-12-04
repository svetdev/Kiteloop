import Foundation
import KiteloopCore

/// Jobs in the control API: a project's `flow:job` items, each one shell
/// command run as a supervised process by the project's `JobRunner`.
@MainActor
struct JobEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: JobRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        do {
            switch route {
            case .listJobs: return try list(req.query)
            case .startJob, .cancelJob: return try await act(route, req)
            }
        } catch let refusal as ControlRefusal {
            return .error(refusal.message, status: refusal.status)
        } catch {
            return .error(error.localizedDescription, status: 500)
        }
    }

    private func list(_ query: [String: String]) throws -> HTTPServer.Response {
        guard let name = query["project"], !name.isEmpty else { throw ControlRefusal("Missing ?project=", status: 400) }
        let lines = try Self.lines(query["lines"])
        let entry = try server.openProject(name)
        let runner = entry.session.jobRunner
        return .json([
            "project": entry.session.project.rootURL.lastPathComponent,
            "running": runner.runningJobs.map(\.itemID),
            "shortJobMaxMinutes": runner.shortJobMaxMinutes(),
            "jobs": runner.jobItems.map { Self.json($0, runner: runner, lines: lines) }
        ])
    }

    private func act(_ route: JobRoute, _ req: HTTPServer.Request) async throws -> HTTPServer.Response {
        let fields = KiteloopControlServer.jsonBody(req.body)
        let entry = try server.openProject(fields["project"])
        let itemID = try server.text(fields, "item")
        let runner = entry.session.jobRunner
        guard let item = entry.session.backlogViewModel.item(withID: itemID) else {
            throw ControlRefusal("No item \(itemID)", status: 404)
        }
        let who = server.credentialName(req)
        let result = route == .startJob
            ? await runner.start(itemID: itemID, by: who)
            : await runner.cancel(itemID: itemID, by: who)
        switch result {
        case .success:
            return .json(Self.json(item, runner: runner, lines: JobRunner.tailLines),
                         status: route == .startJob ? 202 : 200)
        case .failure(let refusal):
            throw ControlRefusal(refusal.description, status: 409)
        }
    }

    /// One job item as the API reports it: its latest run, or, for a ready
    /// item with none running, what it waits for.
    static func json(_ item: BacklogItem, runner: JobRunner, lines: Int) -> [String: Any] {
        let state = runner.states[item.id]
        let isCurrent = state.map { !$0.phase.isFinished || item.status != .ready } ?? false
        let current = isCurrent ? state : nil
        var out: [String: Any] = [
            "item": item.id, "title": item.title,
            "phase": current?.phase.rawValue ?? "waiting",
            "slot": (current?.slotOrLong ?? runner.slot(for: item)).rawValue,
            "waitingFor": runner.waitingReason(for: item) ?? NSNull(),
            "logTail": state.map { JobStore.logTail(runner.files($0.itemID), lines: lines) } ?? []
        ]
        guard let state else { return out }
        let iso = ISO8601DateFormatter()
        out["command"] = state.command
        out["pid"] = Int(state.pid)
        out["startedAt"] = iso.string(from: state.startedAt)
        out["endedAt"] = state.endedAt.map(iso.string(from:)) ?? NSNull()
        out["elapsedSeconds"] = Int(state.elapsed(now: Date()))
        out["exitCode"] = state.exitCode.map { Int($0) } ?? NSNull()
        out["reason"] = state.reason ?? NSNull()
        return out
    }

    /// The project's running jobs, as `GET /v1/projects` and
    /// `GET /v1/autopilot` report them beside `run`.
    static func running(_ runner: JobRunner) -> [[String: Any]] {
        let iso = ISO8601DateFormatter()
        let items = runner.jobItems
        return runner.runningJobs.map { job in
            ["item": job.itemID,
             "title": items.first { $0.id == job.itemID }?.title ?? job.itemID,
             "phase": job.phase.rawValue,
             "slot": job.slotOrLong.rawValue,
             "command": job.command,
             "startedAt": iso.string(from: job.startedAt),
             "elapsedSeconds": Int(job.elapsed(now: Date()))]
        }
    }

    private static func lines(_ raw: String?) throws -> Int {
        guard let raw else { return JobRunner.tailLines }
        guard let lines = Int(raw), (0...200).contains(lines) else {
            throw ControlRefusal("lines must be 0…200", status: 400)
        }
        return lines
    }
}
