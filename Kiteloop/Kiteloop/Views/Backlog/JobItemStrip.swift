import KiteloopCore
import SwiftUI

/// The line under a `flow:job` item's row: the job running, with its elapsed
/// time and last log lines and a Cancel; a ready job's Start, and what it
/// waits for; or how its last run ended.
struct JobItemStrip: View {
    let item: BacklogItem
    let runner: JobRunner
    /// Indented under a Backlog row's title; flush on the item page and in
    /// the Autopilot panel, which give it a heading of their own.
    var inset = true
    @State private var refusal: String?
    @State private var acting = false

    private var state: JobState? { runner.states[item.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
            if let state, !state.phase.isFinished {
                running(state)
            } else if item.status == .ready {
                waiting
            } else if let state {
                ended(state)
            }
            if let refusal {
                Text(refusal).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.leading, inset ? KiteloopTokens.Spacing.lg + 22 : 0)
        .padding(.trailing, inset ? KiteloopTokens.Spacing.lg : 0)
        .padding(.bottom, inset ? KiteloopTokens.Spacing.sm : 0)
    }

    private func running(_ state: JobState) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: KiteloopTokens.Spacing.sm) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label("\(state.phase == .verifying ? "verifying" : "running") \(JobSupervision.duration(Int(state.elapsed(now: context.date)))) · \(state.slotOrLong.rawValue)",
                          systemImage: "terminal")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.blue)
                }
                Text(state.command).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                if state.phase == .running {
                    Button("Cancel") { act { await runner.cancel(itemID: item.id, by: "app") } }
                        .controlSize(.small)
                        .disabled(acting)
                        .accessibilityIdentifier("job-cancel")
                }
            }
            if let tail = runner.tails[item.id], !tail.isEmpty {
                Text(tail.suffix(4).joined(separator: "\n"))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
        }
    }

    private var waiting: some View {
        HStack(spacing: KiteloopTokens.Spacing.sm) {
            Label(runner.waitingReason(for: item) ?? "job", systemImage: "terminal")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            Button("Start Job") { act { await runner.start(itemID: item.id, by: "app") } }
                .controlSize(.small)
                .disabled(acting || runner.occupant(for: item) != nil)
                .help("Runs the `run:` command committed in the item's detail file, at the project root.")
                .accessibilityIdentifier("job-start")
        }
    }

    private func ended(_ state: JobState) -> some View {
        Label("job \(state.phase.rawValue) after \(JobSupervision.duration(Int(state.elapsed(now: Date()))))"
              + (state.reason.map { " — \($0)" } ?? ""),
              systemImage: "terminal")
            .font(.caption)
            .foregroundStyle(state.phase == .succeeded ? Color.secondary : Color.orange)
            .lineLimit(2)
    }

    private func act(_ work: @escaping () async -> Result<JobState, JobRepository.Refusal>) {
        acting = true
        refusal = nil
        Task {
            if case .failure(let reason) = await work() { refusal = reason.description }
            acting = false
        }
    }
}
