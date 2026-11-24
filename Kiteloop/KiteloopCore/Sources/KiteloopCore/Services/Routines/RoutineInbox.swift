import Foundation
import KiteloopFoundation

/// One call of a routine's webhook, kept until a turn answers it.
package struct RoutineDelivery: Codable, Equatable, Sendable, Identifiable {
    package let id: String
    /// The routine the hook fires.
    package let routine: String
    package let hook: String
    package let body: Data
    package let receivedAt: Date
    /// The sender's own id for the delivery, when it sent one.
    package let key: String?

    package init(id: String = UUID().uuidString, routine: String, hook: String, body: Data,
                 receivedAt: Date, key: String? = nil) {
        self.id = id
        self.routine = routine
        self.hook = hook
        self.body = body
        self.receivedAt = receivedAt
        self.key = key
    }
}

/// The webhook deliveries waiting for a routine's turn, in
/// `routine-inbox.json` beside the routines, readable by this user only.
///
/// A delivery used to be a turn or nothing: one that arrived while its
/// routine's project was closed was refused and its body gone, and five that
/// arrived during one turn were five more turns. Kept here first, a delivery
/// waits for the agent to be reachable, and every delivery waiting when the
/// routine's turn starts is answered by that one turn.
///
/// A sender that retries says so with an id of its own for the delivery; one
/// already taken is not taken twice. The ids are remembered for as long as
/// the ledger remembers a run (`RoutineStore.retentionAge`).
package final class RoutineInbox {
    private let url: URL
    private var file: File

    private struct File: Codable {
        var pending: [RoutineDelivery] = []
        var seen: [Seen] = []
    }

    private struct Seen: Codable {
        let hook: String
        let key: String
        let at: Date
    }

    package init(url: URL) {
        self.url = url
        file = PrivateJSONFile.load(File.self, from: url) ?? File()
    }

    /// The headers a sender names its delivery in, in the order they are
    /// looked for: the common one, the Standard Webhooks one, GitHub's.
    package static let keyHeaders = ["Idempotency-Key", "Webhook-Id", "X-GitHub-Delivery"]

    /// The deliveries waiting, oldest first.
    package var pending: [RoutineDelivery] { file.pending }

    /// Keeps `delivery` for its routine's next turn. False, and nothing kept,
    /// when its hook already took a delivery with the same key.
    @discardableResult
    package func accept(_ delivery: RoutineDelivery) -> Bool {
        let oldest = delivery.receivedAt.addingTimeInterval(-RoutineStore.retentionAge)
        file.seen.removeAll { $0.at < oldest }
        if let key = delivery.key {
            guard !file.seen.contains(where: { $0.hook == delivery.hook && $0.key == key }) else {
                save()
                return false
            }
            file.seen.append(Seen(hook: delivery.hook, key: key, at: delivery.receivedAt))
        }
        file.pending.append(delivery)
        save()
        return true
    }

    /// Whether anything waits for `routine`.
    package func hasPending(for routine: String) -> Bool {
        file.pending.contains { $0.routine == routine }
    }

    /// The routines something waits for, each once, oldest delivery first.
    package var routinesWaiting: [String] {
        var seen: Set<String> = []
        return file.pending.map(\.routine).filter { seen.insert($0).inserted }
    }

    /// Hands over everything waiting for `routine`, oldest first: it is the
    /// taker's now, and no longer kept here.
    package func take(for routine: String) -> [RoutineDelivery] {
        let taken = file.pending.filter { $0.routine == routine }
        guard !taken.isEmpty else { return [] }
        file.pending.removeAll { $0.routine == routine }
        save()
        return taken
    }

    private func save() {
        PrivateJSONFile.save(file, to: url)
    }
}

