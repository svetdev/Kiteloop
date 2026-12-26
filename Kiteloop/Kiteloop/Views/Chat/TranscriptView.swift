import KiteloopCore
import AppKit
import SwiftUI

/// Renders all chat messages as a single scrollable, selectable NSTextView.
/// ⌘A selects everything, ⌘C copies the full transcript.
struct TranscriptView: NSViewRepresentable {
    let messages: [Message]
    /// The reply a running turn is still writing, if any: it is rendered block
    /// by block, with a code block it has not closed yet left plain.
    var streamingMessageID: UUID?
    @Environment(\.colorScheme) private var colorScheme
    /// The coordinator's markdown cache, for the one render that is about to
    /// read it. It stays nil on every value SwiftUI builds — the cache has to
    /// outlive a view SwiftUI rebuilds on each update, so it lives on the
    /// coordinator and `transcript(cachedBy:)` puts it on a copy of this one.
    /// Not private only because a private stored property would take the
    /// memberwise initializer private with it.
    var markdownCache: MarkdownCache?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 12, height: 8)
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isRichText = true

        context.coordinator.textView = textView
        context.coordinator.apply(transcript(cachedBy: context.coordinator), to: scrollView, openingAtTheEnd: true)

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.apply(transcript(cachedBy: context.coordinator), to: scrollView)
    }

    // MARK: - Rendering

    /// The transcript rendered against `coordinator`'s markdown cache, so a
    /// streaming chunk costs the markdown of the message that changed rather
    /// than of every message in the conversation. Entries for messages the
    /// conversation no longer holds go first, so the cache's size tracks it.
    private func transcript(cachedBy coordinator: Coordinator) -> NSAttributedString {
        MainThreadWork.shared.measure("transcript render", size: messages.count) {
            coordinator.markdownCache.prune(keeping: messages.map(\.id))
            var view = self
            view.markdownCache = coordinator.markdownCache
            return view.renderTranscript(isDark: colorScheme == .dark)
        }
    }

    /// Every message as one attributed string, in `transcriptOrder`. Takes
    /// the appearance as a value, so it renders without a view hierarchy.
    func renderTranscript(isDark: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for entry in Self.transcriptOrder(messages) {
            let message = entry.message, start = result.length
            if let piece = speech(message, isDark: isDark) ?? trace(message) {
                result.append(piece)
            } else {
                // Cards: a plan or a question; the rest is skipped.
                appendCardText(of: message, to: result, isDark: isDark)
            }
            Self.indent(result, from: start, depth: entry.depth)
        }
        return result
    }

    /// The transcript's fonts and colors, and one run of text in them.
    @MainActor private enum Style {
        static let body = NSFont.systemFont(ofSize: 14)
        static let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        static let bold = NSFont.systemFont(ofSize: 14, weight: .bold)
        static var italic: NSFont {
            NSFontManager.shared.convert(NSFont.systemFont(ofSize: 13), toHaveTrait: .italicFontMask)
        }

        static let dim = NSColor.secondaryLabelColor
        static let tool = NSColor.tertiaryLabelColor
        static let sender = NSColor.systemBlue
        static let error = NSColor.systemRed
        static let system = NSColor.systemOrange

        static func run(_ text: String, _ font: NSFont, _ color: NSColor? = nil) -> NSAttributedString {
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            if let color { attributes[.foregroundColor] = color }
            return NSAttributedString(string: text, attributes: attributes)
        }
    }

    /// What somebody said — the person, an agent, an agent thinking, or the
    /// app — or nil for a message that is not speech.
    private func speech(_ message: Message, isDark: Bool) -> NSAttributedString? {
        switch (message.sender, message.content) {
        case (.human, .text(let text)):
            return Self.turn(of: "You", saying: Style.run(text, Style.body, .labelColor))
        case (.agent(let name), .text(let text)):
            return Self.turn(of: name, saying: markdown(text, forMessage: message.id, isDark: isDark))
        case (.agent, .thinking(let text)):
            let preview = Self.thinkingPreview(text, estimatedTokens: message.thinkingTokenEstimate)
            return Style.run("💭 \(preview)\n", Style.mono, Style.dim)
        case (.system, .text(let text)):
            return Style.run("\(text)\n", Style.italic, Style.system)
        default:
            return nil
        }
    }

    /// A speaker's name in bold blue on its own line, what they said, and a
    /// blank line after.
    private static func turn(of name: String, saying body: NSAttributedString) -> NSAttributedString {
        let turn = NSMutableAttributedString(attributedString: Style.run("\(name):", Style.bold, Style.sender))
        turn.append(Style.run("\n", Style.body))
        turn.append(body)
        turn.append(Style.run("\n\n", Style.body))
        return turn
    }

    /// The one line a tool call, its result, a system event, an error or an
    /// image gets, or nil for a message that is none of those.
    private func trace(_ message: Message) -> NSAttributedString? {
        switch message.content {
        case .toolCall(let call):
            let summary = toolSummary(call.input, tool: call.name)
            return Style.run(summary.isEmpty ? "⚙ \(call.name)\n" : "⚙ \(call.name)  \(summary)\n", Style.mono, Style.tool)
        case .toolResult(let result):
            return Style.run("✓ \(Self.resultPreview(result.output))\n", Style.mono, Style.tool)
        case .systemEvent(let event):
            return Style.run(Self.dividerLine(for: event), Style.mono, Style.dim)
        case .error(let text):
            return Style.run("\(text)\n", Style.body, Style.error)
        case .image:
            return Style.run("[Image]\n", Style.mono, Style.dim)
        default:
            return nil
        }
    }

    /// How much of a tool's output one line shows.
    private static let resultPreviewLength = 80

    /// A tool result's first line with anything on it, cut to fit one line.
    static func resultPreview(_ output: String) -> String {
        let firstLine = output.components(separatedBy: "\n")
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        return String(firstLine.prefix(resultPreviewLength))
    }

    /// `── ⚗️ Context compacted ──`: a system event's divider line.
    static func dividerLine(for event: Message.SystemEvent) -> String {
        let icon: String = switch event.kind {
        case .compaction: "⚗️"
        case .apiRetry: "⟳"
        case .sessionResumed: "▶"
        case .reconnecting: "📡"
        }
        return "── \(icon) \(event.detail) ──\n"
    }

    /// The order the transcript prints in, and how deep: the agent's own
    /// messages in the order they came, each subagent's calls, results, text
    /// and thinking right after the `Agent` call that started it, one level
    /// in — so a copied transcript never reads as if the main agent made a
    /// subagent's calls. A message whose parent call is not in the list is
    /// printed where it came, unindented, rather than lost.
    static func transcriptOrder(_ messages: [Message]) -> [(message: Message, depth: Int)] {
        var byParent: [String: [Message]] = [:]
        for message in messages {
            if let parent = transcriptParent(of: message) { byParent[parent, default: []].append(message) }
        }
        let calls = Set(messages.compactMap(callID(of:)))
        let top = messages.filter { transcriptParent(of: $0).map { !calls.contains($0) } ?? true }
        var ordered: [(message: Message, depth: Int)] = []
        append(top, depth: 0, byParent: byParent, above: [], to: &ordered)
        return ordered
    }

    private static func append(_ list: [Message], depth: Int, byParent: [String: [Message]],
                               above: Set<String>, to ordered: inout [(message: Message, depth: Int)]) {
        for message in list {
            ordered.append((message, depth))
            guard let id = callID(of: message), !above.contains(id), let children = byParent[id] else { continue }
            append(children, depth: depth + 1, byParent: byParent, above: above.union([id]), to: &ordered)
        }
    }

    /// The call a subagent's message hangs under — a result's included,
    /// which the chat draws with its call and so `ToolCallNesting` leaves out.
    private static func transcriptParent(of message: Message) -> String? {
        if case .toolResult(let result) = message.content { return result.parentToolUseID }
        return ToolCallNesting.subagentParent(of: message)
    }

    private static func callID(of message: Message) -> String? {
        if case .toolCall(let call) = message.content { return call.id }
        return nil
    }

    /// Indents what was appended from `start` by `depth` steps.
    static func indent(_ text: NSMutableAttributedString, from start: Int, depth: Int) {
        guard depth > 0, start < text.length else { return }
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = CGFloat(depth) * 20
        style.headIndent = style.firstLineHeadIndent
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: text.length - start))
    }

    /// A plan card or an agent's question, printed as the agent's text is:
    /// its name in bold, then the markdown. Anything `cardText(for:)` has no
    /// text for — a permission request, an MCP access card — prints nothing.
    private func appendCardText(of message: Message, to result: NSMutableAttributedString, isDark: Bool) {
        guard case .agent(let name) = message.sender, let text = Self.cardText(for: message) else { return }
        let bodyFont = NSFont.systemFont(ofSize: 14)
        result.append(NSAttributedString(string: "\(name):", attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .bold),
            .foregroundColor: NSColor.systemBlue
        ]))
        result.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
        result.append(markdown(text, forMessage: message.id, isDark: isDark))
        result.append(NSAttributedString(string: "\n\n", attributes: [.font: bodyFont]))
    }

    /// What transcript mode prints for a card: a plan's text, followed once
    /// answered by what was chosen; the question an agent asked; a call that
    /// waited on leave to run, and how it was answered; the model's own
    /// questions, and the answers. Nil for every other message.
    static func cardText(for message: Message) -> String? {
        switch message.content {
        case .plan(let plan):
            guard let answer = plan.answer else { return plan.text }
            return plan.text + "\n\n" + PlanCard.answeredLabel(answer)
        case .approval(let request) where request.tool == "ask_human":
            return request.action
        case .permission(let request):
            let asked = PermissionCard.title(for: request) + "\n\n" + request.summary
            return request.answer.map { asked + "\n\n" + PermissionCard.answeredLabel($0) } ?? asked
        case .choices(let asked):
            return asked.answers.map { asked.text + "\n\n" + $0.joined(separator: "\n") } ?? asked.text
        default:
            return nil
        }
    }

    /// The markdown of an agent message, from the cache this render was handed
    /// when it holds the message as it stands now. A render nobody handed a
    /// cache — there is no such caller, but the view is a value anyone can
    /// build — renders it outright.
    private func markdown(_ text: String, forMessage id: UUID, isDark: Bool) -> NSAttributedString {
        guard let markdownCache else { return MarkdownRenderer.render(text, isDark: isDark) }
        return markdownCache.rendered(text, forMessage: id, isDark: isDark, isStreaming: id == streamingMessageID)
    }

    // MARK: - Tool Summary Helper

    /// A thinking line's words: its first sixty characters, or — for the empty
    /// block a current model sends — how much it thought.
    static func thinkingPreview(_ text: String, estimatedTokens: Int?) -> String {
        guard AgentActivityDisplay.isBlankThinking(text) else {
            return String(text.prefix(60).replacingOccurrences(of: "\n", with: " "))
        }
        return AgentActivityDisplay.thinkingLabel(text: text, estimatedTokens: estimatedTokens)
    }

    private func toolSummary(_ input: String, tool: String) -> String {
        guard let data = input.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        switch tool {
        case "Read", "Edit", "Write": return json["file_path"] as? String ?? ""
        case "Bash":                  return json["command"] as? String ?? ""
        case "Glob", "Grep":          return json["pattern"] as? String ?? ""
        default:                      return ""
        }
    }

    // MARK: - Coordinator

    /// Owns the one place the transcript's text is replaced, so a rebuild keeps
    /// the reader's place: a selection survives, a view already at the end of the
    /// conversation stays there as replies arrive, and one scrolled up is left
    /// where it was.
    class Coordinator {
        var textView: NSTextView?
        /// Kept across rebuilds, which is the whole point of it.
        let markdownCache = MarkdownCache()

        /// Replaces the transcript with `transcript`, restoring the selection
        /// clamped to the new text and the end of the conversation if that is
        /// where the reader already was. `openingAtTheEnd` is how the first
        /// render lands on the newest message: the view has no content yet, so
        /// nothing about it reads as being at the end.
        func apply(
            _ transcript: NSAttributedString,
            to scrollView: NSScrollView,
            openingAtTheEnd: Bool = false
        ) {
            guard let textView, let storage = textView.textStorage else { return }
            let selection = textView.selectedRange()
            let visible = scrollView.documentVisibleRect
            let contentHeight = scrollView.documentView?.bounds.height ?? visible.maxY
            // a point or two short of the bottom is still the bottom
            let wasAtEnd = openingAtTheEnd || visible.maxY >= contentHeight - 2

            // Only what follows the part already shown is replaced, so a
            // chunk lays out the end of the conversation and not all of it.
            MainThreadWork.shared.measure("transcript apply", size: transcript.length) {
                _ = storage.setKeepingCommonPrefix(transcript)
            }

            let location = min(selection.location, storage.length)
            textView.setSelectedRange(NSRange(
                location: location,
                length: min(selection.length, storage.length - location)
            ))
            if wasAtEnd {
                textView.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
            }
        }
    }

    // MARK: - Markdown Cache

    /// What each agent message's markdown was last rendered from and to.
    ///
    /// The transcript is rebuilt whole on every SwiftUI update — one per
    /// streaming chunk — so without this an N-message conversation paid N
    /// markdown renders per chunk, every fenced code block in them going
    /// through the shared highlighter's JavaScriptCore context again. A message
    /// is keyed by its id, beside the text and the colour scheme it was
    /// rendered under, because `Message.Content` is not Equatable.
    final class MarkdownCache {
        struct Entry {
            let text: String
            let isDark: Bool
            let isStreaming: Bool
            let rendered: NSAttributedString
        }

        /// One entry per agent message the last render saw.
        private(set) var entries: [UUID: Entry] = [:]
        /// The blocks of the one reply being streamed, so each chunk of it
        /// renders the block it landed in rather than the reply.
        private var streaming: (id: UUID, blocks: MarkdownRenderer.BlockCache)?

        /// `text` rendered, which is a fresh render only when the message has
        /// nothing cached, its text has grown as a chunk arrived, or it was
        /// last rendered under the other colour scheme. On the main actor,
        /// which is where `MarkdownRenderer` renders; nothing else touches this
        /// cache, which SwiftUI reaches only from a view update.
        @MainActor
        func rendered(_ text: String, forMessage id: UUID, isDark: Bool, isStreaming: Bool = false) -> NSAttributedString {
            if let entry = entries[id], entry.text == text, entry.isDark == isDark, entry.isStreaming == isStreaming {
                return entry.rendered
            }
            let rendered = isStreaming
                ? MarkdownRenderer.render(text, isDark: isDark, cache: streamingBlocks(for: id), isStreaming: true)
                : MarkdownRenderer.render(text, isDark: isDark)
            entries[id] = Entry(text: text, isDark: isDark, isStreaming: isStreaming, rendered: rendered)
            return rendered
        }

        private func streamingBlocks(for id: UUID) -> MarkdownRenderer.BlockCache {
            if let streaming, streaming.id == id { return streaming.blocks }
            let blocks = MarkdownRenderer.BlockCache()
            streaming = (id, blocks)
            return blocks
        }

        /// Drops every message that is no longer in the conversation, so the
        /// cache holds a conversation rather than everything ever shown in one.
        func prune(keeping ids: [UUID]) {
            let live = Set(ids)
            entries = entries.filter { live.contains($0.key) }
        }
    }
}
