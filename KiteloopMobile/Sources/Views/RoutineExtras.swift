import SwiftUI

/// The project's Digest row leads here.
struct RoutineDigestRoute: Hashable {
    let project: String
}

/// When the routine's runs are announced: after each, only when there is
/// something to report, or once a day in the digest.
struct RoutineNotifySection: View {
    let routine: RoutineInfo
    let isBusy: Bool
    let choose: (RoutineNotify) -> Void

    var body: some View {
        Section {
            Picker("Tell me", selection: Binding(get: { routine.notifyChoice }, set: choose)) {
                ForEach(RoutineNotify.allCases) { choice in Text(choice.label).tag(choice) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(isBusy)
            .accessibilityIdentifier("routine-notify")
        } header: {
            Text("Tell me")
        } footer: {
            Text(routine.notifyChoice.explanation)
        }
    }
}

/// What the routine's agent asked to be sent later, each with a way to take
/// it back before it is.
struct RoutineFollowUpsSection: View {
    let followUps: [RoutineFollowUp]
    let isBusy: Bool
    let cancel: (RoutineFollowUp) -> Void

    var body: some View {
        Section {
            ForEach(followUps) { followUp in
                VStack(alignment: .leading, spacing: 3) {
                    Text(followUp.note ?? "No note").font(.callout)
                    Text(followUp.dueLine()).font(.caption2).foregroundStyle(.secondary)
                }
                .swipeActions(edge: .trailing) {
                    Button("Cancel", role: .destructive) { cancel(followUp) }.disabled(isBusy)
                }
                .accessibilityIdentifier("routine-follow-up-\(followUp.id)")
            }
        } header: {
            Text("Follow-ups its agent set")
        } footer: {
            Text("Each is sent into the routine's chat when it falls due, while the routine is armed. Swipe one to cancel it.")
        }
    }
}

/// What a rehearsal found: whether the routine would send now, what stands in
/// the way, what its check printed and the text the agent would get.
struct RoutineRehearsalSheet: View {
    let title: String
    let rehearsal: RoutineRehearsal
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(rehearsal.headline, systemImage: rehearsal.wouldSend == true ? "paperplane" : "hand.raised")
                        .foregroundStyle(rehearsal.wouldSend == true ? .green : .orange)
                        .accessibilityIdentifier("rehearsal-verdict")
                    if rehearsal.agentBusy == true {
                        Text("Its agent is mid-turn, so the prompt would wait behind that turn.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Nothing was sent to the agent. The routine's check did run.")
                }
                if let check = rehearsal.check {
                    Section("Check") {
                        Text(check).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        Text(Self.printed(rehearsal.checkOutput))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                if let text = rehearsal.text {
                    Section("What the agent would be sent") {
                        Text(text).font(.callout).textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Rehearsal — \(title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    /// A check's output as shown: what it printed, or that it printed nothing.
    static func printed(_ output: String?) -> String {
        let text = (output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "It printed nothing." : text
    }
}

/// Every reply kept for the project's daily digest, in full: what the next
/// digest will carry, then what one already has. The notification itself is
/// one cut-off line per routine; this is where the rest is read.
struct RoutineDigestView: View {
    let model: RoutinesViewModel
    let client: ControlClient

    var body: some View {
        List {
            if model.digest.isEmpty {
                ContentUnavailableView("Nothing held for the digest", systemImage: "tray",
                                       description: Text("A routine set to report in the daily digest keeps its replies here."))
            }
            section("Waiting for the next digest", model.digest.waiting)
            section("Already delivered", model.digest.delivered)
        }
        .navigationTitle("Digest")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await reload() }
        .task { await reload() }
    }

    private func reload() async {
        await model.refresh(client)
        await model.loadDigest(client)
    }

    @ViewBuilder
    private func section(_ title: String, _ entries: [RoutineDigestPage.Entry]) -> some View {
        if !entries.isEmpty {
            Section(title) {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.routine).font(.caption).foregroundStyle(.secondary)
                        MarkdownText(text: entry.run.reply ?? "")
                        Text(entry.run.timeLine()).font(.caption2).foregroundStyle(.tertiary)
                    }
                    .accessibilityIdentifier("digest-\(entry.run.id)")
                }
            }
        }
    }
}

/// One run of a routine, opened from its notification: what the agent said,
/// a paragraph a line, or why it said nothing — and the chat one tap away
/// for the tool calls and the prompt behind it.
struct RoutineRunSheet: View {
    let route: PushRoute
    let client: ControlClient
    let openChat: () -> Void
    @State private var run: RoutineRun?
    @State private var problem: String?
    /// Whether the Mac has not answered yet and the sheet is still asking.
    @State private var reaching = false
    /// Whether an alarm's run was acknowledged from this sheet.
    @State private var acknowledged = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if route.isAlarm, let notice = route.notice, !acknowledged {
                        Button {
                            Task { acknowledged = await PushRegistration.acknowledge(notice, client: client) }
                        } label: {
                            Label("Acknowledge", systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .accessibilityIdentifier("routine-run-acknowledge")
                    }
                    if let run {
                        if run.outcome != "started" {
                            Label(run.headline, systemImage: "exclamationmark.triangle")
                                .font(.headline).foregroundStyle(.orange)
                        }
                        ForEach(Array(run.paragraphs.enumerated()), id: \.offset) { index, line in
                            MarkdownText(text: line)
                                .font(index == 0 && run.outcome == "started" ? .headline : .body)
                        }
                        Text(run.timeLine()).font(.caption).foregroundStyle(.secondary)
                    } else if let problem {
                        ContentUnavailableView(reaching ? "Connecting to the Mac…" : "Could not load the run",
                                               systemImage: "wifi.exclamationmark", description: Text(problem))
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle(route.title ?? "Routine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if route.agent != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Open chat", action: openChat).accessibilityIdentifier("routine-run-open-chat")
                    }
                }
            }
            .task { await load() }
        }
        .accessibilityIdentifier("routine-run-sheet")
    }

    /// Asks until the Mac answers: a notification is often tapped before the
    /// phone has reached the Mac, and the run is there once it has.
    private func load() async {
        while !Task.isCancelled {
            let found = await Self.find(route, client: client)
            run = found.run
            problem = found.problem
            reaching = found.unreachable
            guard found.unreachable else { return }
            try? await Task.sleep(for: AgentsViewModel.fallbackInterval)
        }
    }

    /// What asking the Mac for a run came to; `unreachable` when the Mac did
    /// not answer at all, which asking again can change.
    struct Lookup: Equatable {
        var run: RoutineRun?
        var problem: String?
        var unreachable = false
    }

    /// The run a notification names, out of its routine's newest firings.
    static func find(_ route: PushRoute, client: ControlClient) async -> Lookup {
        guard let routine = route.routine, let id = route.run else { return Lookup(problem: "The notification names no run.") }
        let path = client.query("/v1/routines/runs", [("routine", routine), ("limit", "20")])
        do {
            let reply = try await client.get(path, as: RoutineRunsReply.self)
            guard let run = reply.runs?.first(where: { $0.id == id }) else {
                return Lookup(problem: "The Mac no longer has this run among the routine's newest.")
            }
            return Lookup(run: run)
        } catch {
            return Lookup(problem: error.localizedDescription, unreachable: isUnreachable(error))
        }
    }

    /// Whether a failure means the Mac did not answer: no connection, or the
    /// forwarder answering for an app that is not up yet.
    static func isUnreachable(_ error: Error) -> Bool {
        if case ControlClient.ClientError.http(let code, _) = error { return (502...504).contains(code) }
        return error is URLError
    }
}
