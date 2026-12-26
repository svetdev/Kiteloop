import CryptoKit
import Foundation

/// One thing the person was told, wherever they were: a routine's firing, or
/// what a script said through `POST /v1/notify`. Kept, so a push that was
/// missed can still be found, and so an alarm can be sent again until someone
/// says they have seen it.
package struct Notice: Codable, Equatable, Sendable, Identifiable {
    /// How hard a notice tries to be seen.
    package enum Urgency: String, Codable, Sendable, CaseIterable {
        /// An ordinary notification: a Focus or silent mode holds it back.
        case normal
        /// Shown through a Focus, as the system's time-sensitive level.
        case timeSensitive = "time-sensitive"
        /// Time-sensitive, waits to be acknowledged, and is sent again while
        /// it waits when it says how often (`Remind`).
        case alarm

        /// Whether the system is asked to show it through a Focus.
        package var breaksThrough: Bool { self != .normal }
    }

    /// How an alarm nobody acknowledged is sent again: every so many minutes,
    /// so many times, then no more.
    package struct Remind: Codable, Equatable, Sendable {
        package var every: Int
        package var times: Int

        package init(every: Int, times: Int) {
            self.every = every
            self.times = times
        }

        package var json: [String: Any] { ["every": every, "times": times] }

        package var problems: [String] {
            var found: [String] = []
            if every < 1 { found.append("\"remind.every\" is a number of minutes, 1 or more") }
            if times < 1 { found.append("\"remind.times\" is how many reminders, 1 or more") }
            return found
        }

        /// The `remind` a request body gives, or nil for none.
        package static func parse(_ value: Any?) -> Remind? {
            guard let object = value as? [String: Any] else { return nil }
            return Remind(every: object["every"] as? Int ?? 0, times: object["times"] as? Int ?? 0)
        }
    }

    package var id: String
    package var at: Date
    package var title: String
    /// Everything it says; a notification shows the first line.
    package var text: String
    /// Who raised it: `routine`, or the name the caller of `/v1/notify` gave.
    package var source: String
    package var project: String?
    package var agent: String?
    /// For a routine's firing: the routine and the run it is about.
    package var routine: String?
    package var run: String?
    /// A link worth opening from the notice.
    package var url: String?
    package var urgency: Urgency
    package var remind: Remind?
    /// What became of the last push: how many phones took it, or why none did.
    package var told: String?
    /// How many times it has been pushed, the first included.
    package var sent: Int
    package var lastSentAt: Date?
    package var acknowledgedAt: Date?
    /// When the person first opened it, on any device. Nil for one nobody
    /// has opened — and for every notice kept before this was.
    package var openedAt: Date?

    package init(id: String = UUID().uuidString, at: Date, title: String, text: String, source: String,
                 project: String? = nil, agent: String? = nil, routine: String? = nil, run: String? = nil,
                 url: String? = nil, urgency: Urgency = .normal, remind: Remind? = nil) {
        self.id = id
        self.at = at
        self.title = title
        self.text = text
        self.source = source
        self.project = project
        self.agent = agent
        self.routine = routine
        self.run = run
        self.url = url
        self.urgency = urgency
        self.remind = remind
        self.sent = 0
    }

    /// Whether it waits for someone to say they have seen it.
    package var awaitsAcknowledgement: Bool { urgency == .alarm && acknowledgedAt == nil }

    /// When it is next sent again: an alarm nobody acknowledged, with
    /// reminders left. Nil when it is not.
    package var reminderDue: Date? {
        guard awaitsAcknowledgement, let remind, let lastSentAt, sent >= 1, sent - 1 < remind.times else { return nil }
        return lastSentAt.addingTimeInterval(TimeInterval(remind.every) * 60)
    }

    /// The alert's title on a push after the first.
    package var pushTitle: String {
        sent >= 1 ? "\(title) — reminder \(sent)" : title
    }

    /// The alert's body: the first line, as long as a lock screen shows.
    package var body: String {
        let first = text.split(separator: "\n").first.map(String.init) ?? ""
        return String(first.prefix(Self.bodyLength))
    }

    /// What a notification shows of a line before it is cut.
    package static let bodyLength = 180

    /// What rides beside the alert, for the phone to open the right screen
    /// and to acknowledge by.
    package var info: [String: String] {
        var out = ["notice": id, "urgency": urgency.rawValue, "kind": routine == nil ? "notice" : "routine"]
        for (key, value) in [("project", project), ("agent", agent), ("routine", routine), ("run", run), ("url", url)] {
            if let value { out[key] = value }
        }
        return out
    }

    /// The notice as the API returns it.
    package var json: [String: Any] {
        var out: [String: Any] = ["id": id, "at": Self.stamp(at), "title": title, "text": text, "source": source,
                                  "urgency": urgency.rawValue, "sent": sent,
                                  "awaitsAcknowledgement": awaitsAcknowledgement]
        for (key, value) in [("project", project), ("agent", agent), ("routine", routine), ("run", run),
                             ("url", url), ("told", told)] {
            if let value { out[key] = value }
        }
        if let remind { out["remind"] = remind.json }
        if let acknowledgedAt { out["acknowledgedAt"] = Self.stamp(acknowledgedAt) }
        if let openedAt { out["openedAt"] = Self.stamp(openedAt) }
        if let reminderDue { out["nextReminder"] = Self.stamp(reminderDue) }
        return out
    }

    private static func stamp(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    /// Why a notice a caller describes is not taken; empty when it is.
    package var problems: [String] {
        var found: [String] = []
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { found.append("\"title\" is required") }
        if let remind {
            found += remind.problems
            if urgency != .alarm { found.append("\"remind\" goes with \"urgency\": \"alarm\"") }
        }
        return found
    }

    /// A stable name for a text, to tell whether the next one is the same.
    package static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
