import Foundation
import KiteloopCore

/// The `/v1/routines` endpoints, answered from the app's routine runner.
@MainActor
struct RoutineEndpoints {
    let routines: RoutineRunner

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .rehearseRoutine(let id):
            guard let rehearsal = await routines.rehearse(id) else { return Self.noRoutine(id) }
            return .json(rehearsal.json)
        case .cancelFollowUp(let id):
            guard routines.cancelFollowUp(id) else { return .error("No follow-up '\(id)' is waiting", status: 404) }
            return .json(["cancelled": id])
        default: return answerAtOnce(route, req)
        }
    }

    private func answerAtOnce(_ route: ControlRoute, _ req: HTTPServer.Request) -> HTTPServer.Response {
        switch route {
        case .listRoutines: return listRoutines(project: req.query["project"])
        case .listRoutineRuns: return listRoutineRuns(query: req.query)
        case .putRoutine(let id): return putRoutine(id: id, body: req.body)
        case .deleteRoutine(let id): return deleteRoutine(id: id)
        case .runRoutine(let id):
            guard routines.runNow(id) != nil else { return Self.noRoutine(id) }
            return .json(["routine": id], status: 202)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }

    private static func noRoutine(_ id: String) -> HTTPServer.Response {
        .error("No routine '\(id)'", status: 404)
    }

    private func listRoutines(project: String?) -> HTTPServer.Response {
        // A file edited by hand is what the list shows, and what fires next.
        if routines.adoptEdits() { routines.look() }
        let listed = routines.routines.filter { project == nil || $0.project == project }
        return .json(["routines": listed.map(self.listed)])
    }

    /// A routine with what only the runner knows beside it: when it next
    /// falls and how it last went.
    private func listed(_ routine: Routine) -> [String: Any] {
        var out = routine.json
        out["when"] = routine.schedule?.words ?? ""
        out["changes"] = routine.schedule?.changes(from: routines.clock(), calendar: routines.calendar()) ?? []
        out["next"] = routines.next(for: routine).map { ISO8601DateFormatter().string(from: $0) } ?? NSNull()
        out["lastRun"] = routines.lastRun(of: routine.id)?.json ?? NSNull()
        out["followUps"] = routines.followUps.filter { $0.routine == routine.id }.sorted { $0.due < $1.due }.map(\.json)
        return out
    }

    private func listRoutineRuns(query: [String: String]) -> HTTPServer.Response {
        let limit = query["limit"].flatMap(Int.init) ?? KiteloopControlServer.transcriptWindow
        let runs = routines.runs.filter { query["routine"] == nil || $0.routine == query["routine"] }
        return .json(["runs": runs.suffix(max(0, limit)).reversed().map(\.json)])
    }

    private func putRoutine(id: String, body: Data) -> HTTPServer.Response {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let existing = routines.routines.first { $0.id == id }
        switch Routine.parse(json, id: id, existing: existing) {
        case .failure(let refusal):
            return .error(refusal.reason, status: 400)
        case .success(let routine):
            do { try routines.put(routine) } catch { return Self.notWritten(error) }
            return .json(["routine": listed(routines.routines.first { $0.id == id } ?? routine)])
        }
    }

    private func deleteRoutine(id: String) -> HTTPServer.Response {
        do {
            guard try routines.remove(id) else { return Self.noRoutine(id) }
            return .json(["removed": id])
        } catch {
            return Self.notWritten(error)
        }
    }

    private static func notWritten(_ error: Error) -> HTTPServer.Response {
        .error("The routines file could not be written: \(error.localizedDescription)", status: 500)
    }
}

/// The `/v1/hooks` endpoints: an outside service firing a routine with its
/// hook's secret, and the control token minting and revoking hooks.
@MainActor
struct RoutineHookEndpoints {
    let routines: RoutineRunner?
    let hooks: RoutineHooks?

    /// The most a webhook call may send; a body over it fires nothing.
    static let bodyLimit = 64 * 1024
    static let secretHeader = "X-Kiteloop-Hook-Secret"

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) -> HTTPServer.Response {
        guard let routines, let hooks else { return .error("This Kiteloop keeps no routine hooks", status: 503) }
        switch route {
        case .fireHook(let name): return fire(name, req, routines: routines, hooks: hooks)
        case .mintHook: return mint(body: req.body, routines: routines, hooks: hooks)
        case .revokeHook(let name):
            guard hooks.revoke(name: name) else { return .error("No hook '\(name)'", status: 404) }
            return .json(["revoked": name])
        default: return KiteloopControlServer.notThisArea(route)
        }
    }

    /// One answer for a missing secret, a wrong one and a name nobody minted,
    /// so a caller without the secret learns nothing about which hooks exist.
    private static let unauthorized = HTTPServer.Response.error("Missing or invalid hook secret", status: 401)

    private func fire(_ name: String, _ req: HTTPServer.Request,
                      routines: RoutineRunner, hooks: RoutineHooks) -> HTTPServer.Response {
        guard let secret = req.header(Self.secretHeader), let hook = hooks.hook(named: name, secret: secret) else {
            return Self.unauthorized
        }
        guard req.body.count <= Self.bodyLimit else {
            return .error("A hook's body may be at most \(Self.bodyLimit / 1024) KB", status: 413)
        }
        let key = RoutineInbox.keyHeaders.lazy.compactMap { req.header($0) }.first { !$0.isEmpty }
        switch routines.deliver(hook.routine, hook: hook.name, body: req.body, key: key) {
        case .noRoutine:
            return .error("Hook '\(name)' fires routine '\(hook.routine)', which no longer exists", status: 404)
        case .duplicate:
            return .json(["routine": hook.routine, "hook": hook.name, "duplicate": true])
        case .taken:
            return .json(["routine": hook.routine, "hook": hook.name], status: 202)
        }
    }

    /// `POST /v1/hooks`: `{name, routine}`, answered with the secret this once.
    private func mint(body: Data, routines: RoutineRunner, hooks: RoutineHooks) -> HTTPServer.Response {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let name = json["name"] as? String ?? ""
        let routine = json["routine"] as? String ?? ""
        guard routines.routines.contains(where: { $0.id == routine }) else {
            return .error("No routine '\(routine)'", status: 400)
        }
        switch hooks.mint(name: name, routine: routine) {
        case .failure(.invalidName):
            return .error("\"name\" must be lowercase letters, digits and hyphens", status: 400)
        case .failure(.nameTaken):
            return .error("A hook is already named '\(name)'", status: 400)
        case .success(let (secret, hook)):
            return .json(["name": hook.name, "routine": hook.routine, "secret": secret,
                          "createdAt": ISO8601DateFormatter().string(from: hook.createdAt)])
        }
    }
}

