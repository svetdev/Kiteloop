import Foundation
import KiteloopCore
import os.log

/// The projects area of the control API: which handler answers each route.
@MainActor
struct ProjectEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .listProjects: return await server.listProjects(inSpace: req.query["space"])
        case .openProject: return await server.openProject(body: req.body)
        case .reorderProjects: return await server.reorderProjects(body: req.body)
        case .askAboutProject: return await server.askAboutProject(body: req.body)
        case .pinProjectDocument: return server.pinProjectDocument(body: req.body)
        case .workspaceChanges, .workspaceFile, .previewScreenshot: return await workspace(route, req)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }

    /// The working tree of one open project, read for the phone.
    private func workspace(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        guard let project = req.query["project"] else { return .error("Missing ?project=", status: 400) }
        guard let entry = server.registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        switch route {
        case .workspaceChanges: return await server.workspaceChanges(entry)
        case .workspaceFile: return await server.workspaceFile(entry, path: req.query["path"] ?? "")
        case .previewScreenshot: return await server.previewScreenshot(entry)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }
}

/// Projects: listing, opening, ordering and reading the working tree.
extension KiteloopControlServer {
    // MARK: - Listing projects

    /// Every open project, what it is configured for, what it is doing — and what
    /// it has left to do, so "what is the fleet up to?" is one call rather than
    /// one per project.
    ///
    /// `queue` is the second half of that question. The run state says what is in
    /// flight; without a depth alongside it, a project that has finished its work
    /// and one whose queue is nothing but ungroomed drafts both read as "idle",
    /// and finding out which cost a `GET /v1/backlog` per project.
    func listProjects(_ entries: [ControlSessionRegistry.Entry]) async -> HTTPServer.Response {
        var projects: [[String: Any]] = []
        for entry in entries {
            let name = entry.session.project.rootURL.lastPathComponent
            let config = entry.session.project.loadConfig()
            let queue = Self.queueJSON(Self.judgedBacklog(entry.session.backlogViewModel),
                                       refusedAtGate: Self.refusedAtGateCount(entry.session.backlogViewModel))
            let gateDetail = RunScheduling.gateFullDetail(
                project: name, awaitingApproval: queue["awaitingApproval"] as? Int ?? 0,
                approveReviewPassedRuns: entry.autopilot.approveReviewPassedRuns,
                policy: queueRefill?.policy ?? .default)
            projects.append([
                "id": entry.session.project.id,
                "name": name,
                "path": entry.session.project.rootURL.path(percentEncoded: false),
                "autopilotReady": entry.autopilot.workerAgentID != nil && entry.autopilot.reviewerAgentID != nil,
                "gate": Self.projectGateJSON(entry.session.backlogViewModel) as Any,
                "baseBranch": await Self.effectiveBaseBranch(entry) as Any,
                "unattendedPermissions": "auto",
                "paused": Self.isPaused(entry),
                "pinned": config.pinnedDocument as Any,
                "companions": (config.companions ?? []).map(\.json),
                "space": config.space?.rawValue as Any,
                "run": await Self.runState(entry.autopilot, clearingInconsistencyVia: "GET /v1/projects"),
                "jobs": JobEndpoints.running(entry.session.jobRunner),
                "queue": queue,
                // Null while the gate isn't full — the same reading `/health`'s
                // `holds` and `GET /v1/coordinator/scheduling`'s `lastDecision`
                // give any other hold, computed the same way the scheduler's own
                // eligibility pass computes it (`RunScheduling.gateFullDetail`),
                // so this can never disagree with why a tick actually held.
                "hold": gateDetail.map { ["kind": "gateFull", "reason": $0] } as Any
            ])
        }
        return .json(["projects": projects])
    }

    /// The open projects, or with `?space=` only those labelled as that space
    /// — `unassigned` for the ones no space has been set on.
    func listProjects(inSpace name: String?) async -> HTTPServer.Response {
        guard let name else { return await listProjects(registry.openProjects) }
        guard let filter = ProjectSpaceFilter(named: name) else {
            return .error("\"space\" must be one of: \(ProjectSpaceFilter.names.joined(separator: ", "))", status: 400)
        }
        return await listProjects(registry.openProjects.filter { filter.admits($0.session.project.loadConfig().space) })
    }

