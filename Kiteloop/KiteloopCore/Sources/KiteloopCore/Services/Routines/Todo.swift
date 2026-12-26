import Foundation

/// Something the person has to do themselves — order the paint, review the
/// month's summary — kept by a project so it stays in front of them until it
/// is done. Not a backlog item: no agent runs it. One that repeats comes back
/// each time its pattern falls, written as a routine's schedule is.
package struct Todo: Equatable, Sendable, Identifiable {

    /// How hard an open to-do tries to be seen.
    package enum Nag: String, Sendable, CaseIterable {
        /// On the project's pages only.
        case quiet
        /// Named in the morning's push while it is open. The default.
        case daily
        /// As `daily`, and the push that names it is shown through a Focus.
        /// It does not wait to be acknowledged: the to-do itself is what waits.
        case urgent
    }

    /// When a to-do comes back.
    package enum Repeat: Equatable, Sendable {
        case daily
        /// On these days of the week, as a routine's `days` names them.
        case weekly([String])
        /// On these days of the month: a number, or `last`.
        case monthly([String])

        /// As the file writes it: `daily`, `weekly:mon,thu`, `monthly:1,last`.
        package var text: String {
            switch self {
            case .daily: return "daily"
            case .weekly(let days): return "weekly:" + days.joined(separator: ",")
            case .monthly(let days): return "monthly:" + days.joined(separator: ",")
            }
        }

        package static func parse(_ text: String) -> Repeat? {
            let parts = text.lowercased().split(separator: ":", maxSplits: 1).map(String.init)
            let days = parts.count == 2 ? parts[1].split(separator: ",").map(String.init) : []
            switch (parts.first, days.isEmpty) {
            case ("daily", true): return .daily
            case ("weekly", false): return .weekly(days)
            case ("monthly", false): return .monthly(days)
            default: return nil
            }
        }

        /// The pattern as the one schedule the app has: a routine's, at the
        /// start of the day.
        package var trigger: Routine.Trigger {
            switch self {
            case .daily: return Routine.Trigger(at: "00:00")
            case .weekly(let days): return Routine.Trigger(at: "00:00", days: days)
            case .monthly(let days): return Routine.Trigger(at: "00:00", monthly: days)
            }
        }

        package var words: String {
            switch self {
            case .daily: return "every day"
            case .weekly(let days): return "every " + days.map(\.capitalized).joined(separator: ", ")
            case .monthly(let days): return "monthly on " + RoutineSchedule.monthDayWords(days)
            }
        }
    }

    package var id: String
    package var title: String
    package var note: String
    /// The day it is due, `yyyy-MM-dd`; nil for one with no date.
    package var due: String?
    package var nag: Nag
    package var `repeat`: Repeat?
    /// Who added it: the person, an agent, a script's credential.
    package var addedBy: String?
    /// The day it was added, `yyyy-MM-dd`.
    package var added: String
    /// The day it was last done, `yyyy-MM-dd`; nil for one never done.
    package var done: String?

    package init(id: String, title: String, note: String = "", due: String? = nil, nag: Nag = .daily,
                 repeat: Repeat? = nil, addedBy: String? = nil, added: String, done: String? = nil) {
        self.id = id
        self.title = title
        self.note = note
        self.due = due
        self.nag = nag
        self.repeat = `repeat`
        self.addedBy = addedBy
        self.added = added
        self.done = done
    }

    // MARK: - Where it stands

    /// The day this to-do is waiting since, as of `today`: its due date, or
    /// the latest day its pattern fell that it has not been done on or after.
    /// Nil for one that is done, and for a repeating one not yet come round.
    package func openSince(today: String, calendar: Calendar) -> String? {
        guard let `repeat` else { return done == nil ? (due ?? added) : nil }
        guard case .success(let schedule) = RoutineSchedule.parse(`repeat`.trigger),
              let now = RoutineSchedule.date(today, calendar: calendar),
              let fell = schedule.latestOccurrence(atOrBefore: now, calendar: calendar) else { return nil }
        let key = RoutineSchedule.dateKey(fell, calendar: calendar)
        // One added after its day this round starts with the next.
        guard key >= added, done.map({ $0 < key }) ?? true else { return nil }
        return key
    }

    package func isOpen(today: String, calendar: Calendar) -> Bool { openSince(today: today, calendar: calendar) != nil }

    /// Whether its day has come: an open to-do with no date is due at once.
    package func isDue(today: String, calendar: Calendar) -> Bool {
        guard let since = openSince(today: today, calendar: calendar) else { return false }
        return since <= today
    }

    /// The line under the title: when it is due, and how it repeats.
    package func detail(today: String, calendar: Calendar) -> String {
        var parts: [String] = []
        if let since = openSince(today: today, calendar: calendar), `repeat` != nil || due != nil {
            parts.append(since < today ? "overdue since \(since)" : (since == today ? "due today" : "due \(since)"))
        }
        if let `repeat` { parts.append(`repeat`.words) }
        if !note.isEmpty { parts.append(note) }
        return parts.joined(separator: " · ")
    }

    /// How it repeats, under a name that is not a keyword.
    package var recurrence: Repeat? {
        get { `repeat` }
        set { `repeat` = newValue }
    }

    package func json(today: String, calendar: Calendar) -> [String: Any] {
        var out: [String: Any] = ["id": id, "title": title, "nag": nag.rawValue, "added": added,
                                  "open": isOpen(today: today, calendar: calendar),
                                  "due": isDue(today: today, calendar: calendar)]
        if !note.isEmpty { out["note"] = note }
        if let due { out["dueOn"] = due }
        if let `repeat` { out["repeat"] = `repeat`.text }
        if let addedBy { out["addedBy"] = addedBy }
        if let done { out["doneOn"] = done }
        if let since = openSince(today: today, calendar: calendar) { out["openSince"] = since }
        return out
    }

    // MARK: - The morning's push

    /// What raises the morning's push, as a notice names its source.
    package static let noticeSource = "todo"

    /// The to-dos a project's morning push names: the ones due that are not
    /// quiet, the longest-waiting first.
    package static func toName(in todos: [Todo], today: String, calendar: Calendar) -> [Todo] {
        todos.filter { $0.nag != .quiet && $0.isDue(today: today, calendar: calendar) }
            .sorted { ($0.openSince(today: today, calendar: calendar) ?? "", $0.title)
                < ($1.openSince(today: today, calendar: calendar) ?? "", $1.title) }
    }

    /// One push for a project's due to-dos — shown through a Focus when any
    /// of them is urgent — or nil when there is nothing to name.
    package static func morningNotice(project: String, todos: [Todo], today: String, calendar: Calendar,
                                      at date: Date) -> Notice? {
        let named = toName(in: todos, today: today, calendar: calendar)
        guard !named.isEmpty else { return nil }
        let lines = named.map { todo -> String in
            let detail = todo.detail(today: today, calendar: calendar)
            return "• \(todo.title)" + (detail.isEmpty ? "" : " — \(detail)")
        }
        return Notice(at: date, title: "\(named.count) to do in \(project)", text: lines.joined(separator: "\n"),
                      source: noticeSource, project: project,
                      urgency: named.contains { $0.nag == .urgent } ? .timeSensitive : .normal)
    }

    /// Whether the morning's push is owed at `now`: its time has come round
    /// and no push for this project has gone out since.
    package static func morningOwed(project: String, schedule: RoutineSchedule, notices: [Notice], now: Date,
                                    calendar: Calendar) -> Bool {
        guard let fell = schedule.latestOccurrence(atOrBefore: now, calendar: calendar),
              calendar.isDate(fell, inSameDayAs: now) else { return false }
        return !notices.contains { $0.source == noticeSource && $0.project == project && $0.at >= fell }
    }

    // MARK: - A new one

    /// A to-do from what a caller sent, or what is wrong with it.
    package static func make(from body: [String: Any], taken: Set<String>, addedBy: String?,
                             today: String) -> Result<Todo, Routine.Refusal> {
        var problems: [String] = []
        let title = (body["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { problems.append("\"title\" is what there is to do") }
        if title.contains("\n") || title.contains(" | ") { problems.append("\"title\" is one line, with no \" | \" in it") }
        let due = body["due"] as? String
        if let due, !RoutineSchedule.isDate(due) { problems.append("\"due\" is a date as yyyy-MM-dd") }
        let nag = (body["nag"] as? String).map(Nag.init(rawValue:)) ?? .daily
        if nag == nil { problems.append("\"nag\" is one of \(Nag.allCases.map(\.rawValue).joined(separator: ", "))") }
        let `repeat` = (body["repeat"] as? String).map(Repeat.parse)
        if let `repeat`, `repeat`.map({ RoutineSchedule.parse($0.trigger).isFailure }) ?? true {
            problems.append("\"repeat\" is daily, weekly:mon,thu or monthly:1,last")
        }
        if `repeat` != nil, due != nil { problems.append("a to-do takes \"due\" or \"repeat\", not both") }
        guard problems.isEmpty, let nag else { return .failure(Routine.Refusal(problems: problems)) }
        let note = (body["note"] as? String ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
        return .success(Todo(id: Self.id(forTitle: title, taken: taken), title: title, note: note, due: due, nag: nag,
                             repeat: `repeat`.flatMap { $0 }, addedBy: addedBy, added: today))
    }

    /// An id from a title: its letters and digits, hyphenated, made unique.
    package static func id(forTitle title: String, taken: Set<String>) -> String {
        let words = title.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let base = words.isEmpty ? "todo" : words.joined(separator: "-")
        guard taken.contains(base) else { return base }
        return (2...).lazy.map { "\(base)-\($0)" }.first { !taken.contains($0) } ?? base
    }
}

private extension Result {
    var isFailure: Bool { if case .failure = self { true } else { false } }
}
