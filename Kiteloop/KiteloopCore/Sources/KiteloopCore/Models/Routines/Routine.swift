import Foundation
import KiteloopSettings

/// A prompt sent to one agent on a schedule: the morning brief, a poll of the
/// code host, a Friday review.
///
/// A routine starts a chat turn exactly as a person typing the prompt would —
/// same agent, same session, same permission mode — so everything that turn
/// may do is what the agent may already do. What the routine adds is only the
/// *when*, and a check that can decide there is nothing to say.
///
/// Routines live in `~/.kiteloop/routines.json`, outside every project, since
/// a prompt names the people and systems it is about and a project's folder
/// is often a shared repository.
package struct Routine: Codable, Equatable, Sendable, Identifiable {
    /// The name the API and the ledger know it by: lowercase letters, digits
    /// and hyphens.
    package var id: String
    /// What a person calls it.
    package var name: String
    /// The project the agent is in, as the control API names projects.
    package var project: String
    /// The agent the prompt goes to, by name or id.
    package var agent: String
    package var prompt: String
    package var trigger: Trigger
    /// A shell command run in the project's folder before the turn. It decides
    /// whether there is anything to do: a command that fails or prints nothing
    /// skips the turn, at no model cost, and what it prints goes to the agent
    /// under the prompt. Nil sends the prompt every time.
    package var precheck: String?
    /// Off until a person arms it.
    package var armed: Bool
    /// When it was last armed or its trigger last changed: occurrences before
    /// this are not owed.
    package var armedAt: Date?
    /// Which chat the prompt goes into. Nil — every routine saved before
    /// there was a choice — continues the agent's open chat.
    package var conversation: Conversation?
    /// What its scheduled and webhook firings may spend in a day or a month.
    /// Nil — every routine saved before it could have one — is no ceiling of
    /// its own: only the day's budgets bound it.
    package var budget: SpendBudget?
    /// When the person hears of a run. Nil — every routine saved before
    /// there was a choice — is each run, as it finishes.
    package var notify: Notify?
    /// How hard what it says tries to be seen, and how an alarm nobody
    /// acknowledged is sent again. Nil — every routine saved before there
    /// was a choice — is an ordinary notification.
    package var urgency: Notice.Urgency?
    package var remind: Notice.Remind?
    /// With a check: send only when the check prints something it did not
    /// print the last time a turn started on it — a list of open pull
    /// requests that has not moved is nothing to say again.
    package var whenChanged: Bool?
    /// What the person is sent. Nil — every routine saved before there was
    /// a choice — is the agent's reply.
    package var send: Send?
    /// After a firing that said something: how many minutes its schedule and
    /// its triggers say nothing more. Nil for no such stretch.
    package var quietFor: Int?

    package init(id: String, name: String, project: String, agent: String, prompt: String,
                 trigger: Trigger, precheck: String? = nil, armed: Bool = false, armedAt: Date? = nil,
                 conversation: Conversation? = nil, budget: SpendBudget? = nil, notify: Notify? = nil,
                 urgency: Notice.Urgency? = nil, remind: Notice.Remind? = nil, whenChanged: Bool? = nil,
                 send: Send? = nil, quietFor: Int? = nil) {
        self.send = send
        self.quietFor = quietFor
        self.urgency = urgency
        self.remind = remind
        self.whenChanged = whenChanged
        self.id = id
        self.name = name
        self.project = project
        self.agent = agent
        self.prompt = prompt
        self.trigger = trigger
        self.precheck = precheck
        self.armed = armed
        self.armedAt = armedAt
        self.conversation = conversation
        self.budget = budget
        self.notify = notify
    }

    /// When the person hears of a routine's run.
    package enum Notify: String, Codable, Sendable, CaseIterable {
        /// Every finished run, as it finishes.
        case each
        /// Only a run with something to say: the agent is told how to say it
        /// has nothing (`RoutineQuiet`), and a run that does is not announced.
        case quiet
        /// As `quiet`, and what it does say is kept for the digest
        /// (`RoutineDigest`) and not announced by itself.
        case digest
    }

    /// What a routine sends the person.
    package enum Send: String, Codable, Sendable, CaseIterable {
        /// What the agent replies to the prompt.
        case agent
        /// What the check printed, as it printed it, with no turn: the agent
        /// reads it when the person next writes to it.
        case check
    }

    /// Whether what its check prints is what the person is sent.
    package var sendsCheck: Bool { send == .check }

    /// Whether its agent is told how to say there is nothing to report.
    package var maySayNothing: Bool { notify == .quiet || notify == .digest }

    /// Which chat a routine's prompt goes into.
    package enum Conversation: String, Codable, Sendable {
        /// The agent's open chat, as a person typing would.
        case continues
        /// A new chat for each run, opened with a note of the last run's
        /// outcome, so a daily job's context does not grow every day.
        case fresh
    }

    /// Whether each run starts the agent a new chat.
    package var startsFresh: Bool { conversation == .fresh }

    /// When a routine fires, as it is written down: either `at` a time of day,
    /// or `every` so many minutes between `from` and `until`, or `on` an event
    /// of a kind the app's event feed publishes, or when a folder it is told
    /// to `watch` changes. `days` narrows a schedule to some weekdays.
    package struct Trigger: Codable, Equatable, Sendable {
        /// A time of day, `HH:mm`, in the Mac's own time zone.
        package var at: String?
        /// Minutes between occurrences.
        package var every: Int?
        /// The first occurrence of a day, `HH:mm`; midnight when absent.
        package var from: String?
        /// The last moment of a day an occurrence may fall on, `HH:mm`; the
        /// day's end when absent.
        package var until: String?
        /// `mon` … `sun`; every day when absent.
        package var days: [String]?
        /// An event kind — a `NotificationItem.NotificationType` raw value —
        /// that fires the routine when its project publishes one. Nil for a
        /// routine on a schedule.
        package var on: String?
        /// A folder inside the routine's project, written relative to it,
        /// whose direct entries fire the routine when one is added, removed
        /// or replaced. Nil for a routine nothing on disk fires.
        package var watch: String?
        /// With `at`: how many minutes late an occurrence may still be sent.
        /// One found later than that — the app was closed, the Mac asleep —
        /// is skipped and said to be. Nil sends it however late.
        package var within: Int?
        /// One day's change to the pattern, by date (`yyyy-MM-dd`, the Mac's
        /// own): a time of day that stands for that date alone, whether or
        /// not `days` holds its weekday, or `off` for a date with none.
        package var dates: [String: String]?
        /// With `at`: the days of the month it falls on — a number, `1` to
        /// `31`, or `last` — in place of `days`. A month too short for a
        /// number has no occurrence on it. Nil for a pattern by the week.
        package var monthly: [String]?

        package init(at: String? = nil, every: Int? = nil, from: String? = nil,
                     until: String? = nil, days: [String]? = nil, on: String? = nil, watch: String? = nil,
                     within: Int? = nil, dates: [String: String]? = nil, monthly: [String]? = nil) {
            self.monthly = monthly
            self.within = within
            self.dates = dates
            self.at = at
            self.every = every
            self.from = from
            self.until = until
            self.days = days
            self.on = on
            self.watch = watch
        }
    }

    /// Why a routine was not taken: every problem at once, so one round fixes it.
    package struct Refusal: Error, Equatable {
        package let problems: [String]
        package init(problems: [String]) { self.problems = problems }
        package var reason: String { problems.joined(separator: "; ") }
    }

    package static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
    }

    /// The routine as the API returns it.
    package var json: [String: Any] {
        var out: [String: Any] = ["id": id, "name": name, "project": project, "agent": agent,
                                  "prompt": prompt, "trigger": trigger.json, "armed": armed]
        if let precheck { out["precheck"] = precheck }
        out["conversation"] = (conversation ?? .continues).rawValue
        if let budget { out["budget"] = budget.json }
        out["notify"] = (notify ?? .each).rawValue
        out["urgency"] = (urgency ?? .normal).rawValue
        if let remind { out["remind"] = remind.json }
        if whenChanged == true { out["whenChanged"] = true }
        if sendsCheck { out["send"] = Send.check.rawValue }
        if let quietFor { out["quietFor"] = quietFor }
        return out
    }
}

