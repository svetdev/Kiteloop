import Foundation

/// `GET /v1/attention`: everything waiting on a person across every open
/// project, longest-waiting first — the list the Mac's waiting drawer draws.
struct AttentionReply: Decodable {
    var count: Int?
    var summary: String?
    var rows: [AttentionRow]?
}

/// One thing waiting on a person, and the call that deals with it.
struct AttentionRow: Decodable, Identifiable, Hashable {
    struct ProjectRef: Decodable, Hashable {
        var id: String?
        var name: String?
    }

    struct Answer: Decodable, Hashable {
        var method: String?
        var path: String?
    }

    /// What is waiting, as the Mac names it. A kind this build does not know
    /// is kept as a row that opens its project, rather than dropped.
    enum Kind: String {
        case approval, question, plan, prompt, stale, configChange, alarm, todo, other

        /// The row's label, in a person's words.
        var label: String {
            switch self {
            case .approval: "At the gate"
            case .question: "Question"
            case .plan: "Plan to approve"
            case .prompt: "Permission"
            case .stale: "Gone quiet"
            case .configChange: "Settings change"
            case .alarm: "Alarm"
            case .todo: "To do"
            case .other: "Waiting"
            }
        }

        var symbol: String {
            switch self {
            case .approval: "checkmark.seal"
            case .question: "questionmark.bubble"
            case .plan: "list.bullet.clipboard"
            case .prompt: "hand.raised"
            case .stale: "clock.badge.exclamationmark"
            case .configChange: "gearshape.2"
            case .alarm: "bell.badge.fill"
            case .todo: "circle"
            case .other: "bell"
            }
        }
    }

    var id: String
    var kind: String?
    var project: ProjectRef?
    var itemId: String?
    var agentId: String?
    var noticeId: String?
    var todoId: String?
    var title: String?
    var detail: String?
    var since: String?
    var caller: String?
    var gateRefusal: String?
    var answer: Answer?

    var waitingKind: Kind { kind.flatMap(Kind.init(rawValue:)) ?? .other }

    /// The project's name, or empty for a change that names no open project.
    var projectName: String { project?.id?.isEmpty == false ? (project?.name ?? "") : "" }

    /// A settings change's id, read out of the call its row names — and nil
    /// unless that call is the one that answers a change, so the phone never
    /// posts a yes to a path only because a row named it.
    var changeID: String? {
        guard waitingKind == .configChange, let path = answer?.path else { return nil }
        // The path starts with a slash, so the first piece is empty; the id is the fourth.
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == Self.answerPieces.count + 1, !parts[3].isEmpty,
              [parts[0], parts[1], parts[2], parts[4]] == Self.answerPieces else { return nil }
        return parts[3]
    }

    private static let answerPieces = ["", "v1", "config-changes", "answer"]

    /// The alarm a row stands for, when it is one and says which.
    var alarmID: String? { waitingKind == .alarm ? noticeId.flatMap { $0.isEmpty ? nil : $0 } : nil }

    /// The to-do a row stands for — only with the project whose list holds it.
    var todoID: String? {
        guard waitingKind == .todo, !projectName.isEmpty else { return nil }
        return todoId.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Whether the row is answered on this screen. A settings change is: it
    /// has no chat and no item to open, only a yes or a no. So are an alarm,
    /// acknowledged here, and a to-do, ticked here.
    var isAnsweredHere: Bool { changeID != nil || alarmID != nil || todoID != nil }

    /// Whether a person's answer is what it waits on. An item nothing has
    /// touched in a while is worth knowing about, but nothing is held up on
    /// it, and a backlog can have dozens — so it is listed apart and not
    /// counted on the badge.
    var needsAnswer: Bool { waitingKind != .stale }

    /// When it started waiting; nil when the Mac no longer holds the notice.
    var waitingSince: Date? { since.flatMap { try? Date($0, strategy: .iso8601) } }
}

/// How long something has waited, in the largest whole unit: minutes under an
/// hour, hours under a day, days after. Pure, so the wording is pinned.
enum WaitingAge {
    private static let minute: TimeInterval = 60
    private static let hour: TimeInterval = 60 * minute
    private static let day: TimeInterval = 24 * hour

    static func line(since: Date?, now: Date) -> String {
        guard let since else { return "Waiting" }
        let waited = max(0, now.timeIntervalSince(since))
        if waited < minute { return "Just now" }
        if waited < hour { return "\(Int(waited / minute)) min" }
        if waited < day { return "\(Int(waited / hour)) h" }
        return "\(Int(waited / day)) d"
    }
}

/// `GET /v1/memory/proposals`: what a project's agents, or the librarian's
/// pass over their memory, want remembered, merged or forgotten.
struct MemoryProposalsReply: Decodable {
    var proposals: [MemoryProposalInfo]?
}

struct MemoryProposalInfo: Decodable, Identifiable, Hashable {
    var id: String
    var agent: String?
    var source: String?
    var operation: String?
    var topics: [String]?
    var content: String?
    var rationale: String?
    var evidence: String?

    /// What saying yes would do to the agent's memory.
    var effect: String {
        let named = (topics ?? []).joined(separator: ", ")
        switch operation {
        case "add": return "Remember a new fact"
        case "merge": return named.isEmpty ? "Merge facts into one" : "Merge \(named) into one fact"
        case "delete": return named.isEmpty ? "Delete a fact" : "Delete \(named)"
        case "archive": return named.isEmpty ? "Archive a fact" : "Archive \(named)"
        default: return operation ?? "Change memory"
        }
    }

    /// Whether yes removes something, so the button can say so.
    var removes: Bool { operation == "delete" || operation == "archive" }

    /// Who proposed it: the agent itself, or the pass that tidies its memory.
    var proposer: String {
        let who = agent ?? "an agent"
        return source == "librarian" ? "Librarian, for \(who)" : who
    }
}

/// A proposal and the project it belongs to: the answer names both.
struct PendingProposal: Identifiable, Hashable {
    let project: String
    let proposal: MemoryProposalInfo
    var id: String { project + "/" + proposal.id }
}
