import Foundation
import KiteloopCore
import os.log

/// The fleet-wide area of the control API: which handler answers each route.
@MainActor
struct FleetEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .fleetStatus: return await server.fleetStatus()
        case .quiesceFleet: return await server.quiesceFleet(body: req.body)
        case .resumeFleet: return await server.resumeFleet()
        case .usage: return server.usage()
        case .spend, .spendForecast: return await spend(route, req)
        case .attention, .answerConfigChange, .listConfigChanges, .configChangeOutcome:
            return await waiting(route, req)
        case .appEvents: return server.appEvents(req)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }

    private func waiting(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        let changes = ConfigChangeEndpoints(server: server)
        switch route {
        case .answerConfigChange(let id): return changes.answer(id, body: req.body)
        case .listConfigChanges: return changes.list(for: server.configChangeReader(req))
        case .configChangeOutcome(let id): return changes.outcome(id, for: server.configChangeReader(req))
        default: return await server.attention()
        }
    }

    private func spend(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        if route == .spendForecast {
            return await SpendEndpoints(ledger: server.spendLedger).forecast(req.query)
        }
        var agents: [String: String] = [:]
        for entry in server.registry.openProjects {
            for agent in entry.session.orchestrator.agents { agents[agent.id] = agent.name }
        }
        let routines = Dictionary((server.routines?.routines ?? []).map { ($0.id, $0.name) }) { first, _ in first }
        return await SpendEndpoints(ledger: server.spendLedger, readings: server.rateLimitReadings(),
                                    agentNames: agents, routineNames: routines).answer(req.query)
    }
}

/// The whole fleet: quiesce, usage, spend, what is waiting and the app event feed.
extension KiteloopControlServer {
    /// `GET /v1/events`: every open project's inbox notices as one stream. A
    /// client resuming with `Last-Event-ID` — or `?after=` where a header
    /// cannot be set — first gets every buffered event after it; one with
    /// neither starts from now.
    func appEvents(_ req: HTTPServer.Request) -> HTTPServer.Response {
        let after = (req.header("Last-Event-ID") ?? req.query["after"]).flatMap { Int($0) }
        let feed = eventFeed
        return .sse(keepAlive: 15) { writer in
            let (backlog, live) = await feed.subscribe(after: after)
            // A first comment, which SSE clients ignore: some hold a response
            // back until its body begins, and a quiet feed would otherwise
            // look unanswered until its first event.
            writer.comment("connected")
            for event in backlog { writer.send(event.json, id: String(event.seq)) }
            // A client that hangs up cancels this task, which ends the
            // iteration and so the subscription.
            for await event in live {
                if writer.isClosed { break }
                writer.send(event.json, id: String(event.seq))
            }
        }
    }

    /// `GET /v1/attention`: what is waiting on a person across every open
    /// project — the waiting drawer's list, read through the same
    /// `ProjectSession.waitingReading(pending:)` the drawer reads.
    func attention() async -> HTTPServer.Response {
        .json(await attentionPayload(for: registry.openProjects, appWide: true))
    }

    /// The waiting list of `entries`, written out as `GET /v1/attention`
    /// writes it. `appWide` adds what belongs to no project: the held
    /// configuration changes, and the alarms that name none.
    func attentionPayload(for entries: [ControlSessionRegistry.Entry], appWide: Bool = false) async -> [String: Any] {
        var readings: [WaitingOnYou.ProjectReading] = []
        var waits: [String: [String: AttentionReport.AgentWait]] = [:]
        for entry in entries {
            let pending = await entry.session.orchestrator.notificationStore?.pending() ?? []
            readings.append(entry.session.waitingReading(pending: pending, notices: notices, board: todos))
            waits[entry.session.project.id] = entry.session.chatViewModels.mapValues(\.attentionWait)
        }
        var waiting = WaitingOnYou.capture(projects: readings)
        if appWide {
            waiting = WaitingOnYou.capture(projects: readings, configChanges: configChanges.waiting,
                                           alarms: notices.unclaimedAlarms(by: readings))
        }
        return AttentionReport.payload(waiting) { row in
            guard case .question(let agentID) = row.gate else { return .question }
            return waits[row.projectID]?[agentID] ?? .question
        }
    }


    /// The window `GET /v1/usage` reports spend over: the day the shared
    /// daily budget covers.
    private static let usageHours = 24

    /// `GET /v1/usage`: how close the agents are to their rate limit, and
    /// where the last day's spend went.
    func usage() -> HTTPServer.Response {
        let readings = rateLimitReadings()
        return .json([
            "rateLimit": UsageSummary.closest(readings).map(Self.rateLimitJSON) as Any? ?? NSNull(),
            "agentsReporting": readings.count,
            "spend": usageSpendJSON() as Any? ?? NSNull()
        ])
    }

    /// The rate-limit reading each open project's agents last reported, for
    /// `GET /v1/usage` and `GET /v1/spend` alike.
    func rateLimitReadings() -> [AgentActivityEvent.RateLimitInfo] {
        registry.openProjects.flatMap { entry in
            entry.session.chatViewModels.values.compactMap { $0.agentActivity.rateLimit }
        }
    }

