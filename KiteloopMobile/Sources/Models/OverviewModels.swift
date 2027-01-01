import Foundation
import WidgetKit

/// `GET /v1/overviews`: every open project as its Overview page on the Mac
/// shows it, in the order of the Mac's tabs — what the Home tab draws.
struct OverviewsReply: Decodable { var projects: [ProjectOverviewInfo]? }

/// One project at a glance: what waits on the person, their to-dos, each
/// agent with the routines it carries, the last thing each routine said, and
/// the backlog's open work where the project keeps one.
struct ProjectOverviewInfo: Decodable, Identifiable {
    /// One routine an agent carries.
    struct Duty: Decodable, Identifiable, Hashable {
        var routine: String
        var name: String?
        var trigger: String?
        var armed: Bool?
        var next: String?
        var lastOutcome: String?
        var needsALook: Bool?

        var id: String { routine }
    }

    /// An agent of the project's team, with what it is on duty for.
    struct Agent: Decodable, Identifiable, Hashable {
        var id: String
        var name: String?
        /// `working`, `idle` or `stopped`; nil for an agent a routine names
        /// that the team does not have.
        var state: String?
        var standing: String?
        var onCall: Bool?
        var needsALook: Bool?
        var duties: [Duty]?

        var isWorking: Bool { state == "working" }
        /// An agent the team has: one a routine merely names has no chat.
        var isOnTeam: Bool { state != nil }

        /// The armed routine that falls first, with when.
        var nextDuty: (name: String, at: Date)? {
            (duties ?? []).filter { $0.armed == true }
                .compactMap { duty in RoutineStamp.date(duty.next).map { (duty.name ?? duty.routine, $0) } }
                .min { $0.1 < $1.1 }
        }

        /// The line under the name: working now, the routine that falls
        /// next, or how the Mac says it stands.
        func line(time: (Date) -> String = RoutineStamp.words) -> String {
            if isWorking { return "Working now" }
            if state == "stopped" { return "Stopped" }
            if let next = nextDuty { return "\(next.name) · \(time(next.at))" }
            return standing ?? ""
        }
    }

    /// The backlog's open work.
    struct Work: Decodable, Hashable {
        var ready: Int?
        var inProgress: Int?
        var atApproval: Int?
        var blocked: Int?
        var running: Bool?
    }

    var project: String
    var summary: String?
    var waiting: [AttentionRow]?
    var todos: [TodoInfo]?
    /// What the project measures itself by; absent from a Mac that keeps none.
    var numbers: [NumberInfo]?
    var onDuty: [Agent]?
    var latest: [NoticeInfo]?
    var work: Work?

    var id: String { project }

    /// What a person's answer is waited on, a due to-do among them.
    var asking: [AttentionRow] { (waiting ?? []).filter(\.needsAnswer) }

    /// The waiting rows the project page lists under "Waiting on you": a
    /// to-do has its own section and an item at its gate its own row there.
    var cards: [AttentionRow] {
        asking.filter { $0.waitingKind != .todo && $0.waitingKind != .approval }
    }

    var hasWorkingAgent: Bool { (onDuty ?? []).contains(where: \.isWorking) }

    /// The project's numbers in one line for its card on Home: `Stars 41 (+3)`.
    var numbersLine: String? {
        let parts = (numbers ?? []).map(\.brief)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Whether one of its agents has a routine that went wrong — what a
    /// folded card still has to show.
    var hasAgentNeedingALook: Bool { (onDuty ?? []).contains { $0.isOnTeam && $0.needsALook == true } }

    /// The home card's line: how many agents, and the routine that falls
    /// next across them.
    ///
    /// Folded, the card no longer lists its agents, so the line names the
    /// ones at work instead of counting them.
    func line(folded: Bool = false, time: (Date) -> String = RoutineStamp.words) -> String {
        let agents = (onDuty ?? []).filter(\.isOnTeam)
        var parts = [agents.count == 1 ? "1 agent" : "\(agents.count) agents"]
        let working = agents.filter(\.isWorking)
        if folded, !working.isEmpty {
            parts.append(working.map { $0.name ?? $0.id }.joined(separator: ", ") + " working")
        } else if !working.isEmpty {
            parts.append("\(working.count) working")
        }
        if let next = agents.compactMap(\.nextDuty).min(by: { $0.at < $1.at }) {
            parts.append("next \(time(next.at))")
        }
        return parts.joined(separator: " · ")
    }
}

/// One of the person's own to-dos, as `GET /v1/todos` and the overview list it.
struct TodoInfo: Decodable, Identifiable, Hashable {
    var id: String
    var title: String?
    var note: String?
    /// Whether its day has come.
    var due: Bool?
    /// `overdue since …`, `due …`, or how it repeats.
    var detail: String?
    var addedBy: String?

