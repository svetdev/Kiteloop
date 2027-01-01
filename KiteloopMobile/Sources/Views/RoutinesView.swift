import SwiftUI

/// The project's Routines row leads here.
struct RoutinesRoute: Hashable {
    let project: String
}

/// A row of the list leads to that routine's page. Its own type, since the
/// stack it is pushed on already gives a bare string to the queue.
struct RoutineDetailRoute: Hashable {
    let id: String
}

/// A project's routines: what each sends and to whom, what fires it, when it
/// next runs and how it last went. A tap opens one, where it is armed,
/// disarmed or sent now. Pushed from a project's screen, so it owns no stack.
struct RoutinesView: View {
    @Bindable var connection: ConnectionStore
    let project: String
    @State private var model = RoutinesViewModel()
    @State private var making = false

    private var client: ControlClient { ControlClient(baseURL: connection.baseURL, token: connection.token) }

    var body: some View {
        VStack(spacing: 0) {
            RefreshStatusBar(state: model.freshness) { Task { await model.refresh(client) } }
            Divider()
            List {
                if model.routines.isEmpty, model.freshness.lastSuccess != nil {
                    ContentUnavailableView("No routines", systemImage: "clock.arrow.2.circlepath",
                                           description: Text("Tap + to make one, or make it on the Mac on \(project)'s Routines page."))
                }
                if !model.digest.isEmpty {
                    NavigationLink(value: RoutineDigestRoute(project: project)) {
                        Label(Self.digestLine(model.digest), systemImage: "tray.full")
                    }
                    .accessibilityIdentifier("routines-digest")
                }
                ForEach(model.routines) { routine in
                    NavigationLink(value: RoutineDetailRoute(id: routine.id)) { RoutineRow(routine: routine) }
                        .accessibilityIdentifier("routine-\(routine.id)")
                }
            }
            .refreshable { await model.refresh(client) }
        }
        .navigationTitle("Routines — \(project)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { making = true } label: { Label("New routine", systemImage: "plus") }
                    .accessibilityIdentifier("routines-new")
            }
        }
        .sheet(isPresented: $making) { RoutineEditView(model: model, client: client, id: nil) }
        .closesOnRoute($making)
        .navigationDestination(for: RoutineDetailRoute.self) { route in
            RoutineDetailView(model: model, client: client, id: route.id)
        }
        .navigationDestination(for: RoutineDigestRoute.self) { _ in
            RoutineDigestView(model: model, client: client)
        }
        .task {
            model.project = project
            while !Task.isCancelled {
                await model.refresh(client)
                await model.loadDigest(client)
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    /// The Digest row: how many replies wait for the next one, or that the
    /// last has been delivered.
    static func digestLine(_ digest: RoutineDigestPage) -> String {
        switch digest.waiting.count {
        case 0: "Digest — delivered"
        case 1: "Digest — 1 reply waiting"
        default: "Digest — \(digest.waiting.count) replies waiting"
        }
    }
}

/// One routine in the list: its name, what fires it, and where it stands.
struct RoutineRow: View {
    let routine: RoutineInfo

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: routine.isArmed ? "clock.badge.checkmark" : "clock")
                .foregroundStyle(routine.isArmed ? .green : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(routine.title).font(.callout)
                Text(routine.triggerLine).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                Text(routine.nextLine()).font(.caption2).foregroundStyle(routine.isArmed ? .primary : .secondary)
                if let last = routine.lastRun {
                    Text("Last: \(last.headline.lowercased())")
                        .font(.caption2)
                        .foregroundStyle(last.outcome == "refused" ? .orange : .secondary)
                }
            }
        }
    }
}

/// One routine: the switch that arms it, Run now and Rehearse, when its runs
/// are announced, the follow-ups its agent set, what it sends, and its last
/// firings.
struct RoutineDetailView: View {
    let model: RoutinesViewModel
    let client: ControlClient
    let id: String
    @State private var confirmingRun = false
    @State private var showsRehearsal = false
    @State private var editing = false