    /// One reading as both endpoints serve it.
    static func rateLimitJSON(_ reading: AgentActivityEvent.RateLimitInfo) -> [String: Any] {
        [
            "status": reading.status,
            "window": reading.window ?? NSNull(),
            "resetsAt": reading.resetsAt.map { iso.string(from: $0) } ?? NSNull(),
            "utilization": reading.utilization ?? NSNull()
        ]
    }

    /// The last day's spend per project, off the same report `GET /v1/report`
    /// serves; nil on a server that keeps no metrics.
    private func usageSpendJSON() -> [String: Any]? {
        guard let metricStore, let groomingLedger else { return nil }
        let report = PortfolioReport.make(runs: metricStore.records, grooming: groomingLedger.records,
                                          period: .last(hours: Self.usageHours, endingAt: Date()))
        return [
            "hours": Self.usageHours,
            "totalUSD": report.total.spendUSD,
            "projects": report.rows.map { ["project": $0.projectName, "spendUSD": $0.spendUSD] },
            "omittedProjects": report.omittedProjects
        ]
    }

    // MARK: - Fleet quiesce

    /// Where the fleet is, in one answer — the poll `GET /v1/projects` was being
    /// used for, reduced to the two booleans a restart actually turns on.
    ///
    /// Safe to call at any time; it starts and stops nothing, and reports
    /// `quiesced: false` for a fleet nobody has held.
    func fleetStatus() async -> HTTPServer.Response {
        .json(Self.fleetJSON(await fleet.reading()))
    }

    /// Stop the fleet taking new work, hold every queue that is advancing, and —
    /// when asked to — wait for the last in-flight run to finish before answering.
    ///
    /// `waitSeconds` is the whole point of the endpoint. Without it a caller is
    /// back to polling, which is what took 120–520 seconds by hand and twice let
    /// the idle window close: the drivers start the next item within seconds of one
    /// ending. Here the gate is closed *first*, so the fleet can only drain, and
    /// the wait is bounded so a stuck run cannot park the connection forever.
    ///
    /// A wait that times out is a 200, not an error: `drained: false` with a count
    /// of what is still finishing is a true answer, and the caller decides whether
    /// to wait again. The only reply that could cost anything is one claiming
    /// drained when it isn't — that is the restart that strands an item.
    func quiesceFleet(body: Data) async -> HTTPServer.Response {
        // A bare POST is the common case, so an empty body is valid — only a body
        // that is present and unreadable is a mistake worth naming.
        var waitSeconds: Double = 0
        if !body.isEmpty {
            guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
                return .error("Body must be a JSON object", status: 400)
            }
            if let raw = json["waitSeconds"] {
                guard let seconds = (raw as? NSNumber)?.doubleValue,
                      seconds >= 0, seconds <= Self.maxQuiesceWaitSeconds else {
                    return .error(
                        "\"waitSeconds\" must be a number in 0…\(Int(Self.maxQuiesceWaitSeconds))",
                        status: 400
                    )
                }
                waitSeconds = seconds
            }
        }

        var reading = await fleet.quiesce()
        if waitSeconds > 0, !reading.drained {
            _ = await fleet.awaitDrained(timeout: waitSeconds)
            // Re-read rather than trusting the boolean: the reading is what the
            // caller acts on, and it has to be the state as of the answer.
            reading = await fleet.reading()
        }
        return .json(Self.fleetJSON(reading))
    }

    /// Reopen the gate and pick back up exactly the queues the quiesce held.
    ///
    /// Always 200, including when there was nothing to resume — which is what a
    /// caller gets after the restart the quiesce was for, since the ledger lives in
    /// memory and the autopilots come back idle. That is not a failure and must not
    /// read as one; `resumed` being empty says it plainly.
    func resumeFleet() async -> HTTPServer.Response {
        let outcome = await fleet.resume()
        var body = Self.fleetJSON(await fleet.reading())
        body["resumed"] = outcome.resumed
        body["skipped"] = outcome.skipped.map { ["project": $0.project, "reason": $0.reason] }
        return .json(body)
    }

    /// The fleet reading as JSON — the same shape from all three endpoints, so a
    /// caller can poll `GET` and read the `POST` reply with one parser.
    private static func fleetJSON(_ reading: FleetQuiesce.Reading) -> [String: Any] {
        [
            "quiesced": reading.quiesced,
            "drained": reading.drained,
            "running": reading.running,
            "summary": reading.summary,
            "projects": reading.projects.map { project in
                [
                    "id": project.id,
                    "name": project.name,
                    "status": project.status,
                    "state": project.state,
                    "running": project.running,
                    "item": project.item as Any,
                    "heldItems": project.heldItems,
                    "heldByQuiesce": project.heldByQuiesce,
                    "action": project.action?.rawValue as Any
                ]
            }
        ]
    }

    /// The ceiling on `waitSeconds`. Ten minutes covers the observed drain by a wide
    /// margin — the hand-run waits were 120–520 seconds against a 5.3-minute median
    /// run — while keeping a wedged run from parking a connection indefinitely.
    static let maxQuiesceWaitSeconds: Double = 600
}
