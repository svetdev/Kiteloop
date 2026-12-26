import Foundation

/// The note appended to a spawned CLI's system prompt when its agent has the
/// "Operator tools" grant on (`Agent.operatorToolsEnabled`) — how to use the
/// `KITELOOP_OPERATOR_TOKEN` / `KITELOOP_CONTROL_URL` environment it was handed
/// alongside it. Bundled in the binary rather than a knowledge-package file, so
/// it ships with every install and cannot be left out of an agent that has no
/// package at all.
///
/// The list of endpoints is **derived from `ControlRouter.endpoints`**, each
/// line carrying the summary `ControlAPISpec` gives the route, so a route added
/// to the table reaches the note without anyone editing it. Only the framing —
/// the header, what to read first, the human gate — is written by hand. It
/// lives in the services layer because it reads the routing table; the runtime
/// is handed the text rather than reaching up for it.
package enum OperatorToolsKnowledge {

    /// Why the note leaves `route` out of the endpoints an agent may call, or
    /// nil when it lists it.
    package static func exclusionReason(for route: ControlRoute) -> String? {
        if route.isHumanGate { return "a human gate — answers 403 for the operator token" }
        if !route.requiresAuth { return "unauthenticated — not called with a bearer token" }
        if route.isTokenManagement { return "takes the full control token — answers 403 for the operator token" }
        switch route {
        case .registerPushDevice: return "phone-only — registers a phone for push notifications"
        case .registerLiveActivity: return "phone-only — a Live Activity's push token for one turn"
        default: return nil
        }
    }

    /// How the note names an endpoint: method and path relative to
    /// `$KITELOOP_CONTROL_URL`, which already ends in `/v1`.
    package static func citation(_ endpoint: ControlRouter.Endpoint) -> String {
        "\(endpoint.method) $KITELOOP_CONTROL_URL\(relativePath(endpoint))"
    }

    /// What every agent is told, whatever credential it holds: that it runs
    /// inside Kiteloop, what the app's own words mean, and that a schedule or
    /// a reminder is the app's to keep and not its session's. It names no
    /// endpoint, so it is as true for an agent that holds no token.
    package static let orientation = """
    ## Where you are running

    You are an agent in **Kiteloop**, a Mac app in which one person leads a \
    team of agents, project by project. Your process is a session Kiteloop \
    started in the project's folder and keeps between messages; the other \
    agents of the project are its team. The person reads you in the Mac app, \
    on their phone or on their watch, and of a scheduled run they often see \
    only your first line, as a notification.

    When the person asks for something to happen later, or to be told \
    something, they mean Kiteloop's own means:

    - **A routine** is a prompt Kiteloop sends an agent on a schedule — a time \
    of day on some weekdays or days of the month, a time for one date, an \
    interval, or when an event or a folder changes — and whose reply reaches \
    their phone. "Remind me before class", "send me this every morning" and \
    "check that daily" are routines.
    - **A to-do** is something only the person can do. It stays on the \
    project's Overview and their phone until they tick it, and can carry a due \
    date or come round again. "Don't let me forget to order paint" is a to-do.
    - **A notice** tells them something now, and as an **alarm** it waits \
    until they acknowledge it.
    - **A backlog item** is work for an agent to do when it is picked up.

    Do not reach for the session's own timers and pushes, Apple Reminders, \
    `cron` or `launchd` for any of these: they end with your session or never \
    reach the person's phone, and nothing in Kiteloop shows them. If you set \
    one by mistake, say so and take it back.
    """

    /// What an agent whose Operator tools a person turned off is told: where
    /// it runs, and that it holds no credential to act on it.
    package static let withoutAccessNote = orientation + """


    Operator tools are off for you, so you hold no credential for Kiteloop's \
    control API and cannot add any of these yourself. Say which one fits and \
    give the person what to enter — on the project's Routines page or its \
    Overview — or tell them they can turn **Operator Tools** on in your \
    settings. Do not edit Kiteloop's own files or look for another agent's \
    token to get round it.
    """

    package static let note = [
        orientation,
        header,
        readFirst,
        "This token is authorized for the whole API except \(cited(where: \.isHumanGate)), " +
            "which answer **403** for this token — resolving a human gate stays the operator's own call. " +
            "If the work is ready for sign-off, say so and let the operator approve it themselves; " +
            "do not look for another way to mark it done.",
        "The same holds for anything an agent is waiting on the operator for — a permission card, a plan, " +
            "a question, a memory proposal, an alarm to acknowledge — and for an agent's permission mode, yours included: those are " +
            "among the routes above, and a message that is `/mode <name>` is refused the same way. Say what " +
            "is waiting and leave the answer to the operator.",
        "Listing, minting or revoking scoped tokens and webhooks — \(cited(where: \.isTokenManagement)) — " +
            "takes the control token itself and answers 403 for this token too.",
        "A call that changes what agents are allowed to do or what Kiteloop does unattended — hiring, " +
            "editing or removing an agent, a project's or the app's settings, autopilot, the coordinator's " +
            "refill and scheduling, routines, MCP servers — does not " +
            "apply until the operator approves it in the app: the request stays open, with no time limit, " +
            "until they answer. Say that you are waiting on their approval and give the call a long " +
            "timeout. **If the request times out or is cut off, do not ask again**: the change is still " +
            "waiting on its card, and asking again files a second one. Find it with " +
            "`GET $KITELOOP_CONTROL_URL/config-changes` — it lists the changes this token asked for — and " +
            "read `GET $KITELOOP_CONTROL_URL/config-changes/<id>` when you next need to know: `waiting` " +
            "means nobody has answered yet; `approved` means it was applied without you, and `response` " +
            "holds the status and body your call would have been sent; `declined` means they said no; " +
            "`unrecorded` means it was approved but could not be logged, so nothing changed. Check when " +
            "the operator next writes or your work next depends on it rather than polling in a loop. " +
            "Answered changes are kept in memory only: after Kiteloop restarts an id is unknown, and a " +
            "change that was still waiting then was dropped unapplied — ask again. " +
            "**403 \"declined by the person\"** means they said no — do not retry it or look for another route. " +
            "Everyday work is not held and applies at once: editing or deleting a backlog item, stamping " +
            "a template, memory facts, shared context, memory notes and knowledge files.",
        "When your work turns up something only the operator can do — a call to make, a thing to buy, a " +
            "decision that is theirs — add it to their to-dos with `POST $KITELOOP_CONTROL_URL/todos` " +
            "(`project`, `title`, optionally `note`, `due` or `repeat`) as well as saying so: a turn can go " +
            "unread, and a to-do stays on the project's Overview and their phone until they tick it. " +
            "Something they should know now, with nothing to do, is `POST $KITELOOP_CONTROL_URL/notify`. " +
            "Neither is held for approval. A routine is `PUT $KITELOOP_CONTROL_URL/routines/<id>` and is held: " +
            "send it, say it is waiting on their approval, and take back anything else you set for the same thing.",
        "How any of this works is in `GET $KITELOOP_CONTROL_URL/openapi.json` — read that, not the app's source.",
        "Everything else works the same as it does for the operator's terminal session. Every path " +
            "below is relative to `$KITELOOP_CONTROL_URL`, which already ends in `/v1`. For query " +
            "parameters and request bodies read `GET $KITELOOP_CONTROL_URL/openapi.json`; the full " +
            "reference is `docs/control-api.md`.",
        endpointList,
    ].joined(separator: "\n\n")

    private static let header = """
    ## Operator tools

    Your environment carries `KITELOOP_OPERATOR_TOKEN` and `KITELOOP_CONTROL_URL` \
    — credentials for Kiteloop's local control API, the same surface the \
    operator's own terminal session drives to tweak configs, start runs, and \
    check on projects. When the operator asks you to do one of those things in \
    conversation, do it through the API rather than describing how they could.

    Every request needs the header `Authorization: Bearer $KITELOOP_OPERATOR_TOKEN`.
    """

    private static let readFirst = """
    Read first — before changing anything, and before answering "what's wrong \
    with `<project>`": `GET $KITELOOP_CONTROL_URL/projects`, \
    `GET $KITELOOP_CONTROL_URL/report` and `GET $KITELOOP_CONTROL_URL/fleet/quiesce`; \
    then `GET $KITELOOP_CONTROL_URL/backlog?project=<p>` and \
    `GET $KITELOOP_CONTROL_URL/runs?project=<p>` before touching a project's queue or runs.
    """

    /// The endpoints the note lists, grouped by the first path segment after
    /// `/v1` in the order the table first reaches each.
    private static var endpointList: String {
        grouped( ControlRouter.endpoints.filter { exclusionReason(for: $0.route) == nil })
    }

    private static func grouped(_ listed: [ControlRouter.Endpoint]) -> String {
        var groups: [String] = []
        var lines: [String: [String]] = [:]
        for endpoint in listed {
            let group = String(relativePath(endpoint).split(separator: "/").first ?? "")
            if lines[group] == nil { groups.append(group) }
            lines[group, default: []].append("- `\(citation(endpoint))` — \(ControlAPISpec.summary(for: endpoint.route))")
        }
        return groups.map { "### \($0)\n" + (lines[$0] ?? []).joined(separator: "\n") }
            .joined(separator: "\n\n")
    }

    /// The endpoints whose route matches `predicate`, cited and joined into a phrase.
    private static func cited(where predicate: (ControlRoute) -> Bool) -> String {
        let citations = ControlRouter.endpoints.filter { predicate($0.route) }.map { "`\(citation($0))`" }
        guard citations.count > 1, let last = citations.last else { return citations.first ?? "" }
        return citations.dropLast().joined(separator: ", ") + " and " + last
    }

    private static func relativePath(_ endpoint: ControlRouter.Endpoint) -> String {
        let path = endpoint.templatedPath
        return path.hasPrefix("/v1/") ? String(path.dropFirst(3)) : path
    }

    // MARK: - Read-only access

    /// The endpoints an agent whose `controlAccess` is `read` is told about:
    /// those of the full note that `ControlAccess` lets a `read` scoped token
    /// call. Asked of the access rule rather than of the method, so the note
    /// can never list a call the token is refused.
    package static var readOnlyEndpoints: [ControlRouter.Endpoint] {
        ControlRouter.endpoints.filter { endpoint in
            exclusionReason(for: endpoint.route) == nil
                && ControlAccess.refusal(of: .scoped(.read), calling: endpoint.route, as: citation(endpoint)) == nil
        }
    }

    /// The note for an agent spawned with the read token (`AgentReadToken`)
    /// in place of the operator token: the same two variables, the reads only.
    package static let readOnlyNote = [
        orientation,
        readOnlyHeader,
        "Every path below is relative to `$KITELOOP_CONTROL_URL`, which already ends in `/v1`. For query " +
            "parameters read `GET $KITELOOP_CONTROL_URL/openapi.json`; the full reference is `docs/control-api.md`.",
        grouped( readOnlyEndpoints),
    ].joined(separator: "\n\n")

    private static let readOnlyHeader = """
    ## Control API (read-only)

    Your environment carries `KITELOOP_OPERATOR_TOKEN` and `KITELOOP_CONTROL_URL` \
    — credentials for Kiteloop's local control API. Despite the variable's name, \
    the token is **read-only**: it is authorized for the `GET` endpoints listed \
    below and nothing else. Anything that starts, stops, changes, approves or \
    answers something answers **403** for this token. Do not look for another \
    way to make a change: report what you read and what you would change, and \
    leave the change to the operator.

    Every request needs the header `Authorization: Bearer $KITELOOP_OPERATOR_TOKEN`.
    """
}
