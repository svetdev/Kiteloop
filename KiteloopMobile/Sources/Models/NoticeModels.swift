import Foundation

/// `GET /v1/notices`: what the Mac told the person — a routine's firing, or
/// what a script said through `/v1/notify` — newest first, and how many
/// alarms nobody has acknowledged.
struct NoticesReply: Decodable {
    var notices: [NoticeInfo]?
    var waiting: Int?
    /// How many notices nobody has opened; absent from a Mac that does not keep it.
    var unread: Int?
}

struct NoticeInfo: Decodable, Identifiable, Hashable {
    var id: String
    var at: String?
    var title: String?
    var text: String?
    var source: String?
    var project: String?
    var agent: String?
    var routine: String?
    var run: String?
    var url: String?
    var urgency: String?
    var told: String?
    var sent: Int?
    var awaitsAcknowledgement: Bool?
    var acknowledgedAt: String?
    var nextReminder: String?
    /// When it was first opened on a device; nil for one nobody has opened.
    var openedAt: String?

    var isUnread: Bool { openedAt == nil }
    var isWaiting: Bool { awaitsAcknowledgement == true }
    var isAlarm: Bool { urgency == "alarm" }

    /// The first line of what it says, for a row.
    var firstLine: String {
        (text ?? "").split(separator: "\n").first.map(String.init) ?? ""
    }

    /// A link worth opening, when it carries one a phone can open.
    var link: URL? {
        guard let url, let parsed = URL(string: url), ["http", "https"].contains(parsed.scheme ?? "") else { return nil }
        return parsed
    }

    /// Who said it and when, under the row.
    func byline(time: (Date) -> String = RoutineStamp.words) -> String {
        let who = routine != nil ? "Routine" : (source ?? "Notice")
        guard let date = RoutineStamp.date(at) else { return who }
        return "\(who) · \(time(date))"
    }

    /// Where an alarm stands, in words; nil for a notice that is no alarm.
    func alarmLine(time: (Date) -> String = RoutineStamp.words) -> String? {
        guard isAlarm else { return nil }
        if let seen = RoutineStamp.date(acknowledgedAt) { return "Acknowledged \(time(seen))" }
        if let next = RoutineStamp.date(nextReminder) { return "Not acknowledged — sent again \(time(next))" }
        return "Not acknowledged"
    }
}

/// A routine as a person fills it in on the phone: its name, agent, prompt, a
/// daily time and days, its check and what the check sends, when to be told
/// and how urgently. Everything else a routine has — a budget, an interval,
/// a folder — is edited on the Mac and sent back here as it was.
struct RoutineEdit: Equatable {
    static let dayNames = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    var name = ""
    var agent = ""
    var prompt = ""
    /// The daily time, in minutes past midnight.
    var atMinute = 9 * 60
    var days = Set(RoutineEdit.dayNames)
    var notify = RoutineNotify.each
    var urgency = "normal"
    var reminds = false
    var remindEvery = 5
    var remindTimes = 3
    var armed = true
    /// The command run before the prompt is sent; printing nothing means
    /// nothing is sent. Empty for a routine with no check.
    var precheck = ""
    /// Whether what the check prints is the message itself, with no agent turn.
    var sendsCheck = false
    /// Minutes of quiet after it says something; 0 for none.
    var quietFor = 0
    /// Whether each firing starts a new conversation rather than continuing the agent's.
    var fresh = false
    /// False for a routine whose trigger is not a time on days of the week —
    /// an event, a folder, every so many minutes, days of the month: the
    /// phone shows it and leaves it alone.
    var editsSchedule = true

    init(agent: String = "") { self.agent = agent }

