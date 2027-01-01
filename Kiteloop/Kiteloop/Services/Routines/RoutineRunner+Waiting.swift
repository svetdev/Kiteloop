import Foundation
import KiteloopCore

/// What the routine runner keeps for what waits, on disk and in hand.
struct RoutineKept {
    /// The webhook deliveries waiting for a turn.
    let inbox: RoutineInbox
    let followUpStore: RoutineFollowUpStore
    /// The follow-ups agents have set and that have not been sent yet.
    var followUps: [RoutineFollowUp] = []
    /// The routines whose webhook deliveries a turn is answering now.
    var hookTurns: Set<String> = []
    /// What is already on record as waiting on an agent out of reach: the
    /// routines with deliveries, and the follow-ups.
    var waitingOn: Set<String> = []
    var digestTime: RoutineDigestTime?
    var deliverDigest: RoutineDigestDelivery?
    var tell: RoutineTelling?
    var morning: RoutineMorning?
    var checkRan: ((URL) -> Void)?

    /// Kept beside the routines, in `directory`.
    init(directory: URL) {
        inbox = RoutineInbox(url: directory.appending(path: "routine-inbox.json"))
        followUpStore = RoutineFollowUpStore(url: directory.appending(path: "routine-follow-ups.json"))
    }
}

/// The time of day the digest is delivered, `HH:mm`; nil, or a time that does
/// not parse, is `RoutineDigest.defaultTime`.
typealias RoutineDigestTime = @MainActor () -> String?
/// Tells the person of a firing, wherever they are, and answers what became
/// of telling them; nil when nobody could be told.
typealias RoutineTelling = @MainActor (RoutineNotice) async -> String?

/// What else the digest's time of day sets going — the morning's push of
/// to-dos — handed the moment and the digest's schedule on every look.
typealias RoutineMorning = @MainActor (Date, RoutineSchedule) -> Void

/// Who hears the routines whenever they are read or saved.
typealias RoutinesHeard = @MainActor ([Routine]) -> Void
/// Hands the person the digest: a title and a line per report.
typealias RoutineDigestDelivery = @MainActor (_ title: String, _ body: String) -> Void

/// What a routine has waiting beside its schedule: the webhook deliveries
/// kept for its next turn, the follow-ups its agent set, the replies held
/// for the digest — and a rehearsal, which sends nothing at all.
extension RoutineRunner {

    var inbox: RoutineInbox { kept.inbox }
    var followUps: [RoutineFollowUp] { kept.followUps }

    var digestTime: RoutineDigestTime? {
        get { kept.digestTime }
        set { kept.digestTime = newValue }
    }

    var deliverDigest: RoutineDigestDelivery? {
        get { kept.deliverDigest }
        set { kept.deliverDigest = newValue }
    }

    var tell: RoutineTelling? {
        get { kept.tell }
        set { kept.tell = newValue }
    }

    /// Called with the project's folder when a routine's check has run there:
    /// a check is how a script writes one of the project's numbers down.
    var checkRan: ((URL) -> Void)? {
        get { kept.checkRan }
        set { kept.checkRan = newValue }
    }

    var morning: RoutineMorning? {
        get { kept.morning }
        set { kept.morning = newValue }
    }

    /// Replaces the follow-ups not yet sent, on file as in memory.
    func keep(_ next: [RoutineFollowUp]) {
        kept.followUps = next
        kept.followUpStore.save(next)
    }

    // MARK: - A look

    /// What a look takes beside the schedules' occurrences: deliveries whose
    /// agent can now be reached, follow-ups that fell due, and the digest
    /// when its time has come round. Returns the firings it began.
    func takeWhatWaits(now: Date) -> [Task<Void, Never>] {
        let fired = inbox.routinesWaiting.compactMap { drainInbox(for: $0) }
            + followUps.filter { $0.due <= now }.sorted { $0.due < $1.due }.compactMap { fire($0, now: now) }
        deliverDigestIfDue(now: now)
        morning?(now, digestSchedule)
        return fired
    }

