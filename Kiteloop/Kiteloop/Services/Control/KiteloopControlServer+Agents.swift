import Foundation
import KiteloopCore
import os.log

/// The agents area of the control API: which handler answers each route.
@MainActor
struct AgentEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .interruptAgent, .answerAgentPlan, .answerAgentQuestion:
            return steering(route, req)
        case .answerAgentPermission, .answerAgentChoices, .setAgentMode, .listAgentTasks, .stopAgentTask:
            return await prompt(route, req)
        default:
            return await team(route, req)
        }
    }

    private func team(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .hireAgent: return await server.hireAgent(body: req.body)
        case .updateAgent: return await server.updateAgent(body: req.body)
        case .removeAgent: return server.removeAgent(query: req.query)
        case .listAgents: return await server.listAgents(project: req.query["project"])
        case .messageAgent: return await server.messageAgent(req)
        case .agentTranscript: return server.agentTranscript(query: req.query)
        case .agentEvents: return server.agentEvents(query: req.query)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }

    private func prompt(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .answerAgentPermission: return server.answerAgentPermission(body: req.body)
        case .answerAgentChoices: return server.answerAgentChoices(body: req.body)
        case .setAgentMode: return await server.setAgentMode(body: req.body)
        case .listAgentTasks: return server.listAgentTasks(query: req.query)
        case .stopAgentTask: return server.stopAgentTask(body: req.body)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }

    private func steering(_ route: ControlRoute, _ req: HTTPServer.Request) -> HTTPServer.Response {
        switch route {
        case .interruptAgent: return server.interruptAgent(body: req.body)
        case .answerAgentPlan: return server.answerAgentPlan(body: req.body)
        case .answerAgentQuestion: return server.answerAgentQuestion(body: req.body)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }
}

