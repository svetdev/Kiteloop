import SwiftUI

/// Makes a routine, or changes one, from the phone: its name, agent and
/// prompt, a daily time and days, its check, when to be told and how
/// urgently. What the form has no field for stays as the Mac has it.
struct RoutineEditView: View {
    let model: RoutinesViewModel
    let client: ControlClient
    /// The routine being changed; nil for a new one.
    let id: String?
    @State private var edit = RoutineEdit()
    @State private var agents: [String] = []
    @State private var loaded = false
    /// True when the routine being edited could not be read from the Mac.
    @State private var unread = false
    @State private var saving = false
    /// The form as it was when it opened, to tell whether anything changed.
    @State private var original: RoutineEdit?
    private let router = AppRouter.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Routine") {
                    TextField("Name", text: $edit.name).accessibilityIdentifier("routine-edit-name")
                    Picker("Agent", selection: $edit.agent) {
                        ForEach(Self.agentChoices(agents, current: edit.agent), id: \.self) { Text($0).tag($0) }
                    }
                    .accessibilityIdentifier("routine-edit-agent")
                }
                Section("Prompt") {
                    TextEditor(text: $edit.prompt).frame(minHeight: 110).accessibilityIdentifier("routine-edit-prompt")
                }
                schedule
                checking
                telling
                Section {
                    Toggle("Armed", isOn: $edit.armed).accessibilityIdentifier("routine-edit-armed")
                }
                problems
            }
            .navigationTitle(id == nil ? "New routine" : "Edit routine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(!loaded || saving || !edit.problems.isEmpty)
                        .accessibilityIdentifier("routine-edit-save")
                }
            }
            .task { await load() }
            // A tap that leads elsewhere while the form has changes is held
            // by the router until the person says which they want.
            .onChange(of: edit) { router.hasUnsavedChanges = original.map { $0 != edit } ?? false }
            .onDisappear { router.hasUnsavedChanges = false }
            .confirmationDialog("Discard your changes to this routine?",
                                isPresented: Binding(get: { router.held != nil }, set: { if !$0 { router.stay() } }),
                                titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { router.discardAndGo() }
                Button("Keep editing", role: .cancel) { router.stay() }
            }
        }
    }

    @ViewBuilder private var schedule: some View {
        if edit.editsSchedule {
            Section("When") {
                DatePicker("At", selection: Self.time($edit.atMinute), displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier("routine-edit-at")
                HStack(spacing: 6) {
                    ForEach(RoutineEdit.dayNames, id: \.self) { day in
                        Button(day.prefix(2).capitalized) {
                            if edit.days.contains(day) { edit.days.remove(day) } else { edit.days.insert(day) }
                        }
                        .buttonStyle(.bordered)
                        .tint(edit.days.contains(day) ? .accentColor : .secondary)
                        .font(.caption)
                    }
                }
            }
        } else {
            Section("When") {
                Text(id.flatMap(model.routine)?.triggerLine ?? "Its trigger is not a time on days of the week.")
                Text("Changed on the Mac, on the project's Routines page.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The check that decides whether anything is sent, and what is.
    private var checking: some View {
        Section {
            TextField("Command (optional)", text: $edit.precheck, axis: .vertical)
                .font(.callout.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("routine-edit-check")
            if !edit.check.isEmpty || edit.sendsCheck {
                Toggle("Send what it prints as the message", isOn: $edit.sendsCheck)
                    .accessibilityIdentifier("routine-edit-send-check")
            }
            Toggle("Stay quiet after it speaks", isOn: Binding(get: { edit.quietFor > 0 },
                                                             set: { edit.quietFor = $0 ? 60 : 0 }))
            if edit.quietFor > 0 {
                Stepper("For \(edit.quietFor) min", value: $edit.quietFor, in: 15...1440, step: 15)
                    .accessibilityIdentifier("routine-edit-quiet-for")
            }
            Toggle("Start a new conversation each time", isOn: $edit.fresh)
                .accessibilityIdentifier("routine-edit-fresh")
        } header: {
            Text("Check")
        } footer: {
            Text("A command run on the Mac first. When it prints nothing, nothing is sent. Sent as the message, what it prints reaches you without waking the agent.")
        }
    }

    private var telling: some View {
        Section("Telling you") {
            Picker("Tell me", selection: $edit.notify) {
                ForEach(RoutineNotify.allCases) { Text($0.label).tag($0) }
            }
            Picker("Urgency", selection: $edit.urgency) {
                Text("Normal").tag("normal")
                Text("Time-sensitive").tag("time-sensitive")
                Text("Alarm").tag("alarm")
            }
            .accessibilityIdentifier("routine-edit-urgency")
            if edit.urgency == "alarm" {
                Toggle("Send it again until I acknowledge", isOn: $edit.reminds)
                if edit.reminds {
                    Stepper("Every \(edit.remindEvery) min", value: $edit.remindEvery, in: 1...120)
                    Stepper("Up to \(edit.remindTimes) times", value: $edit.remindTimes, in: 1...20)
                }
            }
        }
    }

    @ViewBuilder private var problems: some View {
        let found = edit.problems + (model.error.map { [$0] } ?? [])
        if unread {
            Section {
                Text("Could not read this routine from the Mac, so it is not shown and cannot be saved over.")
                    .font(.caption).foregroundStyle(.red)
                Button("Try again") { Task { await load() } }
            }
        }
        if loaded, !found.isEmpty {
            Section {
                ForEach(found, id: \.self) { Text($0).font(.caption).foregroundStyle(.red) }
            }
        }
    }

    /// The agents the picker offers: the project's, and the one the routine
    /// already names when the project no longer has it.
    static func agentChoices(_ names: [String], current: String) -> [String] {
        current.isEmpty || names.contains(current) ? names : names + [current]
    }

    /// A minute of the day as the date a picker edits.
    static func time(_ minute: Binding<Int>, calendar: Calendar = .current) -> Binding<Date> {
        Binding(
            get: { calendar.date(bySettingHour: minute.wrappedValue / 60, minute: minute.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
            set: { minute.wrappedValue = calendar.component(.hour, from: $0) * 60 + calendar.component(.minute, from: $0) })
    }

    private func load() async {
        agents = await model.agentNames(client)
        if let id {
            // An existing routine the Mac did not hand over is not opened as
            // a blank form: saving that would write defaults over it.
            guard let listed = await model.listedBody(client, id) else {
                unread = true
                return
            }
            edit = RoutineEdit(listed: listed)
        } else if edit.agent.isEmpty {
            edit.agent = agents.first ?? ""
        }
        unread = false
        loaded = true
        original = edit
    }

    private func save() async {
        saving = true
        defer { saving = false }
        if await model.save(client, edit, id: id) { dismiss() }
    }
}