    /// The moments a look is owed for what waits: each armed routine's next
    /// follow-up, and the digest's time while a reply is held for it.
    func waitingWakes(after now: Date) -> [Date] {
        let armed = Set(routines.filter(\.armed).map(\.id))
        var wakes = followUps.filter { armed.contains($0.routine) }.map { max($0.due, now) }
        // With a morning to set going, the digest's time is a wake every day.
        if morning != nil || !RoutineDigest.pending(runs).isEmpty,
           let digest = digestSchedule.nextOccurrence(after: now, calendar: calendar()) {
            wakes.append(digest)
        }
        return wakes
    }

    /// Drops everything kept for a routine that is gone.
    func forgetWhatWaits(for id: String) {
        _ = inbox.take(for: id)
        kept.waitingOn.remove(id)
        if followUps.contains(where: { $0.routine == id }) { keep(followUps.filter { $0.routine != id }) }
    }

    // MARK: - Webhook deliveries

    /// What became of a call of a routine's webhook.
    enum Delivery {
        /// No routine has the id.
        case noRoutine
        /// The hook already took a delivery with this key.
        case duplicate
        /// Kept, and sent by this firing — or by a later one, when the
        /// routine's agent is out of reach or mid-way through its turn.
        case taken(Task<Void, Never>)
    }

    /// Keeps a call of `id`'s webhook `hook` and sends it when the routine's
    /// agent can take it. `key` is the sender's own id for the delivery.
    func deliver(_ id: String, hook: String, body: Data, key: String? = nil) -> Delivery {
        guard routines.contains(where: { $0.id == id }) else { return .noRoutine }
        let delivery = RoutineDelivery(routine: id, hook: hook, body: body, receivedAt: clock(), key: key)
        guard inbox.accept(delivery) else { return .duplicate }
        return .taken(drainInbox(for: id) ?? Task {})
    }

    /// Sends `id`'s agent everything waiting for it in one turn, then looks
    /// again for what arrived meanwhile. Nil when nothing waits, a turn is
    /// already answering its deliveries, or its agent cannot be reached —
    /// which is written down once, and tried again at the next look.
    @discardableResult
    func drainInbox(for id: String) -> Task<Void, Never>? {
        guard !kept.hookTurns.contains(id), let waiting = inbox.pending.first(where: { $0.routine == id }),
              let routine = routines.first(where: { $0.id == id }) else { return nil }
        switch resolve(routine) {
        case .failure(let refusal):
            noteWaiting(waiting, reason: refusal.reason)
            return nil
        case .success(let target):
            let deliveries = inbox.take(for: id)
            kept.waitingOn.remove(id)
            kept.hookTurns.insert(id)
            return Task {
                await self.fire(routine, from: .hooks(deliveries), target: target)
                self.kept.hookTurns.remove(id)
                await self.drainInbox(for: id)?.value
            }
        }
    }

    /// One `waiting` line for a routine's deliveries, however many wait and
    /// however many looks find its agent out of reach.
    private func noteWaiting(_ delivery: RoutineDelivery, reason: String) {
        guard kept.waitingOn.insert(delivery.routine).inserted else { return }
        record(RoutineRun(routine: delivery.routine, scheduledFor: nil, at: clock(), outcome: .waiting,
                          reason: reason, hook: delivery.hook))
    }

    // MARK: - Follow-ups

    /// Why a follow-up is not sent: its routine was disarmed after it was set.
    static let notArmed = "its routine is not armed"

    /// What answers a `follow_up` call made inside a turn of `routine`'s.
    func followUpSetter(for routine: String) -> @MainActor (String) -> String {
        { [weak self] input in self?.setFollowUp(input, for: routine) ?? "Error: routines are not running" }
    }

