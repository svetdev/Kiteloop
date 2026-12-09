import KiteloopCore
import SwiftUI

/// A project's Outcomes page, beside its Backlog: what the project exists to
/// deliver, grouped by kind, the proposals waiting on the person, and the
/// latest changes.
struct OutcomesView: View {
    let model: OutcomesViewModel

    var body: some View {
        Group {
            if model.hasLoaded && model.outcomes.isEmpty && model.lastError == nil {
                emptyState
            } else {
                page
            }
        }
        .onAppear { model.start() }
    }

    private var page: some View {
        ScrollView {
            HStack(alignment: .top, spacing: KiteloopTokens.Spacing.xl) {
                VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xl) {
                    header
                    if let error = model.lastError {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
                    }
                    ForEach(OutcomeKind.allCases, id: \.self) { kindSection($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                sidebar.frame(width: 280)
            }
            .padding(KiteloopTokens.Spacing.xl)
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.md) {
            Text("Outcomes").font(.title2.weight(.semibold))
            if let goal = model.goal { Text(goal).font(.callout).foregroundStyle(.secondary) }
            HStack(spacing: KiteloopTokens.Spacing.md) {
                ForEach(model.statusCounts, id: \.status) { entry in
                    HStack(spacing: KiteloopTokens.Spacing.sm) {
                        Text("\(entry.count)").font(.callout.monospacedDigit().weight(.semibold))
                        OutcomeStatusChip(status: entry.status)
                    }
                }
            }
        }
    }

    // MARK: - By kind

    @ViewBuilder
    private func kindSection(_ kind: OutcomeKind) -> some View {
        let outcomes = model.outcomes(of: kind)
        if !outcomes.isEmpty {
            VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.md) {
                Text(Self.heading(kind)).font(.headline).foregroundStyle(.secondary)
                kindContent(kind, outcomes)
            }
        }
    }

    @ViewBuilder
    private func kindContent(_ kind: OutcomeKind, _ outcomes: [Outcome]) -> some View {
        switch kind {
        case .hypothesis: ForEach(outcomes, id: \.id) { HypothesisCard(outcome: $0, model: model) }
        case .deliverable: ForEach(outcomes, id: \.id) { DeliverableCard(outcome: $0, model: model) }
        case .testCase: TestCaseGrid(outcomes: outcomes, model: model)
        case .metric: ForEach(outcomes, id: \.id) { MetricCard(outcome: $0, model: model) }
        }
    }

    static func heading(_ kind: OutcomeKind) -> String {
        switch kind {
        case .hypothesis: return "Hypotheses"
        case .deliverable: return "Deliverables"
        case .testCase: return "Test cases"
        case .metric: return "Metrics"
        }
    }

    // MARK: - Proposals and history

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xl) {
            OutcomeProposalsList(model: model)
            OutcomeHistoryList(entries: model.history)
        }
    }

    // MARK: - Empty

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No outcomes yet", systemImage: "target")
        } description: {
            Text("""
            Outcomes are what this project exists to deliver — hypotheses, deliverables, test cases and \
            metrics — with backlog items rolling up into them. Agents and scripts create them with \
            POST /v1/outcomes on the control API, and post evidence with POST /v1/outcomes/evidence.
            """)
        }
        .onAppear { model.start() }
    }
}