/// Hiring, messaging and steering a project's agents.
extension KiteloopControlServer {
    func hireAgent(body: Data) async -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String,
              let name = (json["name"] as? String), !name.isEmpty else {
            return .error("Body must include \"project\" and \"name\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        let config = entry.session.project.loadConfig()
        // No model: the project's, else the app's Default Model, else the built-in.
        let model = (json["model"] as? String) ?? SettingInheritance.resolve(
            builtIn: ModelCatalog.defaultModelID,
            app: SettingInheritance.present(entry.session.appDefaultModel),
            project: SettingInheritance.present(config.model)).value
        let permissionMode = (json["permissionMode"] as? String)
            ?? Agent.initialPermissionMode(projectConfig: config)
        let systemPrompt = json["systemPrompt"] as? String
        let avatar = json["avatar"] as? String
        let tools = json["tools"] as? [String]
        // Default: don't steal the user's current view/selection. Opt in with select:true.
        let select: Bool
        switch Self.boolField(json, "select") {
        case .absent: select = false
        case .invalid(let key): return Self.invalidBool(key)
        case .value(let value): select = value
        }

        let agentID = entry.session.addAgent(
            name: name,
            model: model,
            permissionMode: permissionMode,
            avatar: avatar,
            systemPrompt: systemPrompt,
            tools: tools,
            askFirst: Self.strings(json["askFirst"]),
            mcpServers: json["mcpServers"] as? [String],
            select: select
        )
        var reply: [String: Any] = ["agentId": agentID, "name": name, "model": model]
        if let hired = entry.session.orchestrator.agents.first(where: { $0.id == agentID }) {
            reply.merge(await AgentContextFields(registry: registry).fields(of: hired, in: entry)) { stated, _ in stated }
        }
        return .json(reply, status: 201)
    }

    /// Agent id or name, case-insensitively — both are what the UI shows, and
    /// a phone typing either should land on the same agent.
    static func agent(in entry: ControlSessionRegistry.Entry, idOrName: String) -> Agent? {
        let key = idOrName.lowercased()
        return entry.session.orchestrator.agents.first {
            $0.id.lowercased() == key || $0.name.lowercased() == key
        }
    }

    func listAgents(project: String?) async -> HTTPServer.Response {
        guard let project else { return .error("Missing ?project=", status: 400) }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        // Each budget that is set, read against the ledger: spent and standing.
        let budgets = entry.session.orchestrator.agents.compactMap { ProjectSpendBudgets.owned($0) }
        let readings = Dictionary(zip(budgets.map(\.owner), await budgetReadings(budgets)),
                                  uniquingKeysWith: { first, _ in first })
        var agents: [[String: Any]] = []
        for agent in entry.session.orchestrator.agents {
            let row: [String: Any] = ["id": agent.id, "name": agent.name, "model": agent.model,
                                      "state": agent.state.rawValue, "mode": agent.permissionMode,
                                      "budget": readings[.agent(id: agent.id, name: agent.name)] ?? NSNull()]
            agents.append(row.merging(await AgentContextFields(registry: registry).fields(of: agent, in: entry)) { stated, _ in stated })
        }
        return .json(["agents": agents])
    }

    /// Changes an agent already on the team, as saving its editor does.
    func updateAgent(body: Data) async -> HTTPServer.Response {
        let json = Self.jsonBody(body)
        let target = agentTarget(json)
        guard case .found(let entry, let agent) = target else { return target.refusal }
        guard json["permissionMode"] == nil else {
            return .error("The permission mode is changed with POST /v1/agents/mode", status: 400)
        }
        let edit: AgentEdit
        switch AgentEdit.parse(json) {
        case .failure(let refusal): return .error(refusal.reason, status: 400)
        case .success(let parsed): edit = parsed
        }
        if let name = edit.name,
           let refusal = Agent.nameRefusal(name, agentID: agent.id, agents: entry.session.orchestrator.agents) {
            return .error(refusal, status: name.isEmpty ? 400 : 409)
        }
        let effect = entry.session.editAgent(agent.id, edit)
        let saved = entry.session.orchestrator.agents.first { $0.id == agent.id } ?? agent
        let reply: [String: Any] = ["agent": saved.id, "name": saved.name, "model": saved.model,
                                    "applies": effect.rawValue]
        return .json(reply.merging(await AgentContextFields(registry: registry).fields(of: saved, in: entry)) { stated, _ in stated })
    }

    /// Takes an agent off the team, as Remove Agent does in the sidebar. An
    /// agent in the middle of something is left where it is: a turn in flight,
    /// or an autopilot run that would lose its worker or reviewer.
    func removeAgent(query: [String: String]) -> HTTPServer.Response {
        let target = agentTarget(query)
        guard case .found(let entry, let agent) = target else { return target.refusal }
        guard agent.state != .working else {
            return .error("\(agent.name) is mid-turn; stop it first with POST /v1/agents/interrupt", status: 409)
        }
        let staffed = [entry.autopilot.workerAgentID, entry.autopilot.reviewerAgentID].contains(agent.id)
        guard !staffed || entry.autopilot.status == .idle else {
            return .error("An autopilot run is using \(agent.name) as its worker or reviewer", status: 409)
        }
        entry.session.removeAgent(agent.id)
        return .json(["removed": agent.id, "name": agent.name])
    }

    /// A message is run as typed, so one that would move the agent to another
    /// permission mode is refused to the credentials `POST /v1/agents/mode`
    /// refuses.
    func messageAgent(_ req: HTTPServer.Request) async -> HTTPServer.Response {
        let text = Self.jsonBody(req.body)["message"] as? String ?? ""
        if let credential = authScope(req).credential,
           let reason = ControlAccess.messageRefusal(of: credential, sending: text) {
            return .error(reason, status: 403)
        }
        return await messageAgent(body: req.body)
    }

    func messageAgent(body: Data) async -> HTTPServer.Response {
        let json = Self.jsonBody(body)
        let content: AgentMessageContent
        switch AgentMessageContent.parse(json) {
        case .failure(let refusal): return .error(refusal.reason, status: refusal.status)
        case .success(let parsed): content = parsed
        }
        let target = agentTarget(json)
        guard case .found(let entry, let agent) = target else { return target.refusal }
        let wait: Bool
        switch Self.boolField(json, "wait") {
        case .absent: wait = false
        case .invalid(let key): return Self.invalidBool(key)
        case .value(let value): wait = value
        }
        return await deliver(content, to: agent.id, in: entry, wait: wait)
    }

    /// Without `wait`, answered as soon as the message is in: the reply comes
    /// over GET /v1/agents/events, from `after` on, rather than holding the
    /// request open for a turn that can outlast any client's timeout. With it,
    /// answered when the turn ends, with the reply.
    /// The images go in with the text, as files dropped on the Mac's input do.
    private func deliver(_ content: AgentMessageContent, to agentID: String, in entry: ControlSessionRegistry.Entry,
                         wait: Bool) async -> HTTPServer.Response {
        let vm = entry.session.chatViewModel(for: agentID)
        // Mid-turn, send() queues rather than interleaving — answer that
        // honestly instead of blocking this request on someone else's turn.
        let wasStreaming = vm.isStreaming
        let countBefore = vm.messages.count
        guard wait else {
            var reply: [String: Any] = ["agent": agentID, "queued": wasStreaming, "started": !wasStreaming]
            if let last = vm.messages.last { reply["after"] = last.id.uuidString }
            let projectName = entry.session.project.rootURL.lastPathComponent
            let agentName = Self.agent(in: entry, idOrName: agentID)?.name ?? agentID
            Task {
                vm.pendingAttachments += content.attachments
                vm.inputText = content.text
                await vm.send()
                guard !wasStreaming else { return }
                Self.announceTurnEnd(project: projectName, agentID: agentID, agentName: agentName,
                                     reply: Self.lastAgentReply(in: vm.messages, since: countBefore),
                                     waiting: vm.waitingStatus)
            }
            return .json(reply)
        }
        vm.pendingAttachments += content.attachments
        vm.inputText = content.text
        await vm.send()
        if wasStreaming { return .json(["agent": agentID, "queued": true]) }
        return .json(["agent": agentID, "queued": false,
                      "reply": Self.lastAgentReply(in: vm.messages, since: countBefore)])
    }

    /// A turn the phone started has stopped. Waiting on a question or a plan,
    /// its Live Activity says so and the notice that raised pushes itself;
    /// finished, the activity ends and the phone gets a push of its own.
    private static func announceTurnEnd(project: String, agentID: String, agentName: String,
                                        reply: String, waiting: String?) {
        let relay = PushRelay.shared
        if let waiting {
            relay.updateActivity(project: project, agent: agentID, working: false, status: waiting, line: reply, ends: false)
            return
        }
        relay.updateActivity(project: project, agent: agentID, working: false, status: "Done", line: reply, ends: true)
        relay.turnFinished(project: project, agentID: agentID, agentName: agentName, reply: reply)
    }

    /// The end of a turn the phone resumed by answering a plan or a question.
    private static func announceResumedTurnEnd(_ vm: some AgentChatSource, project: String, agent: Agent,
                                               since countBefore: Int) {
        announceTurnEnd(project: project, agentID: agent.id, agentName: agent.name,
                        reply: lastAgentReply(in: vm.messages, since: countBefore), waiting: vm.waitingStatus)
    }

    /// The reply: the last agent text since the caller's message went in.
    static func lastAgentReply(in messages: [Message], since countBefore: Int) -> String {
        messages.suffix(from: min(countBefore, messages.count))
            .reversed()
            .compactMap { msg -> String? in
                guard case .agent = msg.sender, case .text(let text) = msg.content else { return nil }
                return text
            }
            .first ?? ""
    }

    /// What the chat showed in place of a reply: the last error or system
    /// line since the caller's message went in. Nil when it showed none.
    static func lastProblem(in messages: [Message], since countBefore: Int) -> String? {
        messages.suffix(from: min(countBefore, messages.count)).reversed().compactMap { msg -> String? in
            if case .error(let text) = msg.content { return text }
            if case .system = msg.sender, case .text(let text) = msg.content { return text }
            return nil
        }.first
    }

    func agentTranscript(query: [String: String]) -> HTTPServer.Response {
        guard let project = query["project"] else { return .error("Missing ?project=", status: 400) }
        guard let agentRef = query["agent"] else { return .error("Missing ?agent=", status: 400) }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        guard let agent = Self.agent(in: entry, idOrName: agentRef) else {
            return .error("No agent '\(agentRef)' in this project", status: 404)
        }
        let limit = query["limit"].flatMap(Int.init) ?? Self.transcriptWindow
        let names = Dictionary(entry.session.orchestrator.agents.map { ($0.id, $0.name) }) { first, _ in first }
        let messages = AgentTranscript.tail(of: entry.session.chatViewModels[agent.id]?.messages ?? [], limit: limit,
                                            agentName: { names[$0] ?? $0 })
        var answer: [String: Any] = ["agent": agent.id, "messages": messages]
        if let suggestion = entry.session.orchestrator.suggestedReplies[agent.id] { answer["suggestion"] = suggestion }
        return .json(answer)
    }

    // MARK: - Steering an agent from the phone

    /// The open project and the agent a request body names, or the answer
    /// that says which is missing.
    private enum AgentTarget {
        case found(ControlSessionRegistry.Entry, Agent)
        case refused(HTTPServer.Response)

        /// The refusal, for a caller that has already matched `.found` away.
        var refusal: HTTPServer.Response {
            guard case .refused(let response) = self else { return .error("Agent resolved", status: 500) }
            return response
        }
    }

    private func agentTarget(_ json: [String: Any]) -> AgentTarget {
        guard let project = json["project"] as? String, let agentRef = json["agent"] as? String else {
            return .refused(.error("Body must include \"project\" and \"agent\"", status: 400))
        }
        guard let entry = registry.entry(forProject: project) else {
            return .refused(.error("Project not open in Kiteloop: \(project)", status: 409))
        }
        guard let agent = Self.agent(in: entry, idOrName: agentRef) else {
            return .refused(.error("No agent '\(agentRef)' in this project", status: 404))
        }
        return .found(entry, agent)
    }

    static func jsonBody(_ body: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }

    /// Stops the agent's turn, as the Mac's Stop button does. Messages you had
    /// queued during the turn go back into the Mac's input box, and the answer
    /// carries them as `returned` so the phone can put them in its draft.
    func interruptAgent(body: Data) -> HTTPServer.Response {
        let target = agentTarget(Self.jsonBody(body))
        guard case .found(let entry, let agent) = target else { return target.refusal }
        let vm = entry.session.chatViewModel(for: agent.id)
        guard vm.isStreaming else { return .json(["agent": agent.id, "interrupted": false]) }
        let returned = vm.queuedTypedMessages.joined(separator: "\n\n")
        vm.interrupt()
        return .json(["agent": agent.id, "interrupted": true, "returned": returned])
    }

    /// Answers a plan card the way its buttons do: build in Auto or Accept
    /// Edits, or keep planning with what should change.
    func answerAgentPlan(body: Data) -> HTTPServer.Response {
        let json = Self.jsonBody(body)
        let target = agentTarget(json)
        guard case .found(let entry, let agent) = target else { return target.refusal }
        guard let messageID = (json["message"] as? String).flatMap(UUID.init(uuidString:)),
              let answer = (json["answer"] as? String).flatMap(Message.PlanProposal.Answer.init(rawValue:)) else {
            return .error("Body must include \"message\" (a plan's id) and \"answer\": approveAuto, approveAcceptEdits or keepPlanning", status: 400)
        }
        let vm = entry.session.chatViewModel(for: agent.id)
        guard Self.isOpenPlan(messageID, in: vm.messages) else {
            return .error("No open plan \(messageID.uuidString) in this chat — answered already, or not a plan", status: 409)
        }
        // Approving starts the build turn when the agent is idle; this request
        // does not wait it out — the stream shows the card answered and the turn.
        let feedback = json["feedback"] as? String
        let project = entry.session.project.rootURL.lastPathComponent
        let countBefore = vm.messages.count
        Task {
            await vm.answerPlan(messageID: messageID, with: answer, feedback: feedback)
            Self.announceResumedTurnEnd(vm, project: project, agent: agent, since: countBefore)
        }
        return .json(["agent": agent.id, "message": messageID.uuidString, "answer": answer.rawValue])
    }

    private static func isOpenPlan(_ id: UUID, in messages: [Message]) -> Bool {
        guard let message = messages.first(where: { $0.id == id }), case .plan(let plan) = message.content else { return false }
        return plan.answer == nil
    }

    /// Answers the question the agent stopped to ask — only the one it is
    /// waiting on now, as the Mac's bubble does.
    func answerAgentQuestion(body: Data) -> HTTPServer.Response {
        let json = Self.jsonBody(body)
        let target = agentTarget(json)
        guard case .found(let entry, let agent) = target else { return target.refusal }
        guard let request = json["request"] as? String, let answer = json["answer"] as? String,
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .error("Body must include \"request\" and a non-empty \"answer\"", status: 400)
        }
        let vm = entry.session.chatViewModel(for: agent.id)
        guard vm.pendingHumanToolCallID == request else {
            return .error("The agent is not waiting on question \(request) — answered already, or moved past", status: 409)
        }
        // The answer resumes the turn; this request does not wait it out.
        let project = entry.session.project.rootURL.lastPathComponent
        let countBefore = vm.messages.count
        Task {
            await vm.respondToHuman(requestID: request, answer: answer)
            Self.announceResumedTurnEnd(vm, project: project, agent: agent, since: countBefore)
        }
        return .json(["agent": agent.id, "request": request])
    }