    var body: some View {
        List {
            if let routine = model.routine(id) {
                notices
                controls(routine)
                RoutineNotifySection(routine: routine, isBusy: model.acting == id) { choice in
                    Task {
                        await model.setNotify(client, routine, to: choice)
                        await model.refresh(client)
                    }
                }
                if let followUps = routine.followUps, !followUps.isEmpty {
                    RoutineFollowUpsSection(followUps: followUps, isBusy: model.acting == id) { followUp in
                        Task { await model.cancelFollowUp(client, routine, followUp) }
                    }
                }
                facts(routine)
                if let prompt = routine.prompt {
                    Section("Prompt") { Text(prompt).font(.callout).textSelection(.enabled) }
                }
                if let precheck = routine.precheck {
                    Section("Check before the turn") {
                        Text(precheck).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }
                runsSection
            } else {
                ContentUnavailableView("This routine is gone", systemImage: "clock.badge.xmark",
                                       description: Text("It was deleted on the Mac, or moved to another project."))
            }
        }
        .navigationTitle(model.routine(id)?.title ?? id)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { editing = true }.accessibilityIdentifier("routine-edit")
            }
        }
        .sheet(isPresented: $editing) { RoutineEditView(model: model, client: client, id: id) }
        .closesOnRoute($editing)
        .closesOnRoute($showsRehearsal)
        .sheet(isPresented: $showsRehearsal) {
            if let rehearsal = model.rehearsal {
                RoutineRehearsalSheet(title: model.routine(id)?.title ?? id, rehearsal: rehearsal)
            }
        }
        .refreshable { await reload() }
        .task {
            model.runs = []
            while !Task.isCancelled {
                await model.loadRuns(client, routine: id)
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func reload() async {
        await model.refresh(client)
        await model.loadRuns(client, routine: id)
    }

    @ViewBuilder
    private var notices: some View {
        if let error = model.error {
            Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red)
        }
        if let note = model.confirmation {
            Label(note, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
        }
    }

    private func controls(_ routine: RoutineInfo) -> some View {
        Section {
            Toggle("Armed", isOn: Binding(get: { routine.isArmed }, set: { armed in
                Task {
                    await model.setArmed(client, routine, armed: armed)
                    await model.refresh(client)
                }
            }))
            .disabled(model.acting == id)
            .accessibilityIdentifier("routine-armed")
            Button {
                confirmingRun = true
            } label: {
                Label("Run now", systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.acting == id)
            .accessibilityIdentifier("routine-run-now")
            .confirmationDialog("Send this prompt to \(routine.agent ?? "its agent") now?",
                                isPresented: $confirmingRun, titleVisibility: .visible) {
                Button("Run now") { Task { await model.runNow(client, routine) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It runs whether or not the routine is armed, and its budget does not stop it.")
            }
            Button {
                Task {
                    await model.rehearse(client, routine)
                    showsRehearsal = model.rehearsal != nil
                }
            } label: {
                Label("Rehearse", systemImage: "eye").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(model.acting == id)
            .accessibilityIdentifier("routine-rehearse")
        } footer: {
            Text(routine.isArmed ? routine.nextLine() : "Off: it fires only when you run it.")
        }
    }

    private func facts(_ routine: RoutineInfo) -> some View {
        Section {
            LabeledContent("Fires", value: routine.triggerLine)
            LabeledContent("Agent", value: routine.agent ?? "—")
            LabeledContent("Chat", value: routine.conversation == "fresh" ? "A new chat each run" : "The agent's open chat")
            if let budget = routine.budgetLine { LabeledContent("Budget", value: budget) }
        }
    }

    private var runsSection: some View {
        Section("Recent runs") {
            if model.runs.isEmpty {
                Text("It has not fired yet.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.runs) { run in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(run.headline).font(.callout)
                        if run.isRunning { ProgressView().controlSize(.mini) }
                    }
                    if let detail = run.detail {
                        Text(detail).font(.caption).foregroundStyle(run.outcome == "refused" ? .orange : .secondary)
                    }
                    if let digest = run.digestLine {
                        Text(digest).font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(run.timeLine()).font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }
}
