import Foundation
import KiteloopFoundation
import KiteloopMetrics
import KiteloopSettings

/// The routines and the ledger of their runs, as two files under
/// `~/.kiteloop`: `routines.json`, which a person or the control API writes,
/// and `routine-runs.jsonl`, which only a firing appends to. Both are readable
/// by this user alone — a prompt names what it is about.
///
/// A run is two lines when its turn started: the start, then the same run
/// again with how it ended. Read back, the later line for an id stands — so a
/// start with no finish beside it is a turn the app did not see end.
package struct RoutineStore: Sendable {
    package let directory: URL

    package init(directory: URL = KiteloopHome.url.appending(path: ".kiteloop")) {
        self.directory = directory
    }

    package static let storeName = "Routines"

    /// How much of the ledger is read back: of each routine's runs, the
    /// count and the age `RunRecordStore` keeps of run history, for its
    /// reason — a busy routine meets the count first, an idle one the age.
    static let retentionLimit = 500
    static let retentionAge: TimeInterval = 30 * 24 * 60 * 60

    var routinesURL: URL { directory.appending(path: "routines.json") }
    var runsURL: URL { directory.appending(path: "routine-runs.jsonl") }

    private struct File: Codable {
        var routines: [Routine]
    }

    // MARK: - Routines

    /// The routines on file, in the order written. A file that will not decode
    /// is moved aside and reported, as every small store's is.
    package func routines() -> [Routine] {
        QuarantiningJSONFile.load(File.self, from: routinesURL, store: Self.storeName,
                                  decoder: Self.decoder)?.routines ?? []
    }

    /// When the routines file was last written, by anyone; nil with no file.
    package func routinesModified() -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: routinesURL.path(percentEncoded: false))
        return attributes?[.modificationDate] as? Date
    }

    package func save(_ routines: [Routine]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try AtomicFileWriter.write(Self.encoder.encode(File(routines: routines)), to: routinesURL, mode: 0o600)
    }

    // MARK: - The ledger

    package func append(_ run: RoutineRun) {
        guard var line = try? Self.lineEncoder.encode(run) else { return }
        line.append(0x0A)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = runsURL
        // The append waits for the drive, and the runner calls from the main
        // thread, a line for every look: it goes to the one queue that writes
        // the ledger, in order, and a read waits for that queue first.
        Self.writes.async {
            let path = url.path(percentEncoded: false)
            if !FileManager.default.fileExists(atPath: path) {
                FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            try? AtomicFileWriter.append(line, to: url)
        }
    }

    private static let writes = DispatchQueue(label: "ai.kasatkin.kiteloop.routine-runs")

    /// Returns once every line handed to `append` so far is on the drive.
    package static func flush() { writes.sync {} }

    /// Every run on file, oldest first, each as its last line left it, within
    /// the two bounds the run history keeps: a count and an age.
    package func runs(now: Date = Date()) -> [RoutineRun] {
        Self.flush()
        let lines = AtomicFileWriter.loadLines(from: runsURL, as: RoutineRun.self)
        return Self.fold(lines, now: now)
    }

    static func fold(_ lines: [RoutineRun], now: Date) -> [RoutineRun] {
        var order: [String] = []
        var latest: [String: RoutineRun] = [:]
        for line in lines {
            if latest[line.id] == nil { order.append(line.id) }
            latest[line.id] = line
        }
        let oldest = now.addingTimeInterval(-retentionAge)
        // The count is each routine's own. One count over them all let a
        // check that runs every few minutes push a weekly routine's last run
        // out in a day, and a routine with no run on record owes its last
        // occurrence again at the next launch. For the same reason a
        // routine's newest run is read back whatever its age: a monthly one
        // is older than the age bound by the time it next falls.
        var kept: [String: Int] = [:]
        let newestFirst = order.reversed().compactMap { latest[$0] }.filter { run in
            guard kept[run.routine] == nil || run.at >= oldest else { return false }
            kept[run.routine, default: 0] += 1
            return kept[run.routine, default: 0] <= retentionLimit
        }
        return newestFirst.reversed()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let lineEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

// MARK: - Reading a routine from a request

extension Routine {
    /// The routine a request body describes, or what is wrong with it. `id`
    /// comes from the path; `existing` is the routine being replaced, whose
    /// name, `armed`, `conversation` and `budget` stand when the body does
    /// not say.
    package static func parse(_ json: [String: Any], id: String, existing: Routine?) -> Result<Routine, Refusal> {
        let trigger = json["trigger"] as? [String: Any] ?? [:]
        let conversation = parseConversation(json["conversation"], existing: existing)
        let budget = parseBudget(json["budget"], existing: existing)
        let notify = parseNotify(json["notify"], existing: existing)
        let urgency = parseUrgency(json["urgency"], existing: existing)
        let send = parseSend(json["send"], existing: existing)
        let quietFor = parseQuietFor(json, existing: existing)
        let routine = Routine(
            id: id,
            name: json["name"] as? String ?? existing?.name ?? id,
            project: json["project"] as? String ?? "",
            agent: json["agent"] as? String ?? "",
            prompt: json["prompt"] as? String ?? "",
            trigger: Trigger(at: trigger["at"] as? String, every: trigger["every"] as? Int,
                             from: trigger["from"] as? String, until: trigger["until"] as? String,
                             days: trigger["days"] as? [String], on: trigger["on"] as? String,
                             watch: trigger["watch"] as? String, within: trigger["within"] as? Int,
                             dates: trigger["dates"] as? [String: String],
                             monthly: (trigger["monthly"] as? [Any])?.map { "\($0)" }),
            precheck: (json["precheck"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            armed: json["armed"] as? Bool ?? existing?.armed ?? false,
            armedAt: existing?.armedAt,
            conversation: conversation.value,
            budget: budget.value,
            notify: notify.value,
            urgency: urgency.value,
            remind: json.keys.contains("remind") ? Notice.Remind.parse(json["remind"]) : existing?.remind,
            whenChanged: json["whenChanged"] as? Bool ?? existing?.whenChanged,
            send: send.value,
            quietFor: quietFor.value
        )
        let problems = routine.problems + conversation.problems + budget.problems + notify.problems + urgency.problems
            + send.problems + quietFor.problems
        return problems.isEmpty ? .success(routine) : .failure(Refusal(problems: problems))
    }

    /// The `conversation` a body gives: absent keeps `existing`'s, and a
    /// value that is neither choice is a problem.
    private static func parseConversation(_ value: Any?, existing: Routine?) -> (value: Conversation?, problems: [String]) {
        guard let value else { return (existing?.conversation, []) }
        if let text = value as? String, let conversation = Conversation(rawValue: text) { return (conversation, []) }
        return (existing?.conversation, ["\"conversation\" is \"continues\" or \"fresh\""])
    }

    /// The `notify` a body gives: absent keeps `existing`'s, and a value that
    /// is none of the choices is a problem.
    private static func parseNotify(_ value: Any?, existing: Routine?) -> (value: Notify?, problems: [String]) {
        guard let value else { return (existing?.notify, []) }
        if let text = value as? String, let notify = Notify(rawValue: text) { return (notify, []) }
        return (existing?.notify, ["\"notify\" is \"each\", \"quiet\" or \"digest\""])
    }

    /// The `urgency` a body gives: absent keeps `existing`'s, and a value that
    /// is none of the levels is a problem.
    private static func parseUrgency(_ value: Any?, existing: Routine?) -> (value: Notice.Urgency?, problems: [String]) {
        guard let value else { return (existing?.urgency, []) }
        if let level = (value as? String).flatMap(Notice.Urgency.init(rawValue:)) { return (level, []) }
        return (nil, ["\"urgency\" is one of " + Notice.Urgency.allCases.map(\.rawValue).joined(separator: ", ")])
    }

    /// The `send` a body gives: absent keeps `existing`'s, and a value that
    /// is neither choice is a problem.
    private static func parseSend(_ value: Any?, existing: Routine?) -> (value: Send?, problems: [String]) {
        guard let value else { return (existing?.send, []) }
        if let send = (value as? String).flatMap(Send.init(rawValue:)) { return (send, []) }
        return (existing?.send, ["\"send\" is \"agent\" or \"check\""])
    }

    /// The `quietFor` a body gives: absent keeps `existing`'s, `null` clears
    /// it, and anything but a number of minutes is a problem.
    private static func parseQuietFor(_ json: [String: Any], existing: Routine?) -> (value: Int?, problems: [String]) {
        guard let value = json["quietFor"] else { return (existing?.quietFor, []) }
        if value is NSNull { return (nil, []) }
        if let minutes = value as? Int, !(value is Bool) { return (minutes, []) }
        return (existing?.quietFor, [quietForProblem])
    }

    static let quietForProblem = "\"quietFor\" is a number of minutes, 1 or more"

    /// Why a firing at `now` says nothing: the routine said something less
    /// than its `quietFor` minutes ago, as `runs` — its own, oldest first —
    /// have it. Nil with no such stretch, or outside it.
    package func stillQuiet(at now: Date, runs: [RoutineRun]) -> String? {
        guard let quietFor, let last = runs.last(where: { $0.routine == id && $0.spoke }) else { return nil }
        let minutes = Int(now.timeIntervalSince(last.at) / 60)
        guard minutes < quietFor else { return nil }
        return "it said something \(minutes) min ago, inside its quiet \(quietFor) min"
    }

    /// The `budget` a body gives: absent keeps `existing`'s, `null` clears it,
    /// and an object is the new one (`SpendBudget.edit`).
    private static func parseBudget(_ value: Any?, existing: Routine?) -> (value: SpendBudget?, problems: [String]) {
        let read = SpendBudget.edit(value, on: .routine)
        return (read.edit.applied(to: existing?.budget), read.problems)
    }

    /// Why this routine's own budget refuses an autonomous firing, given what
    /// the routine has spent in the budget's current window; nil while it is
    /// under its ceiling, and for a routine with no budget. The decision is
    /// `OwnedSpendBudget`'s, the one an agent's and a project's budget share.
    package func budgetRefusal(spentUSD: Double) -> String? {
        ownedBudget?.refusal(spentUSD: spentUSD)
    }

    /// This routine's budget with the routine as its owner; nil without one.
    package var ownedBudget: OwnedSpendBudget? {
        budget.map { OwnedSpendBudget(owner: .routine(id), budget: $0) }
    }

    /// Everything that stops this routine from being kept, in the words the
    /// API answers with. Empty for one that can run.
    package var problems: [String] {
        var found: [String] = []
        if !Self.isValidID(id) { found.append("the id takes lowercase letters, digits and hyphens") }
        for (field, value) in [("project", project), ("agent", agent), ("prompt", prompt)]
        where value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            found.append("\"\(field)\" is required")
        }
        return found + triggerProblems + noticeProblems
    }

    /// What is wrong with how it tells the person: reminders on a routine
    /// that is no alarm, or a comparison with nothing to compare.
    private var noticeProblems: [String] {
        var found = remind?.problems ?? []
        if remind != nil, urgency != .alarm { found.append("\"remind\" goes with \"urgency\": \"alarm\"") }
        if whenChanged == true, precheck == nil { found.append("\"whenChanged\" compares what \"precheck\" prints, and there is none") }
        if sendsCheck, precheck == nil { found.append("\"send\": \"check\" sends what \"precheck\" prints, and there is none") }
        if let quietFor, quietFor < 1 { found.append(Self.quietForProblem) }
        return found
    }

    /// What is wrong with the trigger alone: the part of `problems` the
    /// Routines page's editor shows beside its trigger fields.
    package var triggerProblems: [String] {
        if let watch = trigger.watch { return WatchedFolder.problems(watch, beside: trigger) }
        if trigger.on != nil { return eventProblems }
        if case .failure(let refusal) = RoutineSchedule.parse(trigger) { return refusal.problems }
        return []
    }

    /// What is wrong with a trigger that names an event: a kind the feed does
    /// not publish, or a schedule beside it.
    private var eventProblems: [String] {
        var found: [String] = []
        if let on = trigger.on, NotificationItem.NotificationType(rawValue: on) == nil {
            let kinds = NotificationItem.NotificationType.allCases.map(\.rawValue)
            found.append("\"on\" is one of \(kinds.joined(separator: ", "))")
        }
        if trigger.at != nil || trigger.every != nil {
            found.append("\"on\" takes neither \"at\" nor \"every\": a routine fires on an event or on a schedule")
        }
        return found
    }

    /// The parsed trigger; nil for a routine whose trigger does not parse,
    /// which `problems` would have named, and for one fired by an event or
    /// by a watched folder.
    package var schedule: RoutineSchedule? {
        guard trigger.on == nil, trigger.watch == nil else { return nil }
        return try? RoutineSchedule.parse(trigger).get()
    }

    /// Whether `event` fires this routine: it is armed, the event is of the
    /// kind its trigger names, in its project, and no older than its arming.
    /// The feed names a project by its folder; a routine names it as the
    /// control API does — the folder, or the folder's last component.
    package func matches(_ event: AppEventFeed.Event) -> Bool {
        guard armed, let on = trigger.on, on == event.kind, let folder = event.project else { return false }
        if let armedAt, event.time < armedAt { return false }
        let path = KiteloopProject.canonicalPath(folder)
        return KiteloopProject.canonicalPath(project) == path || URL(fileURLWithPath: path).lastPathComponent == project
    }

    /// The occurrence this routine owes at `now`, given the runs on record.
    /// Nothing before it was armed is owed, and neither is anything while it
    /// is not armed.
    package func owed(at now: Date, lastHandled: Date?, calendar: Calendar) -> Date? {
        guard armed, let schedule else { return nil }
        let through = max(armedAt ?? now, lastHandled ?? .distantPast)
        return schedule.owed(at: now, handledThrough: through, calendar: calendar)
    }
}
