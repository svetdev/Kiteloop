import KiteloopCore
import SwiftUI

/// One routine on the Routines page: what it is called and what fires it, who
/// it goes to and what it may spend, its arming switch, when it next runs and how it last went, the
/// prompt it sends, and — unfolded — its recent runs.
struct RoutineCard: View {
    let routine: Routine
    let next: Date?
    /// This routine's runs, oldest first.
    let runs: [RoutineRun]
    let setArmed: (Bool) -> Void
    let runNow: () -> Void
    let edit: () -> Void
    let delete: () -> Void
    /// The follow-ups its agent set that have not been sent, earliest first.
    var followUps: [RoutineFollowUp] = []
    var rehearse: () -> Void = {}
    var cancelFollowUp: (String) -> Void = { _ in }
    /// Whether a Run now of this routine is still at its check or its turn.
    var isRunning = false

    @State private var showsHistory = false

    /// How many past runs the unfolded card lists.
    static let historyLength = 5

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.lg) {
            titleRow
            Text(routine.prompt)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            footer
            if !followUps.isEmpty { RoutineFollowUpList(followUps: followUps, cancel: cancelFollowUp) }
            if showsHistory { history }
        }
        .padding(KiteloopTokens.Spacing.xl)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: KiteloopTokens.Radius.lg))
        .overlay(
            RoundedRectangle(cornerRadius: KiteloopTokens.Radius.lg)
                .strokeBorder(Color.primary.opacity(KiteloopTokens.Opacity.medium))
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("routine-card-\(routine.id)")
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: KiteloopTokens.Spacing.lg) {
            badge
            VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                Text(routine.name).font(.headline).lineLimit(1)
                Text(Self.caption(for: routine))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: KiteloopTokens.Spacing.md)
            Toggle("Armed", isOn: Binding(get: { routine.armed }, set: setArmed))
                .toggleStyle(.switch)
                .labelsHidden()
                .help("Armed, this routine sends its prompt to \(routine.agent) by itself when its trigger fires. Off, it runs only when you press Run Now.")
                .accessibilityIdentifier("routine-armed-\(routine.id)")
            menu
        }
    }

    /// The trigger's kind as a mark, in colour while the routine is armed.
    private var badge: some View {
        Image(systemName: Self.symbol(for: routine.trigger))
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(routine.armed ? Color.orange : Color.secondary)
            .frame(width: 34, height: 34)
            .background((routine.armed ? Color.orange : Color.secondary).opacity(KiteloopTokens.Opacity.medium),
                        in: RoundedRectangle(cornerRadius: KiteloopTokens.Radius.md))
    }

    private var menu: some View {
        Menu {
            Button("Edit…", action: edit)
            Button("Run Now", action: runNow).disabled(isRunning)
            Button("Rehearse…", action: rehearse)
            Divider()
            Button("Delete…", role: .destructive, action: delete)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Edit, run, rehearse or delete this routine")
        .accessibilityIdentifier("routine-menu-\(routine.id)")
    }

    private var footer: some View {
        HStack(spacing: KiteloopTokens.Spacing.md) {
            Circle().fill(Self.tint(of: runs.last)).frame(width: 7, height: 7)
            Text(Self.status(for: routine, next: next, last: runs.last))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(Self.status(for: routine, next: next, last: runs.last))
            Spacer(minLength: KiteloopTokens.Spacing.md)
            if !runs.isEmpty {
                Button(showsHistory ? "Hide Runs" : "Runs") { showsHistory.toggle() }
                    .buttonStyle(.link)
                    .font(.caption)
                    .accessibilityIdentifier("routine-history-\(routine.id)")
            }
            Button(isRunning ? "Running…" : "Run Now", action: runNow)
                .disabled(isRunning)
                .controlSize(.small)
                .help("Send this routine's prompt to \(routine.agent) now, armed or not.")
                .accessibilityIdentifier("routine-run-\(routine.id)")
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.sm) {
            ForEach(runs.suffix(Self.historyLength).reversed()) { run in
                HStack(alignment: .firstTextBaseline, spacing: KiteloopTokens.Spacing.md) {
                    Circle().fill(Self.tint(of: run)).frame(width: 6, height: 6)
                    Text(run.at.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(Self.historyLine(for: run))
                        .font(.caption)
                        .lineLimit(1)
                        .help(run.fullReply ?? run.reply ?? run.reason ?? Self.historyLine(for: run))
                    Spacer(minLength: 0)
                }
            }
        }
        .accessibilityIdentifier("routine-runs-\(routine.id)")
    }

    // MARK: - Words

    /// Under the name: what fires it, who it goes to, and what it may spend
    /// when it has a budget of its own.
    static func caption(for routine: Routine) -> String {
        ([routine.trigger.words ?? "No schedule", routine.agent] + [routine.budgetWords].compactMap { $0 })
            .joined(separator: " · ")
    }

    /// The mark for a trigger: a folder for a watched folder, a bolt for an
    /// event, a loop for an interval and a clock for a time of day.
    static func symbol(for trigger: Routine.Trigger) -> String {
        if trigger.watch != nil { return "folder" }
        if trigger.on != nil { return "bolt" }
        return trigger.every != nil ? "arrow.triangle.2.circlepath" : "clock"
    }

    /// The card's status line: when it next falls while armed, that it is off
    /// while it is not, and how it last went.
    static func status(for routine: Routine, next: Date?, last: RoutineRun?, now: Date = Date()) -> String {
        var parts: [String] = []
        if routine.armed, let next {
            parts.append("Next \(next.formatted(.relative(presentation: .named, unitsStyle: .wide)))")
        } else if !routine.armed {
            parts.append("Off")
        }
        parts.append(last.map(outcome(of:)) ?? "never run")
        return parts.joined(separator: " · ")
    }

    /// A run in a few words: what happened, and why when it did not start.
    static func outcome(of run: RoutineRun) -> String {
        switch run.outcome {
        case .started: return run.finishedAt == nil ? "last run in progress" : "last run finished"
        case .queued: return "last prompt queued behind a turn"
        case .skipped: return "last skipped — \(run.reason ?? "its check found nothing")"
        case .refused: return "last refused — \(run.reason ?? "no reason given")"
        case .failed: return "last failed — \(run.reason ?? "the turn ended with nothing said")"
        case .waiting: return "waiting — \(run.reason ?? "its agent cannot be reached")"
        }
    }

    /// A past run on its own line: what the agent said for one that ran, and
    /// otherwise why it did not, with what it cost when it cost anything.
    static func historyLine(for run: RoutineRun) -> String {
        let what = happened(in: run)
        guard let cost = run.costUSD, cost > 0 else { return what }
        return "\(what) · \(String(format: "$%.2f", cost))"
    }

    /// What became of a run, before what it cost.
    private static func happened(in run: RoutineRun) -> String {
        switch run.outcome {
        case .started: return cause(of: run) + spoken(in: run)
        case .queued: return "Queued behind a turn"
        case .skipped: return "Skipped — \(run.reason ?? "its check found nothing")"
        case .refused: return "Refused — \(run.reason ?? "no reason given")"
        case .failed: return "Failed — \(run.reason ?? "the turn ended with nothing said")"
        case .waiting: return "Waiting — \(run.reason ?? "its agent cannot be reached")"
        }
    }

    /// A turn that ran, as what the agent said — or, when it said nothing
    /// that was kept, whether it is still going.
    private static func spoken(in run: RoutineRun) -> String {
        if run.quiet == true { return "Nothing to report" }
        if let reply = run.reply, !reply.isEmpty { return reply + digestMark(for: run) }
        return run.finishedAt == nil ? "In progress" : "Finished"
    }

    /// What started a run that no schedule did, when the line should say:
    /// a follow-up the agent set, or several webhook calls answered at once.
    static func cause(of run: RoutineRun) -> String {
        if run.followUp != nil { return "Follow-up: " }
        if let deliveries = run.deliveries { return "\(deliveries) webhook calls: " }
        return ""
    }

    /// Whether a reply kept for the digest has been handed over yet.
    private static func digestMark(for run: RoutineRun) -> String {
        guard run.held == true else { return "" }
        return run.digestedAt == nil ? " · waiting for the digest" : " · in the digest"
    }

    /// The dot beside a run: green for a turn that ran, orange for one held up
    /// or skipped, red for one refused or failed, grey for a routine that has never run.
    static func tint(of run: RoutineRun?) -> Color {
        switch run?.outcome {
        case .started: return .green
        case .queued, .skipped, .waiting: return .orange
        case .refused, .failed: return .red
        case nil: return .secondary
        }
    }
}