extension Routine.Trigger {
    package var json: [String: Any] {
        var out: [String: Any] = [:]
        if let at { out["at"] = at }
        if let every { out["every"] = every }
        if let from { out["from"] = from }
        if let until { out["until"] = until }
        if let days { out["days"] = days }
        if let on { out["on"] = on }
        if let watch { out["watch"] = watch }
        if let within { out["within"] = within }
        if let dates, !dates.isEmpty { out["dates"] = dates }
        if let monthly { out["monthly"] = monthly }
        return out
    }
}

/// One firing of a routine, as the ledger keeps it.
package struct RoutineRun: Codable, Equatable, Sendable, Identifiable {
    package var id: String
    package var routine: String
    /// The occurrence this answers; nil for a run a person started by hand.
    package var scheduledFor: Date?
    /// When it was handled — later than `scheduledFor` by however long the Mac
    /// was asleep or the app was closed.
    package var at: Date
    package var outcome: Outcome
    /// Why it was skipped or refused; nil for a turn that started.
    package var reason: String?
    package var finishedAt: Date?
    /// The first line of what the agent said.
    package var reply: String?
    /// Everything the agent said, when it said more than that line.
    package var fullReply: String?
    /// What became of telling the person: how many phones took the push, or
    /// why none did. Nil for a run nobody was told of.
    package var told: String?
    package var costUSD: Double?
    /// The webhook that fired it; nil for a scheduled run or one started by hand.
    package var hook: String?
    /// The kind of event that fired it; nil for a run nothing published started.
    package var event: String?
    /// The watched folder whose change fired it, as the trigger writes it;
    /// nil for a run no folder started.
    package var watch: String?
    /// True for a turn whose agent said there was nothing to report
    /// (`RoutineQuiet`): it was announced to nobody.
    package var quiet: Bool?
    /// True for a turn whose reply is kept for the digest; `digestedAt` says
    /// when a digest carried it.
    package var held: Bool?
    package var digestedAt: Date?
    /// What the agent asked to be reminded of, for a run a follow-up it set
    /// started (`RoutineFollowUp`).
    package var followUp: String?
    /// How many webhook deliveries the run answers, when more than one
    /// waited for it (`RoutineInbox`).
    package var deliveries: Int?
    /// What the routine's check printed for a turn that started, as a digest
    /// (`Notice.digest`): what `whenChanged` compares the next check with.
    package var checked: String?
    /// The same output line by line (`RoutineNotice.lines`), so the next
    /// check can be told to hold nothing the person was not already told.
    /// On a skipped run it is what was left of that once lines went away.
    package var checkedLines: [String]?
    /// True for a firing that sent the person what the check printed, with
    /// no turn of the agent's.
    package var direct: Bool?

    /// Whether the firing said something to the person: a turn that began
    /// and did not say it had nothing, or a check sent as it was.
    package var spoke: Bool { outcome == .started && quiet != true }

    package enum Outcome: String, Codable, Sendable {
        /// The turn began; `finishedAt` says when it ended.
        case started
        /// The agent was mid-turn, so the prompt waits behind that turn.
        case queued
        /// The check found nothing to do.
        case skipped
        /// The day's budget, the routine's own, or a person's own Run now with nobody to send
        /// it to; `reason` says which. Final: the occurrence is not retried.
        case refused
        /// The turn began and ended with nothing said: the session did not
        /// start, or died. `reason` says what the chat showed.
        case failed
        /// The agent could not be reached — its project is not open, the
        /// fleet is held. The occurrence stays owed and runs when it can.
        case waiting
    }

    package init(id: String = UUID().uuidString, routine: String, scheduledFor: Date?, at: Date,
                 outcome: Outcome, reason: String? = nil, finishedAt: Date? = nil,
                 reply: String? = nil, costUSD: Double? = nil, hook: String? = nil,
                event: String? = nil, watch: String? = nil, followUp: String? = nil,
                 deliveries: Int? = nil) {
        self.id = id
        self.routine = routine
        self.scheduledFor = scheduledFor
        self.at = at
        self.outcome = outcome
        self.reason = reason
        self.finishedAt = finishedAt
        self.reply = reply
        self.costUSD = costUSD
        self.hook = hook
        self.event = event
        self.watch = watch
        self.followUp = followUp
        self.deliveries = deliveries
    }

    /// The run as the API returns it.
    package var json: [String: Any] {
        let stamp = ISO8601DateFormatter()
        var out: [String: Any] = ["id": id, "routine": routine, "at": stamp.string(from: at),
                                  "outcome": outcome.rawValue]
        if let scheduledFor { out["scheduledFor"] = stamp.string(from: scheduledFor) }
        if let reason { out["reason"] = reason }
        if let finishedAt { out["finishedAt"] = stamp.string(from: finishedAt) }
        if let reply { out["reply"] = reply }
        if let fullReply { out["fullReply"] = fullReply }
        if let told { out["told"] = told }
        if let costUSD { out["costUSD"] = costUSD }
        if let hook { out["hook"] = hook }
        if let event { out["event"] = event }
        if let watch { out["watch"] = watch }
        if quiet == true { out["quiet"] = true }
        if held == true { out["held"] = true }
        if let digestedAt { out["digestedAt"] = stamp.string(from: digestedAt) }
        if let followUp { out["followUp"] = followUp }
        if let deliveries { out["deliveries"] = deliveries }
        if direct == true { out["direct"] = true }
        return out
    }
}
