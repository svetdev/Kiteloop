import Foundation

/// What the phone hands the watch, as WatchConnectivity carries it: the Mac
/// the phone is paired with, the project in front, and its agents. Shared by
/// the phone app and the watch app, so the two cannot read it differently.
struct WatchContext: Equatable {
    struct Agent: Equatable, Identifiable, Hashable {
        var id: String
        var name: String
    }

    var baseURL = ""
    var token = ""
    var project = ""
    var agents: [Agent] = []

    init(baseURL: String = "", token: String = "", project: String = "", agents: [Agent] = []) {
        self.baseURL = baseURL
        self.token = token
        self.project = project
        self.agents = agents
    }

    init(_ dictionary: [String: Any]) {
        baseURL = dictionary["baseURL"] as? String ?? ""
        token = dictionary["token"] as? String ?? ""
        project = dictionary["project"] as? String ?? ""
        agents = (dictionary["agents"] as? [[String: String]] ?? []).compactMap { entry in
            guard let id = entry["id"], !id.isEmpty else { return nil }
            return Agent(id: id, name: entry["name"] ?? id)
        }
    }

    var dictionary: [String: Any] {
        ["baseURL": baseURL, "token": token, "project": project,
         "agents": agents.map { ["id": $0.id, "name": $0.name] }]
    }

    /// Whether there is anyone to send to: a project with at least one agent.
    var hasAgents: Bool { !project.isEmpty && !agents.isEmpty }

    /// Whether the watch can try the Mac itself, without the phone.
    var reachesMacDirectly: Bool { !baseURL.isEmpty && !token.isEmpty }
}

/// A message spoken or typed on the watch, on its way to an agent.
struct WatchMessage: Equatable {
    var project: String
    var agent: String
    var text: String

    init(project: String, agent: String, text: String) {
        self.project = project
        self.agent = agent
        self.text = text
    }

    /// Nil for a payload that names no agent or says nothing.
    init?(_ dictionary: [String: Any]) {
        guard let project = dictionary["project"] as? String, let agent = dictionary["agent"] as? String,
              let text = (dictionary["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !project.isEmpty, !agent.isEmpty, !text.isEmpty else { return nil }
        self.init(project: project, agent: agent, text: text)
    }

    var dictionary: [String: Any] { ["project": project, "agent": agent, "text": text] }

    /// The body of `POST /v1/agents/message`.
    var body: [String: Any] { ["project": project, "agent": agent, "message": text] }

    static let path = "/v1/agents/message"

    /// The request that hands it to the Mac in `context` directly.
    func request(to context: WatchContext) -> URLRequest? {
        guard let url = URL(string: context.baseURL + Self.path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Why the Mac's answer means it was not taken; nil when it was.
    static func problem(status: Int) -> String? {
        (200..<300).contains(status) ? nil : "The Mac answered \(status)."
    }
}

/// What the phone answers a relayed message with.
enum WatchReply {
    static let sent: [String: Any] = ["ok": true]

    static func failed(_ why: String) -> [String: Any] { ["ok": false, "error": why] }

    /// Why the phone could not deliver it; nil when it did.
    static func problem(in reply: [String: Any]) -> String? {
        reply["ok"] as? Bool == true ? nil : (reply["error"] as? String ?? "The phone did not confirm it.")
    }
}

/// How a message from the watch leaves it, in the order tried: through the
/// phone while it is in reach — the phone has every route to the Mac the
/// person set up — then straight to the Mac over whatever network the watch
/// has, and failing both, queued for the phone to send when it next connects.
enum WatchRoute: Equatable {
    case phone
    case direct
    case queued

    static func order(phoneReachable: Bool, context: WatchContext) -> [WatchRoute] {
        var routes: [WatchRoute] = []
        if phoneReachable { routes.append(.phone) }
        if context.reachesMacDirectly { routes.append(.direct) }
        return routes + [.queued]
    }

    /// What the watch says once the message has left by this route.
    func confirmation(agent: String) -> String {
        switch self {
        case .phone, .direct: return "Sent to \(agent). The reply arrives as a notification."
        case .queued: return "Queued. It is sent to \(agent) when the iPhone is next in reach."
        }
    }
}