    /// The text fields an answer rewords — none when it carries no `input`.
    /// Rewording is part of an allow, and all of it must be text: nil for an
    /// `input` that is not, which is refused whole rather than allowed as asked.
    private static func rewording(_ input: Any?, allowing: Bool) -> [String: String]? {
        guard let input else { return [:] }
        return allowing ? input as? [String: String] : nil
    }

    /// A list of strings from a body, or none.
    private static func strings(_ raw: Any?) -> [String] {
        raw as? [String] ?? []
    }

    /// Answers a permission card as its buttons do.
    func answerAgentPermission(body: Data) -> HTTPServer.Response {
        let json = Self.jsonBody(body)
        let target = agentTarget(json)
        guard case .found(let entry, let agent) = target else { return target.refusal }
        guard let request = json["request"] as? String, let answer = json["answer"] as? String,
              ["allow", "always", "deny"].contains(answer) else {
            return .error("Body must include \"request\" and \"answer\": allow, always or deny", status: 400)
        }
        guard let edits = Self.rewording(json["input"], allowing: answer != "deny") else {
            return .error("\"input\" rewords an allow: an object of the call's text fields, each a string", status: 400)
        }
        let remembering = answer == "always" ? json["always"] as? Int ?? 0 : nil
        let vm = entry.session.chatViewModel(for: agent.id)
        guard vm.answerPermission(requestID: request, allow: answer != "deny", remembering: remembering,
                                  edits: edits) else {
            return .error("No open permission card \(request) to answer that way — answered already, taken back, "
                + "it offers nothing at that position, or \"input\" names something that is not one of its text fields",
                          status: 409)
        }
        return .json(["agent": agent.id, "request": request, "answer": answer, "edited": !edits.isEmpty])
    }

