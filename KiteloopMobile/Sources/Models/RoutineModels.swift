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

    /// `PUT /v1/routines/{id}` replaces the routine, and a field left out is
    /// not always kept — a check left out is removed. So arming sends the
    /// routine back as the Mac listed it, every field it has, with only
    /// `armed` changed; what the listing adds beside the routine stays out.
    static func armingBody(listed: [String: Any], armed: Bool) -> [String: Any] {
        var body = listed.filter { !(($0.value) is NSNull) && !listingOnly.contains($0.key) }
        body["armed"] = armed
        return body
    }

    private static let listingOnly: Set<String> = ["when", "next", "lastRun", "followUps"]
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
    var costUSD: Double?
    var hook: String?
    var event: String?
    var watch: String?
    /// What the agent asked to be reminded of, for a run a follow-up it set started.
    var followUp: String?

    /// A turn that started and has not been seen to end.
    var isRunning: Bool { outcome == "started" && finishedAt == nil }

    /// The outcome the way a person says it.
    var headline: String {
        switch outcome {
        case "started": isRunning ? "Running" : "Ran"
        case "queued": "Queued behind the agent's turn"
        case "skipped": "Skipped"
        case "refused": "Refused"
        case "waiting": "Waiting for its agent"
        default: outcome ?? "Unknown"
        }
    }

    /// What there is to say under the headline: the agent's first line for a
    /// turn that ran, the reason for one that did not.
    var detail: String? {
        let text = outcome == "started" ? reply : reason
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    /// What set it off when that was not its schedule or a person.
    var cause: String? {
        if let hook { return "webhook \(hook)" }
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
