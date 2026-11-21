import KiteloopCore
import SwiftUI

/// What a routine would do if its trigger fired now, found without sending
/// anything: whether its prompt would reach its agent, what its check
/// printed, and the text the agent would get.
struct RoutineRehearsalSheet: View {
    let routine: Routine
    let rehearse: () async -> RoutineRehearsal?

    @Environment(\.dismiss) private var dismiss
    @State private var rehearsal: RoutineRehearsal?
    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.lg) {
            Text("Rehearsal of “\(routine.name)”").font(.title3.weight(.semibold))
            Text("Nothing is sent. The agent is looked for, the budgets are asked and the check is run, as they would be if the trigger fired now.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            if let rehearsal {
                RoutineRehearsalResult(rehearsal: rehearsal)
            } else if finished {
                Text("This routine is gone.").foregroundStyle(.secondary)
            } else {
                ProgressView("Running its check…").controlSize(.small)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("routine-rehearsal-done")
            }
        }
        .padding(KiteloopTokens.Spacing.xl)
        .frame(width: 560)
        .accessibilityIdentifier("routine-rehearsal")
        .task {
            rehearsal = await rehearse()
            finished = true
        }
    }
}

/// A rehearsal as it is read: the verdict, then the check and the text.
struct RoutineRehearsalResult: View {
    let rehearsal: RoutineRehearsal

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.lg) {
            Label(rehearsal.verdict, systemImage: rehearsal.wouldSend ? "checkmark.circle" : "xmark.circle")
                .font(.headline)
                .foregroundStyle(rehearsal.wouldSend ? Color.green : Color.orange)
                .accessibilityIdentifier("routine-rehearsal-verdict")
            if let check = rehearsal.check {
                block("Its check — \(check)", Self.checkWords(rehearsal.checkOutput), identifier: "routine-rehearsal-check")
            }
            if let text = rehearsal.text {
                block("What the agent would be sent", text, identifier: "routine-rehearsal-text")
            }
        }
    }

    /// What the check printed, or that it printed nothing or was not run.
    static func checkWords(_ output: String?) -> String {
        guard let output else { return "Not run: the routine's agent could not be reached." }
        return output.isEmpty ? "It printed nothing." : output
    }

    private func block(_ title: String, _ text: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            ScrollView {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
            .padding(KiteloopTokens.Spacing.md)
            .background(Color.primary.opacity(KiteloopTokens.Opacity.medium),
                        in: RoundedRectangle(cornerRadius: KiteloopTokens.Radius.md))
            .accessibilityIdentifier(identifier)
        }
    }
}

/// The follow-ups a routine's agent set and that have not been sent: when
/// each falls due and what it asked to be reminded of, with a way to take one
/// back.
struct RoutineFollowUpList: View {
    let followUps: [RoutineFollowUp]
    let cancel: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.sm) {
            ForEach(followUps) { followUp in
                HStack(alignment: .firstTextBaseline, spacing: KiteloopTokens.Spacing.md) {
                    Image(systemName: "alarm").font(.caption).foregroundStyle(.secondary)
                    Text(Self.line(for: followUp)).font(.caption).lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Cancel") { cancel(followUp.id) }
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("Take this follow-up back: the agent is not sent the note.")
                        .accessibilityIdentifier("routine-follow-up-cancel-\(followUp.id)")
                }
            }
        }
        .accessibilityIdentifier("routine-follow-ups")
    }

    /// "Follow-up at 14:25 — check staging stayed green".
    static func line(for followUp: RoutineFollowUp) -> String {
        "Follow-up \(followUp.due.formatted(date: .omitted, time: .shortened)) — \(followUp.note)"
    }
}

/// Settings → General: when the routines' digest is delivered.
struct RoutineDigestSection: View {
    @Bindable var globalConfigStore: GlobalConfigStore

    var body: some View {
        Section("Routines") {
            DatePicker("Daily digest at", selection: RoutineScheduleFields.date(for: minute),
                       displayedComponents: .hourAndMinute)
                .fixedSize()
                .accessibilityIdentifier("routine-digest-time")
            Text("Routines set to report in the daily digest are handed over together at this time, as one notice here and on your phone. A day with nothing to report sends nothing.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    /// The digest's time as a minute of the day, read from and written to
    /// the app's settings.
    private var minute: Binding<Int> {
        Binding(
            get: { Self.minute(of: globalConfigStore.config.routineDigestAt) },
            set: { globalConfigStore.setRoutineDigestAt(RoutineDraft.clock($0)) })
    }

    /// The minute of the day `time` names; the default's for none, or for
    /// one that does not parse.
    static func minute(of time: String?) -> Int {
        guard case .at(let minute) = RoutineDigest.schedule(at: time).kind else { return 0 }
        return minute
    }
}