    /// Answers the model's own questions, one answer each.
    func answerAgentChoices(body: Data) -> HTTPServer.Response {
        let json = Self.jsonBody(body)
        let target = agentTarget(json)
        guard case .found(let entry, let agent) = target else { return target.refusal }
        guard let request = json["request"] as? String, let answers = json["answers"] as? [String] else {
            return .error("Body must include \"request\" and \"answers\", one per question", status: 400)
        }
        guard entry.session.chatViewModel(for: agent.id).answerChoices(requestID: request, answers: answers) else {
            return .error("No open questions card \(request) those answers fit — answered already, taken back, "
                + "or they do not number its questions or one is blank", status: 409)
        }
        return .json(["agent": agent.id, "request": request])
    }

    /// Moves the agent to a permission mode, as `/mode` does in its chat.
    func setAgentMode(body: Data) async -> HTTPServer.Response {
        let json = Self.jsonBody(body)
        let target = agentTarget(json)
        guard case .found(let entry, let agent) = target else { return target.refusal }
        guard let mode = json["mode"] as? String,
              await entry.session.chatViewModel(for: agent.id).setPermissionMode(named: mode) else {
            return .error("Body must include \"mode\": auto, acceptEdits, plan, default, dontAsk or bypassPermissions", status: 400)
        }
        let stored = entry.session.orchestrator.agents.first { $0.id == agent.id }?.permissionMode ?? mode
        return .json(["agent": agent.id, "mode": stored])
    }

