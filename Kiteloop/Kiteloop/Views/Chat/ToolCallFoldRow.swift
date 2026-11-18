import KiteloopCore
import SwiftUI

/// A run of tool calls as one quiet line — how many steps and of what kind —
/// that opens to the calls themselves, drawn as they are outside a fold.
struct ToolCallFoldRow<Calls: View>: View {
    let fold: ToolCallFold
    let isExpanded: Bool
    let toggle: () -> Void
    @ViewBuilder let calls: () -> Calls

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(fold.summary)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Hide these steps" : "Show these steps")
            .accessibilityIdentifier("tool-call-fold")
            .accessibilityLabel(fold.summary)
            .accessibilityValue(isExpanded ? "expanded" : "collapsed")

            if isExpanded { calls() }
        }
    }
}

/// Where the choice to fold tool calls is kept.
enum ToolCallFoldPreference {
    static let key = "foldToolCalls"
}
