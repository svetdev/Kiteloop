import Foundation

/// What a routine has already told the person, for a routine whose every run
/// starts a new chat and so cannot look back at what it said.
///
/// The window is a day, the one the budgets count in: a poll that runs every
/// half hour is shown its morning, and a daily brief — with nothing else in
/// the day behind it — its last run.
package enum RoutineReported {
    static let window: TimeInterval = 24 * 60 * 60

    /// The note that opens a fresh chat: what `runs` — one routine's, oldest
    /// first — said in the day before `now`, or its last run when that was
    /// longer ago. A run that said nothing was worth reporting is left out.
    /// Nil when it has never said anything.
    package static func note(runs: [RoutineRun], now: Date) -> String? {
        let said = runs.filter { $0.outcome == .started && $0.quiet != true && !($0.reply ?? "").isEmpty }
        guard let last = said.last else { return nil }
        let recent = said.filter { when($0) > now.addingTimeInterval(-window) }
        guard recent.count > 1 else { return "Last run (\(stamp(last))): \(last.reply ?? "")" }
        let lines = collapsed(recent).map { entry in
            let times = entry.times > 1 ? ", \(entry.times) times running" : ""
            return "- \(stamp(entry.run))\(times): \(entry.run.reply ?? "")"
        }
        return "What this routine reported in the last day, oldest first. Report only what has changed since:\n"
            + lines.joined(separator: "\n")
    }

    /// Runs that said the same thing one after another, as the latest of them
    /// and how many there were.
    static func collapsed(_ runs: [RoutineRun]) -> [(run: RoutineRun, times: Int)] {
        var out: [(run: RoutineRun, times: Int)] = []
        for run in runs {
            if let last = out.last, last.run.reply == run.reply {
                out[out.count - 1] = (run, last.times + 1)
            } else {
                out.append((run, 1))
            }
        }
        return out
    }

    private static func when(_ run: RoutineRun) -> Date { run.finishedAt ?? run.at }

    private static func stamp(_ run: RoutineRun) -> String {
        ISO8601DateFormatter().string(from: when(run))
    }
}

/// How a routine's agent says a run found nothing worth a person's attention,
/// and how that is read back. Only a routine that asks to be quiet is told of
/// it; for any other, every reply is something to announce.
package enum RoutineQuiet {
    /// What the agent is told, under the prompt.
    package static let instruction = "If nothing here needs the person's attention, answer with exactly this "
        + "one line and nothing else: Nothing to report."

    /// Whether `reply` is the line the instruction asks for: its first line
    /// that is not blank, whatever its case, emphasis or closing mark.
    package static func says(_ reply: String) -> Bool {
        let first = reply.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let bare = first.trimmingCharacters(in: CharacterSet(charactersIn: " .!*_`\"'"))
        return bare.caseInsensitiveCompare("nothing to report") == .orderedSame
    }
}

/// The replies kept for the digest: what routines that asked for one said,
/// handed over together at one time of day in place of a notice each.
///
/// Nothing is kept beside the ledger. A run held for the digest says so, and
/// says when a digest carried it; what is due is whatever was held before the
/// digest's time last came round. A Mac asleep at that time delivers late.
package enum RoutineDigest {
    /// When the digest is delivered if nobody chose a time.
    package static let defaultTime = "08:00"

    /// The daily schedule for `time`, `HH:mm`; the default's for a time that
    /// does not parse.
    package static func schedule(at time: String?) -> RoutineSchedule {
        let parsed = time.flatMap { try? RoutineSchedule.parse(Routine.Trigger(at: $0)).get() }
        return parsed ?? RoutineSchedule(kind: .at(minute: 8 * 60))
    }

    /// The runs held and not yet delivered, oldest first.
    package static func pending(_ runs: [RoutineRun]) -> [RoutineRun] {
        runs.filter { $0.held == true && $0.digestedAt == nil && $0.finishedAt != nil }
    }

    /// What a digest at `now` carries: everything pending, once the digest's
    /// time has come round since the oldest of it was held. Empty before.
    package static func due(_ runs: [RoutineRun], schedule: RoutineSchedule, now: Date,
                            calendar: Calendar) -> [RoutineRun] {
        let pending = pending(runs)
        guard let oldest = pending.compactMap(\.finishedAt).min(),
              let latest = schedule.latestOccurrence(atOrBefore: now, calendar: calendar),
              latest >= oldest else { return [] }
        return pending
    }

    /// The digest as a notice: how many reports, and each under its routine's
    /// name as `name` gives it.
    package static func message(for runs: [RoutineRun], name: (String) -> String) -> (title: String, body: String) {
        let title = runs.count == 1 ? "Routines: 1 report" : "Routines: \(runs.count) reports"
        let lines = runs.map { "\(name($0.routine)): \($0.reply ?? "")" }
        return (title, lines.joined(separator: "\n"))
    }
}
