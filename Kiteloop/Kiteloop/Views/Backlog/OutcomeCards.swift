import Charts
import KiteloopCore
import SwiftUI

/// How a status reads: a word and a tone. The word is always shown — the
/// colour only repeats it.
enum OutcomeStatusStyle {
    enum Tone { case good, bad, warning, active, neutral }

    static func tone(_ status: String) -> Tone {
        switch status {
        case "supported", "shipped", "passing", "met", "onTrack": return .good
        case "refuted", "failing", "regressed": return .bad
        case "atRisk", "blocked", "stalled", "partial": return .warning
        case "measuring", "building": return .active
        default: return .neutral
        }
    }

    static func color(_ status: String) -> Color {
        switch tone(status) {
        case .good: return .green
        case .bad: return .red
        case .warning: return .orange
        case .active: return .blue
        case .neutral: return .secondary
        }
    }

    static func symbol(_ status: String) -> String {
        switch tone(status) {
        case .good: return "checkmark.circle.fill"
        case .bad: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .active: return "arrow.triangle.2.circlepath"
        case .neutral: return "circle.dashed"
        }
    }

    /// `atRisk` → "at risk", `notVerified` → "not verified".
    static func label(_ status: String) -> String {
        status.reduce(into: "") { text, character in
            text += character.isUppercase ? " " + character.lowercased() : String(character)
        }
    }
}

/// A status as a labelled chip.
struct OutcomeStatusChip: View {
    let status: String

    var body: some View {
        Label(OutcomeStatusStyle.label(status), systemImage: OutcomeStatusStyle.symbol(status))
            .font(.caption.weight(.semibold))
            .foregroundStyle(OutcomeStatusStyle.color(status))
            .padding(.horizontal, KiteloopTokens.Spacing.md)
            .padding(.vertical, KiteloopTokens.Spacing.xs)
            .background(OutcomeStatusStyle.color(status).opacity(KiteloopTokens.Opacity.medium), in: Capsule())
            .accessibilityLabel("Status: \(OutcomeStatusStyle.label(status))")
    }
}

