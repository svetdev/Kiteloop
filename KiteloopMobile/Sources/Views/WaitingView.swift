import SwiftUI

/// What is waiting on you, across every project: the Mac's own list, longest
/// wait first, then the memory proposals. A row with a screen of its own —
/// an agent's card, an item at its gate — opens it; a settings change and a
/// memory proposal are answered where they are read.
struct WaitingView: View {
    let model: WaitingViewModel
    let client: ControlClient
    /// Opens a row's own page, through the router.
    let open: (PushRoute) -> Void
    @State private var now = Date()
    @State private var showsQuiet = false

    private func rows(_ rows: [AttentionRow]) -> some View {
        ForEach(rows) { row in WaitingRow(row: row, now: now, model: model, client: client, open: open) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                RefreshStatusBar(state: model.freshness) { Task { await model.refresh(client) } }
                Divider()
                List {
                    notes
                    if model.count == 0, model.freshness.lastSuccess != nil {
                        ContentUnavailableView("Nothing is waiting on you", systemImage: "checkmark.circle",
                                               description: Text("Alarms, questions, permissions, gates, to-dos and memory proposals from every project show up here."))
                    }
                    if !model.asking.isEmpty {
                        Section("Waiting on you") { rows(model.asking) }
                    }
                    if !model.proposals.isEmpty {
                        Section {
                            ForEach(model.proposals) { ProposalRow(pending: $0, model: model, client: client) }
                        } header: {
                            Text("Memory proposals")
                        } footer: {
                            Text("What an agent wants to remember, or the librarian wants tidied. Nothing changes until you say yes.")
                        }
                    }
                    if !model.quiet.isEmpty {
                        Section {
                            DisclosureGroup("Gone quiet (\(model.quiet.count))", isExpanded: $showsQuiet) { rows(model.quiet) }
                        } footer: {
                            Text("Open items nothing has touched in a while. Nothing is held up on them.")
                        }
                    }
                }
                .refreshable { await model.refresh(client) }
            }
            .navigationTitle("Waiting")
            .onAppear { now = Date() }
            .onChange(of: model.freshness.lastSuccess) { now = Date() }
        }
    }

    @ViewBuilder
    private var notes: some View {
        if let error = model.error {
            Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red)
        }
        if let note = model.confirmation {
            Label(note, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
        }
    }
}

/// One waiting thing: what kind, on which project, for how long — and either
/// a tap through to its screen or, for a settings change, the two answers.
struct WaitingRow: View {
    let row: AttentionRow
    let now: Date
    let model: WaitingViewModel
    let client: ControlClient
    let open: (PushRoute) -> Void
    /// Run after an answer given on the row has been sent, for a screen
    /// that holds the row in a list of its own.
    var answered: () async -> Void = {}
    @State private var confirming = false

    var body: some View {
        if let route = row.route {
            Button { open(route) } label: { summary }
                .accessibilityIdentifier("waiting-row-\(row.waitingKind.rawValue)")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                summary
                if row.changeID != nil { answers }
                if row.alarmID != nil {
                    Button("Acknowledge") { Task { await model.clear(client, row); await answered() } }
                        .buttonStyle(.borderedProminent).tint(.red)
                        .accessibilityIdentifier("waiting-alarm-acknowledge")
                }
                if row.todoID != nil {
                    Button("Mark done") { Task { await model.clear(client, row); await answered() } }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("waiting-todo-done")
                }
            }
        }
    }

    private var summary: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: row.waitingKind.symbol).foregroundStyle(.tint).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title ?? row.waitingKind.label).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                if let detail = row.gateRefusal ?? row.detail, !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                }
                Text(WaitingRow.caption(row, now: now)).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var answers: some View {
        HStack {
            Button("Decline", role: .destructive) { Task { await model.answer(client, change: row, approve: false); await answered() } }
                .buttonStyle(.bordered)
            Spacer()
            Button("Approve…") { confirming = true }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("waiting-change-approve")
        }
        .confirmationDialog("Apply this change on the Mac?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Approve and apply") { Task { await model.answer(client, change: row, approve: true); await answered() } }
        } message: {
            Text(row.detail ?? row.title ?? "")
        }
    }

    /// The line under a row: its kind, its project, who asked, how long.
    static func caption(_ row: AttentionRow, now: Date) -> String {
        var parts = [row.waitingKind.label]
        if !row.projectName.isEmpty { parts.append(row.projectName) }
        if let caller = row.caller, !caller.isEmpty { parts.append("asked by \(caller)") }
        parts.append(WaitingAge.line(since: row.waitingSince, now: now))
        return parts.joined(separator: " · ")
    }
}

/// One memory proposal: what yes would do, the text, why, and the two answers.
private struct ProposalRow: View {
    let pending: PendingProposal
    let model: WaitingViewModel
    let client: ControlClient

    var body: some View {
        let proposal = pending.proposal
        VStack(alignment: .leading, spacing: 6) {
            Label(proposal.effect, systemImage: proposal.removes ? "trash" : "brain")
                .font(.subheadline.weight(.semibold))
            if let content = proposal.content, !content.isEmpty { Text(content).font(.callout) }
            ForEach([proposal.rationale, proposal.evidence].compactMap { $0 }.filter { !$0.isEmpty }, id: \.self) { why in
                Text(why).font(.caption).foregroundStyle(.secondary)
            }
            Text("\(proposal.proposer) · \(pending.project)").font(.caption2).foregroundStyle(.secondary)
            HStack {
                Button("Reject") { Task { await model.answer(client, proposal: pending, approve: false) } }
                    .buttonStyle(.bordered)
                Spacer()
                Button(proposal.removes ? "Approve removal" : "Approve") {
                    Task { await model.answer(client, proposal: pending, approve: true) }
                }
                .buttonStyle(.borderedProminent)
                .tint(proposal.removes ? .red : .accentColor)
                .accessibilityIdentifier("waiting-proposal-approve")
            }
        }
        .padding(.vertical, 2)
    }
}
