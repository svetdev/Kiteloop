import Foundation

/// `GET /v1/routines`: the prompts the Mac sends an agent on a schedule, an
/// event or a folder change, each with when it next falls and how it last
/// went. Every field but the id is optional, as in `ControlModels`.
struct RoutinesReply: Decodable { var routines: [RoutineInfo]? }

struct RoutineInfo: Decodable, Identifiable, Hashable {
    struct Trigger: Decodable, Hashable {
        var on: String?
        var watch: String?
    }

    struct Budget: Decodable, Hashable {
        var ceilingUSD: Double?
        var period: String?
    }

    var id: String
    var name: String?
    var project: String?
    var agent: String?
    var prompt: String?
    var trigger: Trigger?
    var armed: Bool?
    var precheck: String?
    var conversation: String?
    var budget: Budget?
    /// When its runs are announced: `each`, `quiet` or `digest`.
    var notify: String?
    /// What its agent asked to be reminded of and has not been sent yet,
    /// earliest first.
    var followUps: [RoutineFollowUp]?
    /// The schedule in words; empty for a routine an event or a folder fires.
    var when: String?
    var next: String?
    var lastRun: RoutineRun?

    var title: String { name ?? id }
    var isArmed: Bool { armed == true }

    /// What fires it, in words: the Mac's own for a schedule, and the event
    /// or the folder for a routine with no clock.
    var triggerLine: String {
        if let on = trigger?.on { return "When the project raises \(on)" }
        if let watch = trigger?.watch { return "When \(watch) changes" }
        if let when, !when.isEmpty { return when }
        return "No schedule"
    }

    /// When it next runs, as the list says it. A routine that is not armed
    /// runs at no time, whatever its schedule would give.
    func nextLine(time: (Date) -> String = RoutineStamp.words) -> String {
        guard isArmed else { return "Not armed" }
        guard let date = RoutineStamp.date(next) else {
            return trigger?.on != nil || trigger?.watch != nil ? "Armed" : "Armed — nothing scheduled"
        }
        return "Next \(time(date))"
    }

    /// The routine's own ceiling in a line; nil without one.
    var budgetLine: String? {
        guard let ceiling = budget?.ceilingUSD else { return nil }
        return String(format: "$%.2f per %@", ceiling, budget?.period ?? "day")
    }

    /// When the person hears of its runs; a routine that does not say is told of each.
    var notifyChoice: RoutineNotify { RoutineNotify(rawValue: notify ?? "") ?? .each }

    /// `PUT /v1/routines/{id}` replaces the routine, and a field left out is
    /// not always kept — a check left out is removed. So a change sends the
    /// routine back as the Mac listed it, every field it has, with only the
    /// one field changed; what the listing adds beside the routine stays out.
    static func replacement(listed: [String: Any], setting field: String, to value: Any) -> [String: Any] {
        var body = listed.filter { !(($0.value) is NSNull) && !listingOnly.contains($0.key) }
        body[field] = value
        return body
    }

    static func armingBody(listed: [String: Any], armed: Bool) -> [String: Any] {
        replacement(listed: listed, setting: "armed", to: armed)
    }

    private static let listingOnly: Set<String> = ["when", "next", "lastRun", "followUps"]
}

/// When a routine's runs reach the person.
enum RoutineNotify: String, CaseIterable, Identifiable {
    case each, quiet, digest

    var id: String { rawValue }

    var label: String {
        switch self {
        case .each: "After every run"
        case .quiet: "Only when there is something to report"
        case .digest: "In the daily digest"
        }
    }

    /// What the choice means, under the picker.
    var explanation: String {
        switch self {
        case .each: "You are told as each run finishes."
        case .quiet: "A run that has nothing to report is kept in the list below and announced to nobody."
        case .digest: "Replies are held and delivered together, once a day, at the time set on the Mac."
        }
    }
}

/// Something a routine's agent asked, inside a turn, to be sent later.
struct RoutineFollowUp: Decodable, Identifiable, Hashable {
    var id: String
    var routine: String?
    var note: String?
    var setAt: String?
    var due: String?

    /// When it will be sent, as the list says it.
    func dueLine(time: (Date) -> String = RoutineStamp.words) -> String {
        RoutineStamp.date(due).map { "Due \(time($0))" } ?? "Due when its time comes"
    }
}

/// `POST /v1/routines/{id}/rehearse`: what the routine would do if its
/// trigger fired now, found without sending anything.
struct RoutineRehearsal: Decodable, Hashable {
    var wouldSend: Bool?
    var armed: Bool?
    var agentBusy: Bool?
    var verdict: String?
    var why: String?
    var check: String?
    var checkOutput: String?
    var text: String?

    /// The rehearsal in a sentence: the Mac's own, or one made from what it sent.
    var headline: String {
        if let verdict, !verdict.isEmpty { return verdict }
        return wouldSend == true ? "Would send" : "Would not send"
    }