    /// The branch this project's runs fork from and land on, resolved: the
    /// configured `baseBranch` when there is one, otherwise the branch the
    /// checkout is on right now — which is what a nil setting means. Null when
    /// neither answers: the root is not a git repository, or its `HEAD` is
    /// detached. `GET /v1/autopilot` reports the setting as written; this is
    /// the one place a driver can read what a run would actually use, so
    /// "run on `quality/rebased`" can be checked against the project it names
    /// instead of against a second registration of the same checkout.
    private static func effectiveBaseBranch(_ entry: ControlSessionRegistry.Entry) async -> String? {
        if let configured = entry.autopilot.baseBranch { return configured }
        let root = entry.session.project.workingURL
        guard WorktreeManager.isGitRepository(at: root) else { return nil }
        let name = await WorktreeManager(projectRoot: root).currentBranchName()
        return name.isEmpty || name == "HEAD" ? nil : name
    }

    /// Whether this project's queue is held — by the human's paused switch on
    /// the fleet board or by `BacklogAutopilot.pause()` (`POST
    /// /v1/autopilot/pause`) — the one condition `startRun` refuses over and
    /// `GET /v1/projects` reports as `paused`, and what `GET /v1/autopilot`
    /// answers with too. Pausing is one act now: either cause reads the same to
    /// every caller — and a pause taken over an item in flight keeps reading
    /// `true` after that item finishes, since the hold is the autopilot's
    /// `queueHeld` rather than the ending run's status.
    static func isPaused(_ entry: ControlSessionRegistry.Entry) -> Bool {
        entry.session.project.loadConfig().paused == true
            || entry.autopilot.isHoldingQueue
    }

    /// How deep the project's queue is, by the statuses a driver acts on.
    ///
    /// `runnable` is the one that decides anything: `ready` counts items somebody
    /// *called* ready, and the gap between the two is exactly the ungroomed work
    /// autopilot would skip. Counted off the same Definition-of-Ready verdicts
    /// `GET /v1/backlog` reports per item, so the two endpoints cannot come to
    /// disagree about grooming — see `judgedBacklog`. It is the grooming gate
    /// alone: `GET /v1/backlog`'s `ready` also subtracts the items the retry
    /// ceiling has retired, which needs the run ledger this count does not read.
    ///
    /// Every field is always present. A project with no backlog, or one the
    /// parser could make nothing of, reports zeros: an omitted block reads as a
    /// build too old to count rather than as a queue with nothing in it.
    private static func queueJSON(_ judged: [JudgedItem], refusedAtGate: Int = 0) -> [String: Any] {
        var counts: [BacklogItemStatus: Int] = [:]
        for entry in judged { counts[entry.item.status, default: 0] += 1 }
        return [
            "ready": counts[.ready] ?? 0,
            "runnable": judged.filter { $0.verdict?.isReady == true }.count,
            "draft": counts[.draft] ?? 0,
            "active": counts[.active] ?? 0,
            "inReview": counts[.inReview] ?? 0,
            "awaitingApproval": counts[.awaitingApproval] ?? 0,
            "refusedAtGate": refusedAtGate,
            "blocked": counts[.blocked] ?? 0
        ]
    }

    // MARK: - Project + team setup