    /// The form that edits a routine the Mac lists.
    init(listed: [String: Any]) {
        name = listed["name"] as? String ?? listed["id"] as? String ?? ""
        agent = listed["agent"] as? String ?? ""
        prompt = listed["prompt"] as? String ?? ""
        armed = listed["armed"] as? Bool ?? false
        notify = RoutineNotify(rawValue: listed["notify"] as? String ?? "") ?? .each
        urgency = listed["urgency"] as? String ?? "normal"
        precheck = listed["precheck"] as? String ?? ""
        sendsCheck = listed["send"] as? String == "check"
        quietFor = listed["quietFor"] as? Int ?? 0
        fresh = listed["conversation"] as? String == "fresh"
        if let remind = listed["remind"] as? [String: Any] {
            reminds = true
            remindEvery = remind["every"] as? Int ?? remindEvery
            remindTimes = remind["times"] as? Int ?? remindTimes
        }
        let trigger = listed["trigger"] as? [String: Any] ?? [:]
        // A monthly time is not a time on days of the week: shown, left alone.
        if trigger["monthly"] == nil, let at = (trigger["at"] as? String).flatMap(Self.minute) {
            atMinute = at
            if let named = trigger["days"] as? [String] { days = Set(named.map { $0.lowercased() }) }
        } else {
            editsSchedule = false
        }
    }

    /// `HH:mm` as minutes past midnight.
    static func minute(_ clock: String) -> Int? {
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return nil }
        return parts[0] * 60 + parts[1]
    }

    static func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }

    /// What stops it being saved, a sentence each.
    var problems: [String] {
        var found: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { found.append("Give the routine a name.") }
        if agent.isEmpty { found.append("Choose the agent the prompt goes to.") }
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { found.append("Write the prompt to send.") }
        if editsSchedule, days.isEmpty { found.append("Choose at least one day.") }
        if sendsCheck, check.isEmpty { found.append("Sending what the check prints needs a check command.") }
        if urgency == "alarm", reminds, remindEvery < 1 || remindTimes < 1 {
            found.append("Reminders need a number of minutes and a number of times, 1 or more.")
        }
        return found
    }

    /// The check and what goes with it. No check is the key left out; the Mac
    /// keeps `send` and `conversation` when they are, so both are said.
    private func writeCheck(into body: inout [String: Any]) {
        body["precheck"] = check.isEmpty ? nil : check
        // The Mac refuses "only what changed" with no check to compare.
        if check.isEmpty, body["whenChanged"] as? Bool == true { body["whenChanged"] = false }
        body["send"] = sendsCheck && !check.isEmpty ? "check" : "agent"
        body["quietFor"] = quietFor > 0 ? quietFor : NSNull()
        body["conversation"] = fresh ? "fresh" : "continues"
    }

    /// The check command, trimmed.
    var check: String { precheck.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// An id for a routine called `name` that none of `taken` has.
    static func id(forName name: String, taken: Set<String>) -> String {
        let words = name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : " " }
            .split(separator: " ").map { String($0) }
        let base = words.isEmpty ? "routine" : words.joined(separator: "-")
        guard taken.contains(base) else { return base }
        var number = 2
        while taken.contains("\(base)-\(number)") { number += 1 }
        return "\(base)-\(number)"
    }

    /// The body of `PUT /v1/routines/{id}`: the routine as the Mac listed it,
    /// with what this form holds written over it. A new routine has no
    /// listing and takes `project`.
    func body(listed: [String: Any]?, project: String) -> [String: Any] {
        var body = listed.map { RoutineInfo.replacement(listed: $0, setting: "armed", to: armed) }
            ?? ["project": project, "armed": armed]
        body["name"] = name.trimmingCharacters(in: .whitespacesAndNewlines)
        body["agent"] = agent
        body["prompt"] = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        body["notify"] = notify.rawValue
        body["urgency"] = urgency
        body["remind"] = urgency == "alarm" && reminds ? ["every": remindEvery, "times": remindTimes] : NSNull()
        writeCheck(into: &body)
        if editsSchedule {
            var trigger = body["trigger"] as? [String: Any] ?? [:]
            trigger["at"] = Self.clock(atMinute)
            trigger["days"] = days.count == Self.dayNames.count ? nil : Self.dayNames.filter(days.contains)
            body["trigger"] = trigger
        }
        return body
    }
}
