import KiteloopCore
import SwiftUI

/// One node of the run in flight, as a row of the Autopilot page's trace: the
/// dot that ties it to its neighbours, which node and which agent, how long it
/// has run, and how it ended.
struct AutopilotSpanRow: View {
    let span: ExecutionSpan
    /// The last row draws no line below its dot.
    let isLast: Bool

    var body: some View {
        HStack(spacing: 6) {
            connector
            Text(span.nodeID.capitalized)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(span.isRunning ? .primary : .secondary)
                .frame(width: 52, alignment: .leading)
            Text(span.agentName)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Spacer()
            if span.isRunning {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.6)
            }
            Text(DurationPhrase.phrase(span.duration))
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(span.isRunning ? .blue : .gray)
            outcomeIcon
        }
        .frame(height: 22)
    }

    /// The line and dot that tie a span to the ones above and below it.
    private var connector: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(.quaternary)
                .frame(width: 1, height: 8)
            Circle()
                .fill(Self.tint(of: span))
                .frame(width: 6, height: 6)
            if isLast {
                Spacer().frame(height: 8)
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .frame(width: 1, height: 8)
            }
        }
        .frame(width: 6)
    }

    /// A tick for a span that succeeded, a cross for one that failed, nothing
    /// while it runs.
    @ViewBuilder
    private var outcomeIcon: some View {
        if let symbol = Self.symbol(for: span.outcome) {
            Image(systemName: symbol)
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(Self.tint(of: span))
        }
    }

    /// The mark for how a span ended; nil for one still running or not yet ended.
    static func symbol(for outcome: ExecutionSpan.SpanOutcome?) -> String? {
        switch outcome {
        case .success: return "checkmark"
        case .failed: return "xmark"
        case .running, nil: return nil
        }
    }

    /// Blue while it runs, then green or red for how it ended; grey when it
    /// ended without saying.
    static func tint(of span: ExecutionSpan) -> Color {
        if span.isRunning { return .blue }
        switch span.outcome {
        case .success: return .green
        case .failed: return .red
        case .running, nil: return .gray
        }
    }
}