    /// Reads the Mac's answer; nil when it is not a rehearsal at all.
    static func read(_ reply: [String: Any]) -> RoutineRehearsal? {
        guard reply["wouldSend"] != nil || reply["verdict"] != nil,
              let data = try? JSONSerialization.data(withJSONObject: reply) else { return nil }
        return try? JSONDecoder().decode(RoutineRehearsal.self, from: data)
    }
}

/// `GET /v1/routines/runs`: one firing, as the Mac's ledger keeps it.
struct RoutineRunsReply: Decodable { var runs: [RoutineRun]? }

struct RoutineRun: Decodable, Identifiable, Hashable {
    var id: String
    var routine: String?
    var scheduledFor: String?
    var at: String?
    var outcome: String?
    var reason: String?
    var finishedAt: String?
    var reply: String?
    /// Everything the agent said, when it said more than its first line.
    var fullReply: String?
    /// What became of telling the phone: how many took the push, or why none.
    var told: String?
    var costUSD: Double?
    var hook: String?
    var event: String?
    var watch: String?
    /// What the agent asked to be reminded of, for a run a follow-up it set started.
    var followUp: String?
    /// A turn that said it had nothing to report.
    var quiet: Bool?
    /// A reply kept for the daily digest, and when a digest carried it.
    var held: Bool?
    var digestedAt: String?
    /// How many webhook calls the one turn answered, when more than one.
    var deliveries: Int?

    /// A turn that started and has not been seen to end.
    var isRunning: Bool { outcome == "started" && finishedAt == nil }

    /// The outcome the way a person says it.
    var headline: String {
        switch outcome {
        case "started": isRunning ? "Running" : (quiet == true ? "Ran — nothing to report" : "Ran")
        case "queued": "Queued behind the agent's turn"
        case "skipped": "Skipped"
        case "refused": "Refused"
        case "failed": "Failed"
        case "waiting": "Waiting for its agent"
        default: outcome ?? "Unknown"
        }
    }

    /// What there is to say under the headline: the agent's first line for a
    /// turn that ran, the reason for one that did not.
    var detail: String? {
        guard quiet != true else { return nil }
        let text = outcome == "started" ? reply : reason
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    /// The run for reading on its own screen: everything the agent said, one
    /// paragraph a line, or the reason it said nothing. A reply's lines come
    /// with single breaks, which read as one block; each gets room here.
    var paragraphs: [String] {
        let text = outcome == "started" ? (fullReply ?? reply) : reason
        return (text ?? "").components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Where a reply kept for the digest stands; nil for a run that was not held.
    var digestLine: String? {
        guard held == true else { return nil }
        return digestedAt == nil ? "Waiting for the digest" : "In the digest"
    }

    /// What set it off when that was not its schedule or a person.
    var cause: String? {
        if let hook { return deliveries.map { "\($0) calls of webhook \(hook)" } ?? "webhook \(hook)" }
        if let event { return "event \(event)" }
        if let watch { return "folder \(watch)" }
        if followUp != nil { return "a follow-up its agent set" }
        return nil
    }

    func timeLine(time: (Date) -> String = RoutineStamp.words) -> String {
        let stamp = RoutineStamp.date(at).map(time) ?? ""
        let cost = costUSD.map { String(format: " · $%.2f", $0) } ?? ""
        let cause = cause.map { " · \($0)" } ?? ""
        return stamp + cost + cause
    }
}

/// The Mac's ISO 8601 stamps, read with or without fractional seconds.
enum RoutineStamp {
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        if let date = try? Date(text, strategy: .iso8601) { return date }
        return try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// "Today at 7:00 AM", "Tomorrow at 7:00 AM", "Nov 16, 2026 at 7:00 AM".
    static func words(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// A project's digest as a page: every reply kept for it, in full, split into
/// what the next digest will carry and what one already has.
struct RoutineDigestPage: Equatable {
    struct Entry: Identifiable, Equatable {
        let run: RoutineRun
        /// The routine's name, or its id when the listing no longer has it.
        let routine: String

        var id: String { run.id }
    }

    var waiting: [Entry] = []
    var delivered: [Entry] = []

    var isEmpty: Bool { waiting.isEmpty && delivered.isEmpty }

    /// The held replies among `runs` that belong to `routines`, in the order given.
    init(runs: [RoutineRun] = [], routines: [RoutineInfo] = []) {
        let names = Dictionary(routines.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        for run in runs where run.held == true && !(run.reply ?? "").isEmpty {
            guard let id = run.routine, let name = names[id] else { continue }
            let entry = Entry(run: run, routine: name)
            if run.digestedAt == nil { waiting.append(entry) } else { delivered.append(entry) }
        }
    }
}
