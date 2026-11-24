import Foundation
import KiteloopCore

/// The `/v1/worktrees` endpoints: a project's worktrees as git has them, and
/// the removal of the ones nothing would be lost with.
@MainActor
struct WorktreeEndpoints {
    let registry: ControlSessionRegistry

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .listWorktrees:
            return await list(project: req.query["project"])
        case .removeWorktree:
            return await remove(KiteloopControlServer.jsonBody(req.body))
        case .pruneWorktrees:
            return await prune(KiteloopControlServer.jsonBody(req.body))
        default:
            return KiteloopControlServer.notThisArea(route)
        }
    }

    /// What git has to be told about a project to read its worktrees: where
    /// it is, what its work lands on, and the worktree its run is in.
    static func context(for entry: ControlSessionRegistry.Entry) async -> WorktreeInventory.Context {
        await context(root: entry.session.project.rootURL, autopilot: entry.autopilot)
    }

    static func context(root: URL, autopilot: BacklogAutopilot) async -> WorktreeInventory.Context {
        let running = await autopilot.inFlightRun()?.itemID
        let inUse = running.map { WorktreeSession.worktreeDirectory(for: $0, projectRoot: root).path(percentEncoded: false) }
        return WorktreeInventory.Context(
            projectRoot: root, base: autopilot.baseBranch,
            inUse: Set([inUse].compactMap { $0 }.map(WorktreeInventory.comparable)))
    }

    /// The project a call names, or the refusal it is answered with.
    private enum Named {
        case success(ControlSessionRegistry.Entry)
        case failure(HTTPServer.Response)
    }

    private func entry(_ project: String?) -> Named {
        guard let project, !project.isEmpty else {
            return .failure(.error("\"project\" is required", status: 400))
        }
        guard let entry = registry.entry(forProject: project) else {
            return .failure(.error("Project not open in Kiteloop: \(project)", status: 409))
        }
        return .success(entry)
    }

    private static let notARepository = HTTPServer.Response.error(
        "git could not list this project's worktrees — its folder may not be a git repository", status: 409)

    private func list(project: String?) async -> HTTPServer.Response {
        switch entry(project) {
        case .failure(let response):
            return response
        case .success(let entry):
            let context = await Self.context(for: entry)
            // git is read off the main actor: one call per worktree, and a
            // repository can have dozens.
            guard let worktrees = await Task.detached(operation: { WorktreeInventory.read(context) }).value else {
                return Self.notARepository
            }
            return .json([
                "project": entry.session.project.rootURL.lastPathComponent,
                "base": context.base ?? "HEAD",
                "removable": worktrees.filter { $0.standing == .removable }.count,
                "worktrees": worktrees.map(\.json)
            ])
        }
    }

    private func remove(_ body: [String: Any]) async -> HTTPServer.Response {
        guard let path = body["path"] as? String, !path.isEmpty else {
            return .error("Body must include \"project\" and \"path\"", status: 400)
        }
        switch entry(body["project"] as? String) {
        case .failure(let response):
            return response
        case .success(let entry):
            let context = await Self.context(for: entry)
            switch await Task.detached(operation: { WorktreeInventory.remove(path: path, context) }).value {
            case .success(let removed): return .json(["removed": removed.json])
            case .failure(let refusal): return .error("Not removed: \(refusal.reason)", status: 409)
            }
        }
    }

    private func prune(_ body: [String: Any]) async -> HTTPServer.Response {
        switch entry(body["project"] as? String) {
        case .failure(let response):
            return response
        case .success(let entry):
            let context = await Self.context(for: entry)
            guard let removed = await Task.detached(operation: { WorktreeInventory.removeAllRemovable(context) }).value else {
                return Self.notARepository
            }
            return .json(["removed": removed.map(\.json), "count": removed.count])
        }
    }
}