    func openProject(body: Data) async -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let path = json["path"] as? String else {
            return .error("Body must be JSON: { \"path\": \"…\", \"name\"?: \"…\" }", status: 400)
        }
        guard let opener = registry.openProject else {
            return .error("Project opening is unavailable — the app window isn't running", status: 503)
        }
        let url: URL
        switch Self.projectURL(path: path, name: json["name"]) {
        case .success(let resolved): url = resolved
        case .failure(let refusal): return .error(refusal.message, status: refusal.status)
        }
        let outcome = await opener(url)
        guard outcome != .failed, let entry = registry.entry(forProject: url.path(percentEncoded: false)) else {
            return .error("Could not open a project at \(path)", status: 400)
        }
        // 201 only when a session was actually created. An already-open project
        // is re-read from disk and answered 200 `reloaded` — a driver that just
        // groomed the backlog outside the app needs to be able to tell the two
        // apart, and "201 Created" for a call that created nothing is what let a
        // stale in-memory backlog look like a fresh one.
        let reloaded = outcome == .reloaded
        return .json([
            "id": entry.session.project.id,
            "name": entry.session.project.rootURL.lastPathComponent,
            "folder": entry.session.project.workingURL.path(percentEncoded: false),
            "autopilotReady": entry.autopilot.workerAgentID != nil && entry.autopilot.reviewerAgentID != nil,
            "alreadyOpen": reloaded,
            "reloaded": reloaded
        ], status: reloaded ? 200 : 201)
    }

    /// The root to open for `path`, and with `name` the named project of that
    /// name over the folder (ADR-0006), made when it is not there yet. The
    /// folder must exist: a named project is never the first thing in one.
    nonisolated static func projectURL(path: String, name: Any?) -> Result<URL, ControlRefusal> {
        let folder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        guard let name else { return .success(folder) }
        guard let name = name as? String, ProjectFolder.isValidName(name) else {
            return .failure(ControlRefusal(
                "\"name\": a project name is lowercase letters, digits and dashes, not starting with a dash (at most 64)",
                status: 400))
        }
        guard !ProjectFolder.isNamedRoot(folder) else {
            return .failure(ControlRefusal("\(path) is a named project already, and holds no others", status: 400))
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return .failure(ControlRefusal("No folder at \(path)", status: 400))
        }
        let root = ProjectFolder.root(folder: folder, name: name)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            return .failure(ControlRefusal("Couldn't make \(root.path(percentEncoded: false)): "
                                           + error.localizedDescription, status: 500))
        }
        return .success(root)
    }

    /// Pins one file of the project for the phone to show first, or unpins.
    /// The path is held to the project as a read of it is, and need not name
    /// a file that exists yet.
    func pinProjectDocument(body: Data) -> HTTPServer.Response {
        let json = Self.jsonBody(body)
        guard let name = json["project"] as? String else {
            return .error("Body must include \"project\"", status: 400)
        }
        guard let entry = registry.entry(forProject: name) else {
            return .error("Project not open in Kiteloop: \(name)", status: 409)
        }
        let project = entry.session.project
        let path = ProjectConfig.pinnedPath(json["path"] as? String)
        if let path, path.hasPrefix("/") || WorkspaceReader.resolve(root: project.workingURL, relative: path) == nil {
            return .error("\"path\" is a file inside the project, from its root", status: 400)
        }
        var config = project.loadConfig()
        config.pinnedDocument = path
        do { try project.saveConfig(config) } catch {
            return .error("Couldn't save the project's settings: \(error.localizedDescription)", status: 500)
        }
        return .json(["project": project.rootURL.lastPathComponent, "pinned": path as Any? ?? NSNull()])
    }

    // MARK: - The project's working tree, read from the phone

    func workspaceChanges(_ entry: ControlSessionRegistry.Entry) async -> HTTPServer.Response {
        let root = entry.session.project.workingURL.path(percentEncoded: false)
        let result = await Task.detached(priority: .userInitiated) { WorkspaceReader.changes(root: root) }.value
        switch result {
        case .notARepository: return .error("The project is not a git repository, so there is no diff to read", status: 409)
        case .timedOut: return .error("git timed out reading the working tree", status: 504)
        case .changes(let files, let patch, let truncated):
            return .json(["files": files.map { ["status": $0.status, "path": $0.path] },
                          "patch": patch, "truncated": truncated])
        }
    }

    func workspaceFile(_ entry: ControlSessionRegistry.Entry, path: String) async -> HTTPServer.Response {
        let root = entry.session.project.workingURL
        let read = await Task.detached(priority: .userInitiated) { WorkspaceReader.read(root: root, relative: path) }.value
        switch read {
        case .text(let text): return .json(["path": path, "kind": "file", "text": text])
        case .directory(let entries):
            return .json(["path": path, "kind": "directory",
                          "entries": entries.map { ["name": $0.name, "directory": $0.isDirectory] }])
        case .outside: return .error("\(path) is outside the project", status: 403)
        case .ignored: return .error("\(path) is ignored by git, so it stays on the Mac", status: 403)
        case .missing: return .error("No file \(path) in the project", status: 404)
        case .tooLarge(let bytes): return .error("\(path) is \(bytes) bytes; files over \(WorkspaceReader.fileCap) are not sent", status: 413)
        case .binary: return .error("\(path) is not text", status: 415)
        }
    }

    /// The web preview of a window showing this project, as a PNG.
    func previewScreenshot(_ entry: ControlSessionRegistry.Entry) async -> HTTPServer.Response {
        guard let preview = entry.session.chatViewModels.values.lazy.compactMap(\.webPreview).first,
              let png = await preview.snapshotPNG() else {
            return .error("No web preview is open for this project — open one in the Mac's preview pane", status: 409)
        }
        return HTTPServer.Response(status: 200, headers: ["Content-Type": "image/png"], body: png)
    }

    /// Move one open project's tab before another, or to the end — the move a
    /// tab drop makes in the window, through the closure the window installed,
    /// so the phone's drag and the Mac's share one saved order. Answers the
    /// order `GET /v1/projects` now lists.
    func reorderProjects(body: Data) async -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String else {
            return .error("Body must be JSON: { \"project\": \"…\", \"before\": \"…\" | null }", status: 400)
        }
        guard let moving = registry.entry(forProject: project) else {
            return .error("No open project named \(project)", status: 409)
        }
        var beforeID: String?
        if let before = json["before"] as? String {
            guard let target = registry.entry(forProject: before) else {
                return .error("No open project named \(before)", status: 409)
            }
            beforeID = target.session.project.id
        }
        guard let reorder = registry.reorderProject else {
            return .error("Project reordering is unavailable — the app window isn't running", status: 503)
        }
        await reorder(moving.session.project.id, beforeID)
        return .json(["projects": registry.openProjects.map { $0.session.project.rootURL.lastPathComponent }])
    }

    /// Ask the Planner a question about one open project's **source**.
    ///
    /// The read endpoints above answer from what the app already holds — a
    /// queue's depth, an item's status, what a run cost — and they are the cheap
    /// default. This is the expensive exception, for the questions none of them
    /// can reach: whether a file is still there, whether a symbol exists, what a
    /// test actually asserts. It spends a model call with tools, so it is asked
    /// for by name and never taken.
    ///
    /// Read-only, scoped to the one project named, and charged to the portfolio's
    /// daily ceiling — see `CoordinatorQueueRefill.answerFromSource`, which owns
    /// every one of those guarantees. This handler validates the body and
    /// translates the outcome into a status; it grants nothing itself.
    func askAboutProject(body: Data) async -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String,
              let question = (json["question"] as? String) ?? (json["q"] as? String),
              !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .error("Body must include \"project\" and a non-empty \"question\"", status: 400)
        }
        guard let queueRefill else {
            return .error("Cannot read a project's source — no Planner is attached to do the reading",
                          status: 503)
        }
        let outcome = await queueRefill.answerFromSource(project: project, question: question)
        switch outcome {
        case .answered(let name, let answer, let costUSD):
            return .json([
                "project": name,
                // The stated form, so a capped answer says so in the text a
                // caller prints as well as in the flag beside it — a driver that
                // reads only `answer` still learns it was cut.
                "answer": answer.stated,
                "capped": answer.wasCapped,
                "costUSD": costUSD
            ])
        case .unknownProject(let reason):
            return .error(reason, status: 404)
        case .budgetExhausted(let reason):
            return .error(reason, status: 429)
        case .unavailable(let reason):
            return .error(reason, status: 503)
        case .noAnswer(let reason):
            return .error(reason, status: 502)
        }
    }
}