/// The frame every outcome card shares: title, status, and what blocks it.
struct OutcomeCardFrame<Content: View>: View {
    let outcome: Outcome
    let status: String
    let blockedOn: [String]
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.md) {
            HStack(alignment: .firstTextBaseline) {
                Text(outcome.title).font(.headline)
                Spacer()
                OutcomeStatusChip(status: status)
            }
            if let detail = outcome.detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
            content()
            if !blockedOn.isEmpty {
                Label("Blocked on \(blockedOn.joined(separator: ", "))", systemImage: "lock.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(KiteloopTokens.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: KiteloopTokens.Radius.md))
    }
}

/// The backlog items serving an outcome, as counts.
struct OutcomeRollupLine: View {
    let rollup: OutcomeRollup

    var body: some View {
        if rollup.total > 0 {
            Text(parts.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var parts: [String] {
        var parts = ["\(rollup.total) item\(rollup.total == 1 ? "" : "s")", "\(rollup.done) done", "\(rollup.active) active"]
        if rollup.blocked > 0 { parts.append("\(rollup.blocked) blocked") }
        if rollup.missing > 0 { parts.append("\(rollup.missing) gone from the backlog") }
        return parts
    }
}

// MARK: - Hypothesis

struct HypothesisCard: View {
    let outcome: Outcome
    let model: OutcomesViewModel

    var body: some View {
        OutcomeCardFrame(outcome: outcome, status: model.status(of: outcome), blockedOn: model.blockedOn(outcome)) {
            Text(outcome.claim ?? "").font(.body)
            if let rule = outcome.positiveWhen {
                Text("Positive when: \(rule)").font(.callout).foregroundStyle(.secondary)
            }
            evidenceFiles
            OutcomeRollupLine(rollup: model.servedBy(outcome))
        }
    }

    @ViewBuilder
    private var evidenceFiles: some View {
        let files = outcome.evidence.flatMap(\.files)
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                ForEach(Array(Set(files)).sorted(), id: \.self) { file in
                    Label(file, systemImage: "doc.text").font(.caption.monospaced())
                }
            }
        }
    }
}

// MARK: - Deliverable

struct DeliverableCard: View {
    let outcome: Outcome
    let model: OutcomesViewModel

    var body: some View {
        OutcomeCardFrame(outcome: outcome, status: model.status(of: outcome), blockedOn: model.blockedOn(outcome)) {
            Text(outcome.definitionOfDone ?? "").font(.body)
            if let due = outcome.due { Text(Self.dueLine(due, now: Date())).font(.caption).foregroundStyle(.secondary) }
            ForEach(Array((outcome.steps ?? []).enumerated()), id: \.offset) { _, step in
                DeliverableStepRow(step: step)
            }
            OutcomeRollupLine(rollup: model.servedBy(outcome))
        }
    }

    /// "Due 2027-03-01 · 12 days left", or how long ago it fell due.
    static func dueLine(_ due: String, now: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = .current
        guard let date = formatter.date(from: due) else { return "Due \(due)" }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: date).day ?? 0
        let left = days >= 0 ? "\(days) day\(days == 1 ? "" : "s") left" : "\(-days) day\(days == -1 ? "" : "s") overdue"
        return "Due \(due) · \(left)"
    }
}

struct DeliverableStepRow: View {
    let step: DeliverableStep

    var body: some View {
        HStack(spacing: KiteloopTokens.Spacing.md) {
            Text(step.title).font(.callout)
            Spacer()
            if let state = step.state { stepChip(nil, state) }
            ForEach((step.states ?? [:]).sorted { $0.key < $1.key }, id: \.key) { axis, state in
                stepChip(axis, state)
            }
        }
    }

    private func stepChip(_ axis: String?, _ state: StepState) -> some View {
        Text([axis, state.rawValue].compactMap { $0 }.joined(separator: ": "))
            .font(.caption2.weight(.medium))
            .padding(.horizontal, KiteloopTokens.Spacing.sm)
            .background(Self.color(state).opacity(KiteloopTokens.Opacity.medium), in: Capsule())
            .foregroundStyle(Self.color(state))
    }

    private static func color(_ state: StepState) -> Color {
        switch state {
        case .done: return .green
        case .doing: return .blue
        case .blocked: return .orange
        case .todo: return .secondary
        }
    }
}

// MARK: - Metric

struct MetricCard: View {
    let outcome: Outcome
    let model: OutcomesViewModel

    private var readings: [OutcomeEvidence] { OutcomeStatus.readings(of: outcome) }

    var body: some View {
        OutcomeCardFrame(outcome: outcome, status: model.status(of: outcome), blockedOn: model.blockedOn(outcome)) {
            HStack(alignment: .firstTextBaseline, spacing: KiteloopTokens.Spacing.md) {
                Text(readings.last?.value.map(Self.number) ?? "—").font(.system(size: 28, weight: .semibold, design: .rounded))
                Text(outcome.unit ?? "").foregroundStyle(.secondary)
                Spacer()
                Text(rangeLine).font(.caption).foregroundStyle(.secondary)
            }
            if readings.count > 1 { chart }
            OutcomeRollupLine(rollup: model.servedBy(outcome))
        }
    }

    private var rangeLine: String {
        let start = outcome.start.map(Self.number) ?? "?"
        let target = outcome.target.map(Self.number) ?? "?"
        let way = outcome.direction == .up ? "higher is better" : "lower is better"
        return outcome.isGuard == true ? "must hold at \(target) · \(way)" : "\(start) → \(target) · \(way)"
    }

    private var chart: some View {
        Chart {
            ForEach(Array(readings.enumerated()), id: \.offset) { index, reading in
                LineMark(x: .value("Reading", index + 1), y: .value(outcome.unit ?? "Value", reading.value ?? 0))
                PointMark(x: .value("Reading", index + 1), y: .value(outcome.unit ?? "Value", reading.value ?? 0))
            }
            if let target = outcome.target {
                RuleMark(y: .value("Target", target))
                    .foregroundStyle(.green)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .annotation(position: .top, alignment: .leading) { Text("target").font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .frame(height: 90)
        .accessibilityLabel("Readings of \(outcome.title)")
    }

    static func number(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
    }
}

// MARK: - Test case

/// Test cases as a grid when they share one axis — one row per scenario, one
/// column per value — and as a list of cells otherwise.
struct TestCaseGrid: View {
    let outcomes: [Outcome]
    let model: OutcomesViewModel

    /// The one axis every test case here has, with every value any of them uses.
    private var sharedAxis: (name: String, values: [String])? {
        let names = Set(outcomes.compactMap { $0.axes?.keys.count == 1 ? $0.axes?.keys.first : nil })
        guard names.count == 1, let name = names.first, outcomes.allSatisfy({ $0.axes?.count == 1 }) else { return nil }
        var values: [String] = []
        for value in outcomes.flatMap({ $0.axes?[name] ?? [] }) where !values.contains(value) { values.append(value) }
        return (name, values)
    }

    var body: some View {
        if let axis = sharedAxis {
            grid(axis)
        } else {
            VStack(spacing: KiteloopTokens.Spacing.md) {
                ForEach(outcomes, id: \.id) { TestCaseCellList(outcome: $0, model: model) }
            }
        }
    }

    private func grid(_ axis: (name: String, values: [String])) -> some View {
        Grid(alignment: .leading, horizontalSpacing: KiteloopTokens.Spacing.lg, verticalSpacing: KiteloopTokens.Spacing.md) {
            GridRow {
                Text("Scenario").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(axis.values, id: \.self) { Text($0).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            }
            Divider()
            ForEach(outcomes, id: \.id) { outcome in
                GridRow {
                    TestCaseTitle(outcome: outcome, status: model.status(of: outcome))
                    ForEach(axis.values, id: \.self) { value in
                        TestCellView(cell: OutcomeStatus.cells(of: outcome).first { $0.cell[axis.name] == value })
                    }
                }
            }
        }
        .padding(KiteloopTokens.Spacing.lg)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: KiteloopTokens.Radius.md))
    }
}

struct TestCaseTitle: View {
    let outcome: Outcome
    let status: String

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
            Text(outcome.title).font(.callout.weight(.medium))
            OutcomeStatusChip(status: status)
        }
    }
}

/// One cell: its status, how the evidence was got, and when.
struct TestCellView: View {
    /// Nil where the test case has no such cell.
    let cell: OutcomeStatus.Cell?

    var body: some View {
        if let cell {
            VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                OutcomeStatusChip(status: cell.status.rawValue)
                if let evidence = cell.evidence {
                    Text("\(evidence.method.rawValue) · \(evidence.at.formatted(.relative(presentation: .named)))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        } else {
            Text("—").foregroundStyle(.tertiary).accessibilityLabel("Not a cell of this test case")
        }
    }
}

/// A test case whose axes do not line up with its neighbours': its cells as a list.
struct TestCaseCellList: View {
    let outcome: Outcome
    let model: OutcomesViewModel

    var body: some View {
        OutcomeCardFrame(outcome: outcome, status: model.status(of: outcome), blockedOn: model.blockedOn(outcome)) {
            Text(outcome.scenario ?? "").font(.callout)
            ForEach(Array(OutcomeStatus.cells(of: outcome).enumerated()), id: \.offset) { _, cell in
                HStack {
                    Text(cellName(cell.cell)).font(.caption.monospaced())
                    Spacer()
                    TestCellView(cell: cell)
                }
            }
        }
    }

    private func cellName(_ cell: [String: String]) -> String {
        cell.isEmpty ? "(one cell)" : cell.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
    }
}
