import SwiftUI

/// Hires an agent into a project: its name, its model, and what it is for.
struct HireAgentSheet: View {
    let project: String
    /// Sends the hire; the Mac's reason when it refused it, nil when it took it.
    let hire: (AgentHire) async -> String?
    @State private var draft = AgentHire()
    @State private var sending = false
    @State private var refusal: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $draft.name).accessibilityIdentifier("hire-name")
                    Picker("Model", selection: $draft.model) {
                        ForEach(AgentHire.models, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .accessibilityIdentifier("hire-model")
                } footer: {
                    Text("Joins \(project) on the Mac.")
                }
                Section {
                    TextEditor(text: $draft.prompt).frame(minHeight: 110).accessibilityIdentifier("hire-prompt")
                } header: {
                    Text("What it is for")
                } footer: {
                    Text("Its standing instructions. Left empty, it takes the built-in developer prompt.")
                }
                if let refusal {
                    Text(refusal).font(.caption).foregroundStyle(.red)
                }
            }
            .navigationTitle("Hire an agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Hire") { Task { await send() } }
                        .disabled(!draft.isReady || sending)
                        .accessibilityIdentifier("hire-send")
                }
            }
        }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        refusal = await hire(draft)
        if refusal == nil { dismiss() }
    }
}
