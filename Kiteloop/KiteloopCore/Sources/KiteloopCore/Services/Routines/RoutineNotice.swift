import Foundation

/// What the person is told of one firing of a routine, wherever they are: the
/// reply, or that there was none and why. It names the routine and the run,
/// so the phone can open that run's reply and not the whole chat.
package struct RoutineNotice: Equatable, Sendable {
    package enum Kind: String, Sendable {
        /// The turn ended and said this.
        case reply
        /// The turn ended with nothing said, twice.
        case failed
        /// The occurrence was found too late to be worth sending.
        case skipped
        /// A budget refused the occurrence.
        case refused
        /// The agent was mid-turn; the prompt waits behind that turn.
        case queued
    }

    package var kind: Kind
    /// The routine's id and the name a person calls it.
    package var routine: String
    package var name: String
    /// The run this is about, as the ledger knows it.
    package var run: String
    /// The project's folder name, as the phone names projects.
    package var project: String
    package var agent: String?
    /// The reply, or the reason there is none.
    package var text: String
    /// How long the notice is worth delivering, in seconds: a routine with a
    /// limit on lateness is not worth hearing of after it. Nil for as long as
    /// a push ordinarily waits.
    package var keepFor: TimeInterval?
    /// How hard it tries to be seen, and how it is sent again: the routine's.
    package var urgency: Notice.Urgency
    package var remind: Notice.Remind?

    package init(kind: Kind, routine: Routine, run: String, project: String, agent: String? = nil, text: String) {
        self.kind = kind
        self.routine = routine.id
        self.name = routine.name
        self.run = run
        self.project = project
        self.agent = agent
        self.text = text
        self.keepFor = routine.trigger.within.map { TimeInterval($0) * 60 }
        self.urgency = routine.urgency ?? .normal
        self.remind = routine.remind
    }

    /// The notice as the log keeps it and the phone is sent it.
    package func notice(at date: Date) -> Notice {
        Notice(at: date, title: title, text: text, source: "routine", project: project, agent: agent,
               routine: routine, run: run, urgency: urgency, remind: remind)
    }

    /// What a check's output is beside the one the routine last compared.
    package enum Change: Equatable, Sendable {
        /// The same text.
        case same
        /// Different, but every line of it was in the last one: lines went
        /// away and none came.
        case nothingNew
        /// It has a line the last one did not, or there is no last one.
        case new
    }

    /// How a check's output differs from the last the routine kept: the
    /// reason a `whenChanged` routine has nothing new to say. A run from
    /// before lines were kept is compared as a whole.
    package static func change(_ output: String, since runs: [RoutineRun]) -> Change {
        guard let last = runs.last(where: { $0.checked != nil }) else { return .new }
        if last.checked == Notice.digest(output) { return .same }
        guard let told = last.checkedLines else { return .new }
        return Set(lines(of: output)).isSubset(of: told) ? .nothingNew : .new
    }

    /// A check's output as the lines it is compared by: each line that is
    /// not blank, trimmed, as a digest.
    package static func lines(of output: String) -> [String] {
        output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map(Notice.digest)
    }

    /// The alert's title: the routine's name, and what became of the run
    /// when it is not its reply.
    package var title: String {
        switch kind {
        case .reply: return name
        case .failed: return "\(name) — failed"
        case .skipped: return "\(name) — skipped"
        case .refused: return "\(name) — refused"
        case .queued: return "\(name) — queued"
        }
    }

    /// The alert's body: the first line, as long as a lock screen shows.
    package var body: String {
        let first = text.split(separator: "\n").first.map(String.init) ?? ""
        return String(first.prefix(Self.bodyLength))
    }

    /// What a notification shows of a line before it is cut.
    package static let bodyLength = Notice.bodyLength

    /// What rides beside the alert, for the phone to open the run by.
    package var info: [String: String] {
        var out = ["kind": "routine", "project": project, "routine": routine, "run": run, "outcome": kind.rawValue]
        if let agent { out["agent"] = agent }
        return out
    }

    /// How a push's fate is written on the run: how many phones took it, or
    /// why none did.
    package static func told(delivered: Int, registered: Int, problem: String?) -> String {
        if let problem { return "not sent — \(problem)" }
        if registered == 0 { return "not sent — no phone is paired for notifications" }
        if delivered == 0 { return "not sent — the push service took it for none of \(registered) phone(s)" }
        return delivered == registered ? "sent to \(delivered) phone(s)" : "sent to \(delivered) of \(registered) phones"
    }

    /// Why a turn that said nothing is called failed: what the chat showed,
    /// when it showed anything.
    package static func failure(_ problem: String?) -> String {
        guard let problem = problem?.trimmingCharacters(in: .whitespacesAndNewlines), !problem.isEmpty else {
            return "the turn ended with nothing said"
        }
        return "the turn ended with nothing said: \(problem.split(separator: "\n").first.map(String.init) ?? problem)"
    }

    /// Why an occurrence found `late` minutes after it fell is not sent.
    package static func tooLate(minutes late: Int, limit: Int) -> String {
        "it fell due \(late) min ago, past its limit of \(limit) min"
    }
}
