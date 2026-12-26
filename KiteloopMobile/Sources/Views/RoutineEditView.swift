import SwiftUI

/// Makes a routine, or changes one, from the phone: its name, agent and
/// prompt, a daily time and days, when to be told and how urgently. What the
/// form has no field for stays as the Mac has it.
struct RoutineEditView: View {
    let model: RoutinesViewModel
    let client: ControlClient
    /// The routine being changed; nil for a new one.
    let id: String?
    @State private var edit = RoutineEdit()
    @State private var agents: [String] = []
    @State private var loaded = false
    @State private var saving = false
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
                Text(id.flatMap(model.routine)?.triggerLine ?? "Its trigger is not a daily time.")
                Text("Changed on the Mac, on the project's Routines page.").font(.caption).foregroundStyle(.secondary)
            }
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
        if let id, let listed = await model.listedBody(client, id) {
            edit = RoutineEdit(listed: listed)
        } else if edit.agent.isEmpty {
            edit.agent = agents.first ?? ""
        }
        loaded = true
    }

    private func save() async {
        saving = true
        defer { saving = false }
        if await model.save(client, edit, id: id) { dismiss() }
    }
}