/// The proposals waiting on the person, each with its answer buttons.
struct OutcomeProposalsList: View {
    let model: OutcomesViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.md) {
            Text("Waiting on you").font(.headline)
            if model.proposals.isEmpty {
                Text("No proposals pending.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.proposals, id: \.id) { proposalRow($0) }
        }
    }

    private func proposalRow(_ proposal: OutcomeProposal) -> some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.sm) {
            Text(model.title(of: proposal.outcome)).font(.callout.weight(.medium))
            HStack(spacing: KiteloopTokens.Spacing.sm) {
                Text("move to").font(.caption).foregroundStyle(.secondary)
                OutcomeStatusChip(status: proposal.status)
            }
            Text(proposal.reason).font(.caption)
            Text(Self.origin(proposal)).font(.caption2).foregroundStyle(.secondary)
            HStack {
                Button("Approve") { model.answer(proposal, approve: true) }.buttonStyle(.borderedProminent)
                Button("Reject") { model.answer(proposal, approve: false) }
            }
            .controlSize(.small)
        }
        .padding(KiteloopTokens.Spacing.md)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: KiteloopTokens.Radius.md))
    }

    /// Who filed it, from which run, and on what evidence.
    static func origin(_ proposal: OutcomeProposal) -> String {
        var parts = ["by \(proposal.by)"]
        if let run = proposal.run { parts.append("run \(run)") }
        if let item = proposal.item { parts.append("item \(item)") }
        if !proposal.files.isEmpty { parts.append(proposal.files.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

/// The latest changes, newest first.
struct OutcomeHistoryList: View {
    let entries: [OutcomeHistoryEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.sm) {
            Text("Recent changes").font(.headline)
            if entries.isEmpty { Text("Nothing yet.").font(.callout).foregroundStyle(.secondary) }
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                VStack(alignment: .leading, spacing: 0) {
                    Text(Self.line(entry)).font(.caption)
                    Text(entry.at.formatted(.relative(presentation: .named))).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// "captions-render: notVerified → partial (control)".
    static func line(_ entry: OutcomeHistoryEntry) -> String {
        var text = "\(entry.outcome): \(entry.event.rawValue)"
        if let from = entry.from, let to = entry.to { text = "\(entry.outcome): \(from) → \(to)" }
        if let by = entry.by { text += " (\(by))" }
        if let reason = entry.reason { text += " — \(reason)" }
        return text
    }
}

#Preview("Outcomes") {
    OutcomesView(model: OutcomesPreviewData.model())
        .frame(width: 1000, height: 800)
}

/// A neutral sample project for the preview.
enum OutcomesPreviewData {
    @MainActor
    static func model() -> OutcomesViewModel {
        var book = OutcomeBook()
        do {
            try fill(&book, now: Date())
        } catch {
            assertionFailure("Preview outcomes did not build: \(error)")
        }
        return OutcomesViewModel(preview: book, history: Array(book.history.reversed()),
                                 goal: "A player that starts fast and plays anywhere")
    }

    private static var samples: [[String: Any]] { [
        ["kind": "hypothesis", "title": "Preloading cuts startup", "claim": "Preloading the manifest cuts startup time",
         "positiveWhen": "p50 startup drops 20% over a week"],
        ["kind": "deliverable", "title": "Offline playback", "definitionOfDone": "Downloads play with no network",
         "due": "2027-03-01", "steps": [["title": "Download manager", "states": ["ios": "done", "android": "doing"]]]],
        ["kind": "test-case", "title": "Captions render", "scenario": "Turn captions on", "axes": ["platform": ["ios", "android"]]],
        ["kind": "metric", "title": "Startup time", "unit": "ms", "start": 900, "target": 600, "direction": "down"]
    ] }

    private static func fill(_ book: inout OutcomeBook, now: Date) throws {
        for fields in samples { _ = try book.create(OutcomeFields(fields), by: "preview", at: now) }
        for value in [880, 790, 720] {
            _ = try book.addEvidence("startup-time", OutcomeFields(["method": "automated", "value": value]), by: "ci", at: now)
        }
        _ = try book.addEvidence("captions-render", OutcomeFields(["method": "manual", "cell": ["platform": "ios"], "result": "pass"]),
                                 by: "preview", at: now)
        _ = try book.fileProposal(OutcomeFields(["outcome": "preloading-cuts-startup", "status": "measuring",
                                                 "reason": "Instrumentation shipped", "run": "run-12"]), by: "Builder", at: now)
    }
}