    /// The subagents and background shells the agent's session has running.
    func listAgentTasks(query: [String: String]) -> HTTPServer.Response {
        let target = agentTarget(query)
        guard case .found(let entry, let agent) = target else { return target.refusal }
        let tasks = (entry.session.chatViewModels[agent.id]?.runningTasks ?? []).map { task -> [String: Any] in
            var row: [String: Any] = ["id": task.taskID, "kind": Self.taskKindName(task.kind), "description": task.description]
            if let subagent = task.subagentType { row["subagent"] = subagent }
            return row
        }
        return .json(["agent": agent.id, "tasks": tasks])
    }

    private static func taskKindName(_ kind: AgentTaskKind) -> String {
        switch kind {
        case .subagent: "subagent"
        case .backgroundShell: "shell"
        case .other(let name): name
        }
    }

    /// Stops one running task and leaves the session going.
    func stopAgentTask(body: Data) -> HTTPServer.Response {
        let json = Self.jsonBody(body)
        let target = agentTarget(json)
        guard case .found(let entry, let agent) = target else { return target.refusal }
        guard let task = json["task"] as? String else {
            return .error("Body must include \"task\"", status: 400)
        }
        guard entry.session.chatViewModel(for: agent.id).stopTask(task) else {
            return .error("No running task \(task) in this agent's session", status: 409)
        }
        return .json(["agent": agent.id, "task": task])
    }