/// Where the chat stood when a routine's queued prompt got its turn, so what
/// the agent said in that turn can be told from what came before.
@MainActor
private final class QueuedTurnMark {
    var messages = 0

    /// `observer`, with the chat's message count noted as the turn begins.
    func marking(_ observer: @escaping @MainActor (Bool) -> Void,
                 count: @escaping @MainActor () -> Int) -> @MainActor (Bool) -> Void {
        { running in
            if running { self.messages = count() }
            observer(running)
        }
    }
}

/// How a routine reaches the agent it names, and what the day lets it spend.
extension KiteloopControlServer {

    /// The agent `routine` names, or what stands between the routine and it:
    /// a fleet being held for a restart, a project that is not open, an agent
    /// nobody hired.
    func routineAgent(for routine: Routine) -> Result<RoutineAgent, Routine.Refusal> {
        if fleet.isQuiesced { return .failure(Routine.Refusal(problems: ["the fleet is being held for a restart"])) }
        guard let entry = registry.entry(forProject: routine.project) else {
            return .failure(Routine.Refusal(problems: ["project not open in Kiteloop: \(routine.project)"]))
        }
        guard let agent = Self.agent(in: entry, idOrName: routine.agent) else {
            return .failure(Routine.Refusal(problems: ["no agent '\(routine.agent)' in \(routine.project)"]))
        }
        let chat = entry.session.chatViewModel(for: agent.id)
        let project = entry.session.project.rootURL
        let queued = QueuedTurnMark()
        // Sent as typed text, but as a routine's: a command only the person
        // may give is refused in the chat. A turn it started tells the phone
        // when it ends, as a turn started from the phone does — unless it
        // stopped on a question or a plan, whose own notice says so.
        return .success(RoutineAgent(
            folder: project,
            isBusy: { chat.isStreaming },
            send: { text in
                let wasStreaming = chat.isStreaming
                let countBefore = chat.messages.count
                let costBefore = chat.costUSD
                chat.inputText = text
                // Only a turn this send starts is the routine's: text that joins
                // a running turn's queue is charged as the chat it ends up in.
                if !wasStreaming {
                    chat.routineTurnInFlight = routine.id
                    chat.routineNameInFlight = routine.name
                }
                await chat.send(from: .routine)
                chat.routineTurnInFlight = nil
                chat.routineNameInFlight = nil
                // Text that did not join the queue leaves nothing to follow.
                chat.queuedTurnObserver = nil
                guard !wasStreaming else { return RoutineTurn(reply: "", costUSD: 0) }
                return Self.turn(in: chat.messages, since: countBefore, cost: max(0, chat.costUSD - costBefore),
                                 agent: agent.id, model: chat.resolvedModel)
            },
            startFresh: { await chat.startNewChat(routine: routine.name) },
            agentID: agent.id,
            whenQueuedTurnRuns: { chat.queuedTurnObserver = queued.marking($0) { chat.messages.count } },
            queuedTurnEnded: { Self.turn(in: chat.messages, since: queued.messages, agent: agent.id, model: chat.resolvedModel) },
            waitsOnPerson: { chat.waitingStatus != nil },
            followUps: { chat.followUpSetter = $0 },
            note: { chat.takeRoutineNote($0, routine: routine.name) }
        ))
    }

    /// How the turn that began at message `count` ended: the agent's last
    /// reply since, or what the chat showed in place of one.
    static func turn(in messages: [Message], since count: Int, cost: Double = 0, agent: String,
                     model: String?) -> RoutineTurn {
        let reply = lastAgentReply(in: messages, since: count)
        return RoutineTurn(reply: reply, costUSD: cost, agentID: agent, model: model,
                           problem: reply.isEmpty ? lastProblem(in: messages, since: count) : nil)
    }

    /// Why the day's budget refuses an autonomous turn in `folder`; nil when it
    /// does not. Both ceilings apply, as they do to an autonomous run: the
    /// project's own and the portfolio's.
    func routineBudgetRefusal(folder: URL, ledger: DailySpendLedger, portfolioBudgetUSD: Double?) -> String? {
        let path = folder.path(percentEncoded: false)
        let own = registry.entry(forProject: path)?.autopilot.dailyBudgetUSD
        let budget = ProjectDailyBudget(
            project: ledger.budget(own, inProject: path, named: folder.lastPathComponent),
            portfolio: ledger.budget(portfolioBudgetUSD))
        guard case .refuse(let refusal) = budget.decision(for: .autonomous) else { return nil }
        return refusal.eventReason
    }
}