    /// Keeps the follow-up `input` asks for, as `routine`'s, and answers the
    /// agent: when it will be sent, or what is wrong with the call.
    func setFollowUp(_ input: String, for routine: String) -> String {
        switch RoutineFollowUp.request(input) {
        case .failure(let refusal):
            return "Error: \(refusal.reason)"
        case .success(let asked):
            let now = clock()
            let due = now.addingTimeInterval(Double(asked.minutes) * 60)
            keep(followUps + [RoutineFollowUp(routine: routine, note: asked.note, setAt: now, due: due)])
            syncWake(now: now)
            return "Follow-up set. At \(ISO8601DateFormatter().string(from: due)) you will be sent this note in "
                + "this chat, if the routine is still armed then."
        }
    }

    /// Takes back the follow-up with `id` before it is sent; false when
    /// there is none.
    @discardableResult
    func cancelFollowUp(_ id: String) -> Bool {
        guard followUps.contains(where: { $0.id == id }) else { return false }
        keep(followUps.filter { $0.id != id })
        kept.waitingOn.remove(id)
        syncWake(now: clock())
        return true
    }

    /// Sends a follow-up that fell due, when its routine is still armed and
    /// its agent can be reached. One whose agent cannot stays due and is
    /// written down once as `waiting`; one whose routine was disarmed lapses.
    private func fire(_ followUp: RoutineFollowUp, now: Date) -> Task<Void, Never>? {
        let unsent = RoutineRun(routine: followUp.routine, scheduledFor: nil, at: now, outcome: .waiting,
                                followUp: followUp.note)
        guard let routine = routines.first(where: { $0.id == followUp.routine }), routine.armed else {
            cancelFollowUp(followUp.id)
            record(unsent, refused: Self.notArmed)
            return nil
        }
        switch resolve(routine) {
        case .failure(let refusal):
            var waiting = unsent
            waiting.reason = refusal.reason
            if kept.waitingOn.insert(followUp.id).inserted { record(waiting) }
            return nil
        case .success(let target):
            cancelFollowUp(followUp.id)
            return Task { await self.fire(routine, from: .followUp(followUp), target: target) }
        }
    }

    // MARK: - The digest

    private var digestSchedule: RoutineSchedule {
        RoutineDigest.schedule(at: digestTime?())
    }

    /// Hands over everything held for the digest once its time has come
    /// round, and marks each run as carried so it is handed over once.
    private func deliverDigestIfDue(now: Date) {
        let due = RoutineDigest.due(runs, schedule: digestSchedule, now: now, calendar: calendar())
        guard !due.isEmpty else { return }
        let names = Dictionary(routines.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let message = RoutineDigest.message(for: due) { names[$0] ?? $0 }
        deliverDigest?(message.title, message.body)
        for run in due {
            var carried = run
            carried.digestedAt = now
            record(carried)
        }
    }

    // MARK: - A rehearsal

    /// What `id` would do if its trigger fired now: its agent looked for, its
    /// budgets asked and its check run, and nothing sent. Nil for an id
    /// nobody has.
    func rehearse(_ id: String) async -> RoutineRehearsal? {
        guard let routine = routines.first(where: { $0.id == id }) else { return nil }
        switch resolve(routine) {
        case .failure(let refusal):
            return RoutineRehearsal(wouldSend: false, why: refusal.reason, armed: routine.armed,
                                    check: routine.precheck)
        case .success(let target):
            // As a firing has it: a check sent as it is spends nothing.
            let budget = routine.sendsCheck ? nil : budgetRefusal(for: routine, target: target)
            let check = await check(routine, in: target.folder)
            let quiet = routine.stillQuiet(at: clock(), runs: runs.filter { $0.routine == routine.id })
            let why = budget ?? check.nothingToDo ?? quiet
            let note = routine.startsFresh ? reported(by: routine) : nil
            return RoutineRehearsal(
                wouldSend: why == nil, why: why, armed: routine.armed, agentBusy: target.isBusy(),
                check: routine.precheck, checkOutput: routine.precheck.map { _ in check.output },
                // A check sent as it is sends the agent nothing: `checkOutput` is the message.
                text: routine.sendsCheck ? nil : text(for: routine, from: .person, check: check, note: note))
        }
    }
}