    /// How many of the newest messages a transcript read answers and an event
    /// stream watches, unless the caller says otherwise.
    static let transcriptWindow = 50

    /// The agent's chat as it happens: every new or changed message from
    /// `after` on, and the agent starting and ending turns. The stream watches
    /// the same window a transcript read answers.
    func agentEvents(query: [String: String]) -> HTTPServer.Response {
        guard let project = query["project"] else { return .error("Missing ?project=", status: 400) }
        guard let agentRef = query["agent"] else { return .error("Missing ?agent=", status: 400) }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        guard let agent = Self.agent(in: entry, idOrName: agentRef) else {
            return .error("No agent '\(agentRef)' in this project", status: 404)
        }
        let vm = entry.session.chatViewModel(for: agent.id)
        let after = query["after"].flatMap(UUID.init(uuidString:))
        let limit = query["limit"].flatMap(Int.init) ?? Self.transcriptWindow
        let agentID = agent.id
        let names = Dictionary(entry.session.orchestrator.agents.map { ($0.id, $0.name) }) { first, _ in first }
        return .sse(keepAlive: 15) { writer in
            await AgentChatStream.run(vm, agentID: agentID, after: after, limit: limit,
                                      agentName: { names[$0] ?? $0 }, writer: writer)
        }
    }
}