/// Something an agent asked, inside a routine's turn, to be woken for later:
/// "look again in 25 minutes to see whether staging stayed green".
///
/// A follow-up is its routine's. It fires only while that routine is armed,
/// it is refused by the budgets that would refuse the routine, and what its
/// turn costs is charged to the routine — so an agent can arrange nothing a
/// person did not arm. It is sent into the chat it was set in, without the
/// routine's check, once.
package struct RoutineFollowUp: Codable, Equatable, Sendable, Identifiable {
    package let id: String
    package let routine: String
    /// What the agent asked to be reminded of.
    package let note: String
    package let setAt: Date
    package let due: Date

    package init(id: String = UUID().uuidString, routine: String, note: String, setAt: Date, due: Date) {
        self.id = id
        self.routine = routine
        self.note = note
        self.setAt = setAt
        self.due = due
    }

    /// The follow-up as the API returns it.
    package var json: [String: Any] {
        let stamp = ISO8601DateFormatter()
        return ["id": id, "routine": routine, "note": note,
                "setAt": stamp.string(from: setAt), "due": stamp.string(from: due)]
    }

    /// What the agent is sent when it falls due.
    package var prompt: String {
        let stamp = ISO8601DateFormatter().string(from: setAt)
        return "A follow-up you set at \(stamp) is due. You asked to be reminded of:\n\n\(note)"
    }

    /// The longest wait a follow-up may ask for, in minutes: as long as the
    /// ledger remembers the run that set it.
    package static let longestWait = Int(RoutineStore.retentionAge / 60)

    /// What a `follow_up` call asks for, or what is wrong with it, in the
    /// words the agent is answered with.
    package static func request(_ input: String) -> Result<(minutes: Int, note: String), Routine.Refusal> {
        let json = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:]
        let note = (json["note"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var problems: [String] = []
        if note.isEmpty { problems.append("\"note\" says what to look at, and is required") }
        let minutes = json["in_minutes"] as? Int ?? 0
        if !(1...longestWait).contains(minutes) {
            problems.append("\"in_minutes\" is a whole number from 1 to \(longestWait)")
        }
        return problems.isEmpty ? .success((minutes, note)) : .failure(Routine.Refusal(problems: problems))
    }
}

/// The follow-ups not yet sent, in `routine-follow-ups.json` beside the
/// routines, readable by this user only: they outlive a relaunch, and one
/// that fell due while the Mac slept is sent when it wakes.
package struct RoutineFollowUpStore: Sendable {
    package let url: URL

    package init(url: URL) {
        self.url = url
    }

    package func load() -> [RoutineFollowUp] {
        PrivateJSONFile.load([RoutineFollowUp].self, from: url) ?? []
    }

    package func save(_ followUps: [RoutineFollowUp]) {
        PrivateJSONFile.save(followUps, to: url)
    }
}

/// What a routine would do if its trigger fired now, found without sending
/// anything: whether it would send, why not when it would not, what its check
/// printed, and the text its agent would be sent.
package struct RoutineRehearsal: Equatable, Sendable {
    /// Whether a firing by its trigger would reach the agent.
    package var wouldSend: Bool
    /// What stands in the way — its agent out of reach, a budget, its check —
    /// when something does.
    package var why: String?
    package var armed: Bool
    /// Whether the agent is mid-turn, so the prompt would wait behind it.
    package var agentBusy: Bool
    package var check: String?
    package var checkOutput: String?
    /// What the agent would be sent; nil when the agent cannot be reached.
    package var text: String?

    package init(wouldSend: Bool, why: String? = nil, armed: Bool, agentBusy: Bool = false,
                 check: String? = nil, checkOutput: String? = nil, text: String? = nil) {
        self.wouldSend = wouldSend
        self.why = why
        self.armed = armed
        self.agentBusy = agentBusy
        self.check = check
        self.checkOutput = checkOutput
        self.text = text
    }

    /// The rehearsal in a sentence, as the page heads it.
    package var verdict: String {
        guard wouldSend else { return "Would not send: \(why ?? "no reason given")" }
        if !armed { return "Would send, once it is armed" }
        return agentBusy ? "Would send, behind the turn its agent is in" : "Would send"
    }

    /// The rehearsal as the API returns it.
    package var json: [String: Any] {
        var out: [String: Any] = ["wouldSend": wouldSend, "armed": armed, "agentBusy": agentBusy, "verdict": verdict]
        if let why { out["why"] = why }
        if let check { out["check"] = check }
        if let checkOutput { out["checkOutput"] = checkOutput }
        if let text { out["text"] = text }
        return out
    }
}