    var isDue: Bool { due == true }
}

/// A project opened from the Home tab.
struct ProjectRoute: Hashable {
    let project: String
}

/// An agent to hire, as the sheet fills it in.
struct AgentHire: Equatable {
    /// The models the picker offers; empty takes the project's.
    static let models: [(id: String, name: String)] = [
        ("", "The project's model"), ("fable", "Fable"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku"),
    ]

    var name = ""
    var model = ""
    /// What the agent is for, in the person's words; empty takes the built-in prompt.
    var prompt = ""

    var isReady: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The body of `POST /v1/agents`; nil without a name.
    func body(project: String) -> [String: Any]? {
        guard isReady else { return nil }
        var body: [String: Any] = ["project": project, "name": name.trimmingCharacters(in: .whitespacesAndNewlines)]
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.isEmpty { body["model"] = model }
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prompt.isEmpty { body["systemPrompt"] = prompt }
        return body
    }
}

extension HomeSnapshot {
    /// What the Home tab holds, cut down to what the widget shows.
    init(projects overviews: [ProjectOverviewInfo], at: Date) {
        self.init(projects: overviews.map(Project.init), at: at)
    }

    /// A project's page read its project again: the widget's row for it
    /// follows, so what was answered there is not still counted as waiting.
    static func note(_ overview: ProjectOverviewInfo, at: Date = Date(),
                                defaults: UserDefaults? = UserDefaults(suiteName: group)) {
        guard let next = load(from: defaults)?.replacing(Project(overview), at: at) else { return }
        next.save(to: defaults)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The Mac this was read from is no longer the phone's current one.
    static func forget() {
        clear()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

extension HomeSnapshot.Project {
    /// A project's overview, cut down to its row on the widget.
    init(_ overview: ProjectOverviewInfo) {
        let agents = (overview.onDuty ?? []).filter(\.isOnTeam)
        let next = agents.compactMap(\.nextDuty).min { $0.at < $1.at }
        self.init(name: overview.project, waiting: overview.asking.count, agents: agents.count,
                  working: agents.filter(\.isWorking).count, nextName: next?.name, next: next?.at)
    }
}

/// One number a project measures itself by, as `GET /v1/numbers` and the
/// overview list it.
struct NumberInfo: Decodable, Identifiable, Hashable {
    struct Point: Decodable, Hashable {
        var day: String
        var value: Double
    }

    var name: String
    var label: String?
    var value: Double
    /// The newest reading less the one a week before it.
    var change: Double?
    var goal: Double?
    var reachedGoal: Bool?
    var belowFloor: Bool?
    var points: [Point]?

    var id: String { name }
    var title: String { label ?? name }

    /// A value as a person reads it: whole when it is whole.
    static func words(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    var valueWords: String { Self.words(value) }

    /// `+3`, `−2`, or nil for a number that has not moved.
    var changeWords: String? {
        guard let change, change != 0 else { return nil }
        return (change > 0 ? "+" : "−") + Self.words(abs(change))
    }

    var brief: String { "\(title) \(valueWords)" + (changeWords.map { " (\($0))" } ?? "") }

    /// Under the value on the project's page: the week's move and the goal.
    var detail: String {
        [changeWords.map { "\($0) this week" }, goal.map { "goal \(Self.words($0))" }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}
