import Foundation

/// When a routine's trigger falls, as arithmetic over a calendar: the latest
/// occurrence at or before a moment, the next one after it, and which
/// occurrences are owed. Pure, so "does a brief missed overnight still run?"
/// is answered without a clock or a timer.
///
/// Times are the Mac's own local time. A week holds every weekday, so every
/// search here looks across eight days, and past a dated change no further
/// than a week for each.
package struct RoutineSchedule: Equatable, Sendable {
    package enum Kind: Equatable, Sendable {
        /// Once a day, at this minute of it.
        case at(minute: Int)
        /// Every `minutes`, from `from` up to and including `until`.
        case every(minutes: Int, from: Int, until: Int)
    }

    package let kind: Kind
    /// `Calendar` weekday numbers, 1 for Sunday; all seven when unrestricted.
    package let weekdays: Set<Int>

    /// What one date does in place of the pattern, by `yyyy-MM-dd`: the
    /// minute it falls at, or nil for a date that has no occurrence.
    package let dates: [String: Int?]
    /// How late an `at` occurrence may still be sent, in minutes; nil for
    /// however late.
    package let within: Int?
    /// The days of the month a monthly pattern falls on, `lastDay` for the
    /// month's last; empty for a pattern by the week.
    package let monthDays: Set<Int>

    /// How `monthDays` holds "the last day of the month".
    package static let lastDay = 0
    /// How a trigger writes it.
    package static let last = "last"

    package init(kind: Kind, weekdays: Set<Int> = Set(1...7), dates: [String: Int?] = [:], within: Int? = nil,
                 monthDays: Set<Int> = []) {
        self.monthDays = monthDays
        self.kind = kind
        self.weekdays = weekdays
        self.dates = dates
        self.within = within
    }

    /// What a date is written as when it has no occurrence.
    package static let off = "off"

    static let dayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
    private static let minutesInDay = 24 * 60
    /// Today and the seven days either side that a weekly pattern can reach,
    /// and a week more for each dated change: every one can take a week's
    /// only occurrence away, and the search has to get past them all. A
    /// monthly pattern is looked for across two months, the longest any day
    /// of the month can stay away: the 31st after January comes in March.
    private var reach: ClosedRange<Int> {
        0...((monthDays.isEmpty ? 7 : Self.twoMonths) + 7 * dates.count)
    }

    private static let twoMonths = 31 + 31

    // MARK: - Reading a trigger

    package static func parse(_ trigger: Routine.Trigger) -> Result<RoutineSchedule, Routine.Refusal> {
        var problems: [String] = []
        let weekdays = self.weekdays(trigger.days, problems: &problems)
        let kind = self.kind(trigger, problems: &problems)
        let dates = self.dates(trigger, problems: &problems)
        if let within = trigger.within, within <= 0 || trigger.at == nil {
            problems.append("\"within\" is a number of minutes above zero, beside \"at\"")
        }
        let monthDays = self.monthDays(trigger, problems: &problems)
        guard problems.isEmpty, let kind else { return .failure(Routine.Refusal(problems: problems)) }
        return .success(RoutineSchedule(kind: kind, weekdays: weekdays, dates: dates, within: trigger.within,
                                        monthDays: monthDays))
    }

    /// The days of the month a trigger names. They stand in place of the
    /// weekdays, beside a time of day.
    private static func monthDays(_ trigger: Routine.Trigger, problems: inout [String]) -> Set<Int> {
        guard let monthly = trigger.monthly else { return [] }
        let days = monthly.compactMap(monthDay)
        if days.count != monthly.count || monthly.isEmpty {
            problems.append("\"monthly\" takes one or more days of the month: 1 to 31, or \"last\"")
        }
        if trigger.at == nil || trigger.days != nil {
            problems.append("\"monthly\" goes beside \"at\", in place of \"days\"")
        }
        return Set(days)
    }

    private static func monthDay(_ text: String) -> Int? {
        if text.lowercased() == last { return lastDay }
        return Int(text).flatMap { (1...31).contains($0) ? $0 : nil }
    }

    /// Days of the month as a person reads them: "the 1st, the 15th and the last day".
    package static func monthDayWords(_ days: [String]) -> String {
        let numbers = days.compactMap(monthDay)
        let named = numbers.filter { $0 != lastDay }.sorted().map { "the \(ordinal($0))" }
            + (numbers.contains(lastDay) ? ["the last day"] : [])
        guard let final = named.last, named.count > 1 else { return named.first ?? "no day" }
        return named.dropLast().joined(separator: ", ") + " and " + final
    }

    private static func ordinal(_ day: Int) -> String {
        let suffixes = [1: "st", 2: "nd", 3: "rd", 21: "st", 22: "nd", 23: "rd", 31: "st"]
        return "\(day)\(suffixes[day] ?? "th")"
    }

    /// The dated changes a trigger carries. A time of day stands for an `at`
    /// routine's one occurrence; a poll has many in a day, so a date can
    /// only take them all away.
    private static func dates(_ trigger: Routine.Trigger, problems: inout [String]) -> [String: Int?] {
        var found: [String: Int?] = [:]
        for (date, value) in trigger.dates ?? [:] {
            let minute = minuteOfDay(value)
            let known = value == off || (minute != nil && trigger.at != nil)
            if isDate(date), known { found[date] = minute } else {
                problems.append("\"dates\" maps a date as yyyy-MM-dd to \"off\", or beside \"at\" to a time as HH:mm")
                break
            }
        }
        return found
    }

    /// Whether `text` is a calendar date written `yyyy-MM-dd`.
    package static func isDate(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let month = Int(parts[1]), let day = Int(parts[2]), Int(parts[0]) != nil else { return false }
        return (1...12).contains(month) && (1...31).contains(day)
    }

    /// The key `dates` knows the day starting at `day` by.
    package static func dateKey(_ day: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func weekdays(_ days: [String]?, problems: inout [String]) -> Set<Int> {
        guard let days else { return Set(1...7) }
        let numbers = days.compactMap { dayNames.firstIndex(of: $0.lowercased()).map { $0 + 1 } }
        if numbers.count != days.count || days.isEmpty {
            problems.append("\"days\" takes one or more of \(dayNames.joined(separator: ", "))")
        }
        return Set(numbers)
    }

    private static func kind(_ trigger: Routine.Trigger, problems: inout [String]) -> Kind? {
        switch (trigger.at, trigger.every) {
        case (let at?, nil):
            guard let minute = minuteOfDay(at) else {
                problems.append("\"at\" is a time of day as HH:mm")
                return nil
            }
            return .at(minute: minute)
        case (nil, let every?):
            return interval(every, trigger, problems: &problems)
        default:
            problems.append("the trigger takes either \"at\" or \"every\"")
            return nil
        }
    }

    private static func interval(_ every: Int, _ trigger: Routine.Trigger, problems: inout [String]) -> Kind? {
        let from = trigger.from.map(minuteOfDay) ?? 0
        let until = trigger.until.map(minuteOfDay) ?? minutesInDay - 1
        guard every > 0 else {
            problems.append("\"every\" is a number of minutes above zero")
            return nil
        }
        guard let from, let until, from <= until else {
            problems.append("\"from\" and \"until\" are times of day as HH:mm, \"from\" the earlier")
            return nil
        }
        return .every(minutes: every, from: from, until: until)
    }

    /// `HH:mm` as minutes past midnight; nil for anything else.
    static func minuteOfDay(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 2,
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    // MARK: - Occurrences

    /// The latest occurrence at or before `moment`; nil for a pattern with none
    /// in the week behind it.
    package func latestOccurrence(atOrBefore moment: Date, calendar: Calendar) -> Date? {
        for back in reach {
            guard let day = day(offset: -back, from: moment, calendar: calendar) else { continue }
            if let found = occurrences(on: day, calendar: calendar).last(where: { $0 <= moment }) { return found }
        }
        return nil
    }

    /// The first occurrence after `moment`.
    package func nextOccurrence(after moment: Date, calendar: Calendar) -> Date? {
        for ahead in reach {
            guard let day = day(offset: ahead, from: moment, calendar: calendar) else { continue }
            if let found = occurrences(on: day, calendar: calendar).first(where: { $0 > moment }) { return found }
        }
        return nil
    }

    /// The occurrence owed at `now`, given the last one already handled — or
    /// nil when nothing is.
    ///
    /// A daily routine missed while the Mac slept is still owed when it wakes:
    /// the brief is late, not gone. A poll is different — once its own interval
    /// has passed the next poll has replaced it, and outside its hours nobody
    /// asked for one — so an interval's occurrence is owed only until the one
    /// after it would have come.
    package func owed(at now: Date, handledThrough: Date, calendar: Calendar) -> Date? {
        guard let latest = latestOccurrence(atOrBefore: now, calendar: calendar), latest > handledThrough else {
            return nil
        }
        if case .every(let minutes, _, _) = kind, now >= latest.addingTimeInterval(Double(minutes) * 60) {
            return nil
        }
        return latest
    }

    /// How many minutes past its limit `occurrence` is at `now`; nil for one
    /// still inside it, and for a schedule with no limit.
    package func minutesTooLate(_ occurrence: Date, at now: Date) -> Int? {
        guard let within else { return nil }
        let late = Int(now.timeIntervalSince(occurrence) / 60)
        return late >= within ? late : nil
    }

    /// The day `offset` days from `moment`, when the pattern or a dated
    /// change puts an occurrence on it.
    private func day(offset: Int, from moment: Date, calendar: Calendar) -> Date? {
        guard let shifted = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: moment)) else {
            return nil
        }
        let dated = dates[Self.dateKey(shifted, calendar: calendar)] != nil
        return dated || fallsByPattern(on: shifted, calendar: calendar) ? shifted : nil
    }

    /// Whether the pattern, dated changes aside, puts an occurrence on `day`.
    private func fallsByPattern(on day: Date, calendar: Calendar) -> Bool {
        guard !monthDays.isEmpty else { return weekdays.contains(calendar.component(.weekday, from: day)) }
        let number = calendar.component(.day, from: day)
        let isLast = calendar.range(of: .day, in: .month, for: day)?.upperBound == number + 1
        return monthDays.contains(number) || (isLast && monthDays.contains(Self.lastDay))
    }

    /// Every occurrence on the day that starts at `day`, earliest first: the
    /// dated change's when the day has one, the pattern's otherwise.
    private func occurrences(on day: Date, calendar: Calendar) -> [Date] {
        let minutes: [Int]
        switch (dates[Self.dateKey(day, calendar: calendar)], kind) {
        case (.some(.none), _): minutes = []
        case (.some(.some(let minute)), _): minutes = [minute]
        case (nil, .at(let minute)): minutes = [minute]
        case (nil, .every(let step, let from, let until)): minutes = Array(stride(from: from, through: until, by: step))
        }
        return minutes.compactMap {
            calendar.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: day)
        }
    }

    // MARK: - In words

    /// The pattern as a person reads it: "Weekdays at 07:00", "Every 30 min,
    /// 08:00–18:00, Mon Wed".
    package var words: String {
        let days = dayWords
        switch kind {
        case .at(let minute):
            return "\(monthWords ?? days ?? "Daily") at \(Self.clock(minute))"
        case .every(let step, let from, let until):
            let whole = from == 0 && until == Self.minutesInDay - 1
            let hours = whole ? nil : "\(Self.clock(from))–\(Self.clock(until))"
            return (["Every \(step) min"] + [hours, days].compactMap { $0 }).joined(separator: ", ")
        }
    }

    /// The dated changes from `day` on, earliest first, as a person reads
    /// them: "Wed 23 Dec at 10:28", "Fri 25 Dec off".
    package func changes(from day: Date, calendar: Calendar) -> [String] {
        let today = Self.dateKey(calendar.startOfDay(for: day), calendar: calendar)
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "EEE d MMM"
        return dates.keys.filter { $0 >= today }.sorted().compactMap { key in
            guard let date = Self.date(key, calendar: calendar), let rule = dates[key] else { return nil }
            return format.string(from: date) + (rule.map { " at \(Self.clock($0))" } ?? " off")
        }
    }

    /// The start of the day `key` names.
    package static func date(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private var monthWords: String? {
        guard !monthDays.isEmpty else { return nil }
        return "Monthly on " + Self.monthDayWords(monthDays.map { $0 == Self.lastDay ? Self.last : String($0) })
    }

    private var dayWords: String? {
        if weekdays.count == 7 { return nil }
        if weekdays == Set(2...6) { return "Weekdays" }
        // Monday first, as a working week is read.
        let order = [2, 3, 4, 5, 6, 7, 1].filter(weekdays.contains)
        return order.map { Self.dayNames[$0 - 1].capitalized }.joined(separator: " ")
    }

    private static func clock(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }
}
