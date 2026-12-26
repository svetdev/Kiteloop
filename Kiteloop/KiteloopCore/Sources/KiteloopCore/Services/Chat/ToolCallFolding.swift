import Foundation

/// A run of an agent's tool calls drawn as one line — "12 steps: 7 commands,
/// 3 edits, 2 reads" — that opens to the calls it stands for.
package struct ToolCallFold: Identifiable {
    /// The calls, in the order they were made.
    package let calls: [Message]
    /// Whether the calls come after the last thing the person said: the turn
    /// that is running while one is.
    package let inLatestTurn: Bool

    /// The first call's id, so the fold keeps its identity as calls join it.
    package var id: UUID { calls[0].id }

    package var summary: String {
        ToolCallFolding.summary(of: calls.compactMap { message in
            if case .toolCall(let call) = message.content { return call.name }
            return nil
        })
    }

    /// Whether the fold is open: always while the find bar's current match is
    /// inside it; else what the person chose for it; else open while its turn
    /// is running, so the work can be watched, and closed once it ends.
    package func isExpanded(chosen: Bool?, isStreaming: Bool, currentMatch: UUID?) -> Bool {
        if contains(currentMatch) { return true }
        return chosen ?? (isStreaming && inLatestTurn)
    }

    package func contains(_ messageID: UUID?) -> Bool {
        guard let messageID else { return false }
        return calls.contains { $0.id == messageID }
    }
}

/// One row of the chat: a message as it is, or a fold of tool calls.
package enum ChatRow: Identifiable {
    case message(Message)
    case fold(ToolCallFold)

    package var id: UUID {
        switch self {
        case .message(let message): message.id
        case .fold(let fold): fold.id
        }
    }

    /// `rows` with `message`'s own row showing it as it stands now — for a
    /// reply being streamed, whose text changes thirty times a second while
    /// nothing else about the list does. Looked for from the end, where a
    /// reply being written is; rows unchanged when it has no row of its own.
    package static func replacing(_ message: Message, in rows: [ChatRow]) -> [ChatRow] {
        guard let index = rows.lastIndex(where: {
            if case .message(let shown) = $0 { return shown.id == message.id }
            return false
        }) else { return rows }
        var replaced = rows
        replaced[index] = .message(message)
        return replaced
    }
}

/// Folds the tool calls in a chat so a finished turn reads as what the agent
/// said, with what it did one click away.
///
/// A fold is two or more calls in a row with nothing between them. A call
/// keeps its own row when folding it would hide something a person needs to
/// see: one that failed, one that has not answered yet, and one whose
/// subagent or background shell is still running. Everything that is not a
/// tool call — text, a card, a question — is a row of its own and ends a run.
package enum ToolCallFolding {

    /// What the view knows that the messages do not say.
    package struct Context {
        /// Each call's result, by the call's id.
        package var results: [String: Message.ToolResult]
        /// Calls that keep their own row whatever their result: a task of
        /// theirs is still running.
        package var standsAlone: Set<String>
        /// Messages a run may not continue through: something is drawn above
        /// them, as a day marker is.
        package var startsAfresh: Set<UUID>

        package init(results: [String: Message.ToolResult] = [:], standsAlone: Set<String> = [],
                     startsAfresh: Set<UUID> = []) {
            self.results = results
            self.standsAlone = standsAlone
            self.startsAfresh = startsAfresh
        }
    }

    /// The rows for `displayed`, the messages the chat draws, in their order.
    package static func rows(_ displayed: [Message], context: Context = Context()) -> [ChatRow] {
        let lastHuman = displayed.lastIndex { $0.sender == .human } ?? -1
        var rows: [ChatRow] = []
        var run: [Message] = []
        var runStart = 0

        func endRun() {
            if run.count > 1 {
                rows.append(.fold(ToolCallFold(calls: run, inLatestTurn: runStart > lastHuman)))
            } else {
                rows.append(contentsOf: run.map(ChatRow.message))
            }
            run = []
        }

        for (index, message) in displayed.enumerated() {
            if context.startsAfresh.contains(message.id) { endRun() }
            if folds(message, context: context) {
                if run.isEmpty { runStart = index }
                run.append(message)
            } else {
                endRun()
                rows.append(.message(message))
            }
        }
        endRun()
        return rows
    }

    /// Whether `message` is a call a fold may hold.
    static func folds(_ message: Message, context: Context) -> Bool {
        guard case .toolCall(let call) = message.content, !context.standsAlone.contains(call.id),
              let result = context.results[call.id] else { return false }
        return !ToolResultOutcome.of(output: result.output).isError
    }

    /// "12 steps: 7 commands, 3 edits, 2 reads" — the count, then each kind
    /// in the order it first appears.
    package static func summary(of toolNames: [String]) -> String {
        var order: [Kind] = []
        var counts: [Kind: Int] = [:]
        for name in toolNames {
            let kind = Kind(tool: name)
            if counts[kind] == nil { order.append(kind) }
            counts[kind, default: 0] += 1
        }
        let parts = order.map { $0.phrase(counts[$0] ?? 0) }
        return "\(toolNames.count) steps: " + parts.joined(separator: ", ")
    }

    /// What a call did, as the summary counts it.
    enum Kind: Hashable {
        case command, edit, read, search, subagent, web, other

        private static let byTool: [String: Kind] = [
            "Bash": .command, "BashOutput": .command, "KillShell": .command,
            "Edit": .edit, "Write": .edit, "MultiEdit": .edit, "NotebookEdit": .edit,
            "Read": .read,
            "Grep": .search, "Glob": .search,
            "Agent": .subagent, "Task": .subagent,
            "WebFetch": .web, "WebSearch": .web,
        ]

        init(tool: String) {
            self = Self.byTool[tool] ?? (tool.hasPrefix("web_") ? .web : .other)
        }

        private var words: (one: String, many: String) {
            switch self {
            case .command: ("command", "commands")
            case .edit: ("edit", "edits")
            case .read: ("read", "reads")
            case .search: ("search", "searches")
            case .subagent: ("subagent", "subagents")
            case .web: ("web call", "web calls")
            case .other: ("other tool", "other tools")
            }
        }

        func phrase(_ count: Int) -> String {
            "\(count) \(count == 1 ? words.one : words.many)"
        }
    }
}
