import SwiftUI

/// What the Mac told you, newest first: a routine's reply, or what a script
/// said. A push that was missed is still here, and an alarm waits here until
/// it is acknowledged.
struct InboxView: View {
    let model: NoticesViewModel
    let client: ControlClient
    /// The notice a tapped notification asked for.
    @Binding var opened: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                RefreshStatusBar(state: model.freshness) { Task { await model.refresh(client) } }
                Divider()
                List {
                    if model.notices.isEmpty, model.freshness.lastSuccess != nil {
                        ContentUnavailableView("Nothing yet", systemImage: "tray",
                                               description: Text("What your routines report and what scripts send through the Mac appear here."))
                    }
                    if let error = model.error {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.caption)
                    }
                    ForEach(model.notices) { notice in
                        Button { opened = notice.id } label: { NoticeRow(notice: notice) }
                            .buttonStyle(.plain)
                            .swipeActions { acknowledge(notice) }
                            .accessibilityIdentifier("notice-\(notice.id)")
                    }
                }
                .refreshable { await model.refresh(client) }
            }
            .navigationTitle("Inbox")
            .sheet(isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } })) {
                if let id = opened { NoticeSheet(model: model, client: client, id: id) }
            }
        }
    }

    @ViewBuilder
    private func acknowledge(_ notice: NoticeInfo) -> some View {
        if notice.isWaiting {
            Button("Acknowledge") { Task { await model.acknowledge(client, notice.id) } }.tint(.green)
        }
    }
}

/// A notice read in full: what a script or an agent sent that is longer than
/// its row shows, for a page that has the notice and no inbox behind it.
struct NoticeTextSheet: View {
    let notice: NoticeInfo
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(notice.text ?? "").font(.callout).textSelection(.enabled)
                    Text(notice.byline()).font(.caption2).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle(notice.title ?? "Notice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// One notice in the list.
struct NoticeRow: View {
    let notice: NoticeInfo

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: Self.symbol(for: notice))
                .foregroundStyle(notice.isWaiting ? .red : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if notice.isUnread {
                        Circle().fill(.blue).frame(width: 8, height: 8).accessibilityLabel("Unread")
                    }
                    Text(notice.title ?? "Notice")
                        .font(.callout.weight(notice.isWaiting || notice.isUnread ? .semibold : .regular))
                }
                if !notice.firstLine.isEmpty {
                    Text(notice.firstLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(notice.byline()).font(.caption2).foregroundStyle(.tertiary)
                if let alarm = notice.alarmLine() {
                    Text(alarm).font(.caption2).foregroundStyle(notice.isWaiting ? .red : .secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    static func symbol(for notice: NoticeInfo) -> String {
        if notice.isWaiting { return "bell.badge.fill" }
        if notice.isAlarm { return "bell.slash" }
        return notice.routine != nil ? "clock.arrow.2.circlepath" : "bell"
    }
}

/// One notice in full: everything it says, its link, where its push went,
/// and for an alarm the button that says it has been seen.
struct NoticeSheet: View {
    let model: NoticesViewModel
    let client: ControlClient
    let id: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let notice = model.notice(id) {
                        content(notice)
                    } else if model.freshness.problem != nil {
                        ContentUnavailableView("Connecting to the Mac…", systemImage: "wifi.exclamationmark")
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle(model.notice(id)?.title ?? "Notice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            // A notification is often tapped before the list has this notice.
            .task {
                await model.markOpened(client, id)
                while !Task.isCancelled, model.notice(id) == nil {
                    await model.refresh(client)
                    try? await Task.sleep(for: AgentsViewModel.fallbackInterval)
                }
            }
        }
        .accessibilityIdentifier("notice-sheet")
    }

    @ViewBuilder
    private func content(_ notice: NoticeInfo) -> some View {
        if notice.isWaiting {
            Button {
                Task { await model.acknowledge(client, notice.id) }
            } label: {
                Label("Acknowledge", systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(model.acting == notice.id)
            .accessibilityIdentifier("notice-acknowledge")
        }
        ForEach(Array((notice.text ?? "").split(separator: "\n").map(String.init).enumerated()), id: \.offset) { _, line in
            MarkdownText(text: line)
        }
        if let link = notice.link { Link(link.absoluteString, destination: link).font(.callout) }
        Text(notice.byline()).font(.caption).foregroundStyle(.secondary)
        if let alarm = notice.alarmLine() { Text(alarm).font(.caption).foregroundStyle(.secondary) }
        if let told = notice.told { Text("Push: \(told)").font(.caption2).foregroundStyle(.tertiary) }
    }
}
