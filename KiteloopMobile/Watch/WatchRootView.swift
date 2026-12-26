import SwiftUI

/// The watch's one screen: who to send to, the message — dictated, scribbled
/// or typed, as watchOS offers for any text field — and how it went.
struct WatchRootView: View {
    @Bindable var model: WatchModel

    var body: some View {
        NavigationStack {
            if model.context.hasAgents {
                compose
            } else {
                ContentUnavailableView("Open Kiteloop on your iPhone",
                                       systemImage: "iphone.and.arrow.forward",
                                       description: Text("The watch learns your Mac and its agents from the phone app."))
            }
        }
    }

    private var compose: some View {
        List {
            Picker("To", selection: $model.agent) {
                ForEach(model.context.agents) { Text($0.name).tag($0.id) }
            }
            .accessibilityIdentifier("watch-agent")
            TextField("Message", text: $model.draft)
                .onSubmit { Task { await model.send() } }
                .accessibilityIdentifier("watch-message")
            Button {
                Task { await model.send() }
            } label: {
                Label("Send", systemImage: "paperplane.fill")
            }
            .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.phase == .sending)
            .accessibilityIdentifier("watch-send")
            status
        }
        .navigationTitle(model.context.project)
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .idle: EmptyView()
        case .sending: ProgressView()
        case .done(let line): Text(line).font(.footnote).foregroundStyle(.green)
        case .failed(let why): Text(why).font(.footnote).foregroundStyle(.red)
        }
    }
}
