import AppKit
import SwiftUI
import XCTest
import KiteloopCore
@testable import Kiteloop

/// What a long reply costs while it streams. Each chunk used to render the
/// whole reply's markdown again, replace the whole of the text view's text and
/// lay all of it out, so a reply cost its length squared; these pin down that
/// a chunk now costs the block it landed in, and that the cheaper path draws
/// exactly what the whole render draws.
@MainActor
final class StreamedReplyRenderingTests: XCTestCase {

    private let document = """
        # Plan

        First paragraph with **bold**, `code` and a [link](https://example.com).
        Second line of the same paragraph.

        - one
        - two
          ```swift
          let nested = true
          ```

        | a | b |
        |---|---|
        | 1 | 2 |

        left | right
        --- | ---
        x | y

        ```python
        def f():

            return 1
        ```


        > quoted

        ---
        Last line
        """

    private func attributed(_ text: String, _ attributes: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        NSAttributedString(string: text, attributes: attributes)
    }

    // MARK: - Blocks

    func testBlocksJoinBackIntoTheDocument() {
        for text in [document, "", "one line", "a\n\nb", "\n\n\n", "```\nopen fence\n\nstill code", "trailing\n"] {
            XCTAssertEqual(MarkdownRenderer.blocks(of: text).joined(separator: "\n"), text, "for \(text.debugDescription)")
        }
    }

    func testABlankLineInsideACodeBlockDoesNotEndABlock() {
        let blocks = MarkdownRenderer.blocks(of: "before\n\n```\na\n\nb\n```\n\nafter")
        XCTAssertEqual(blocks, ["before\n", "```\na\n\nb\n```\n", "after"])
    }

    func testAnUnclosedCodeBlockRunsToTheEndAsOneBlock() {
        XCTAssertEqual(MarkdownRenderer.blocks(of: "intro\n\n```\na\n\nb\n\nc"), ["intro\n", "```\na\n\nb\n\nc"])
    }

    // MARK: - The cached render draws what the whole render draws

    func testRenderingByBlockEqualsRenderingWhole() {
        for isDark in [true, false] {
            let whole = MarkdownRenderer.render(document, isDark: isDark)
            let byBlock = MarkdownRenderer.render(document, isDark: isDark, cache: .init())
            XCTAssertTrue(byBlock.isEqual(to: whole), "isDark \(isDark)")
        }
    }

    /// The reply as it stands after every character, each rendered through one
    /// cache as a stream would, and each compared with a render from scratch.
    func testEveryPrefixStreamedThroughOneCacheEqualsItsWholeRender() {
        let cache = MarkdownRenderer.BlockCache()
        var prefix = ""
        for character in document {
            prefix.append(character)
            let streamed = MarkdownRenderer.render(prefix, isDark: true, cache: cache)
            XCTAssertTrue(streamed.isEqual(to: MarkdownRenderer.render(prefix, isDark: true)),
                          "after \(prefix.suffix(20).debugDescription)")
        }
    }

    // MARK: - What a chunk costs

    func testAChunkRendersOnlyTheBlockItLandedIn() {
        let cache = MarkdownRenderer.BlockCache()
        let paragraphs = (1...200).map { "Paragraph \($0) with some `code` in it." }
        var text = ""
        for paragraph in paragraphs {
            text += paragraph
            _ = MarkdownRenderer.render(text, isDark: true, cache: cache, isStreaming: true)
            text += "\n\n"
            _ = MarkdownRenderer.render(text, isDark: true, cache: cache, isStreaming: true)
        }
        // Each paragraph is rendered as it is written and once more when the blank
        // line settles it, plus the empty tail: a few renders per block, where
        // rendering the reply per chunk is 200 × 201 of them.
        XCTAssertLessThanOrEqual(cache.freshRenders, paragraphs.count * 4)
        XCTAssertEqual(cache.entries.count, MarkdownRenderer.blocks(of: text).count,
                       "the cache holds the reply's blocks and nothing older")
    }

    func testTheCacheForgetsBlocksTheReplyNoLongerHas() {
        let cache = MarkdownRenderer.BlockCache()
        _ = MarkdownRenderer.render("one\n\ntwo\n\nthree", isDark: true, cache: cache)
        XCTAssertEqual(cache.entries.count, 3)
        _ = MarkdownRenderer.render("other", isDark: true, cache: cache)
        XCTAssertEqual(cache.entries.keys.map(\.text), ["other"])
    }

    // MARK: - A code block still being written

    private let openFence = "Here:\n\n```swift\nlet a = 1\nfunc greet() -> String { \"hi\" }"

    private func foregroundColours(of rendered: NSAttributedString, in range: NSRange) -> Set<String> {
        var colours: Set<String> = []
        rendered.enumerateAttribute(.foregroundColor, in: range) { value, _, _ in
            if let colour = value as? NSColor { colours.insert("\(colour)") }
        }
        return colours
    }

    private func codeRange(of rendered: NSAttributedString) -> NSRange {
        (rendered.string as NSString).range(of: "let a = 1\nfunc greet() -> String { \"hi\" }")
    }

    func testAnOpenCodeBlockIsPlainWhileTheReplyStreams() {
        let streamed = MarkdownRenderer.render(openFence, isDark: true, cache: .init(), isStreaming: true)
        let range = codeRange(of: streamed)
        XCTAssertNotEqual(range.location, NSNotFound)
        XCTAssertEqual(foregroundColours(of: streamed, in: range).count, 1, "one colour: not highlighted")
        XCTAssertNil(MarkdownRenderer.codeBlock(in: streamed, at: range.location))
        let font = streamed.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
        XCTAssertTrue(font?.isFixedPitch ?? false, "plain, but still drawn as code")
    }

    func testTheCodeBlockIsHighlightedOnceItClosesOrTheStreamEnds() {
        let cache = MarkdownRenderer.BlockCache()
        _ = MarkdownRenderer.render(openFence, isDark: true, cache: cache, isStreaming: true)

        let closed = MarkdownRenderer.render(openFence + "\n```\n\nDone.", isDark: true, cache: cache, isStreaming: true)
        XCTAssertGreaterThan(foregroundColours(of: closed, in: codeRange(of: closed)).count, 1)
        XCTAssertEqual(MarkdownRenderer.codeBlock(in: closed, at: codeRange(of: closed).location),
                       "let a = 1\nfunc greet() -> String { \"hi\" }")

        let ended = MarkdownRenderer.render(openFence, isDark: true, cache: cache, isStreaming: false)
        XCTAssertTrue(ended.isEqual(to: MarkdownRenderer.render(openFence, isDark: true)))
    }

    func testOnlyTheLastBlockIsTreatedAsStillBeingWritten() {
        let text = "```swift\nlet a = 1\n```\n\ntail"
        let streamed = MarkdownRenderer.render(text, isDark: true, cache: .init(), isStreaming: true)
        XCTAssertTrue(streamed.isEqual(to: MarkdownRenderer.render(text, isDark: true)))
    }

    // MARK: - Replacing only what changed

    func testCommonPrefixIsTheSharedTextWhenAttributesAgree() {
        let font = NSFont.systemFont(ofSize: 14)
        XCTAssertEqual(attributed("hello world", [.font: font]).commonPrefixLength(with: attributed("hello there", [.font: font])), 6)
        XCTAssertEqual(attributed("same").commonPrefixLength(with: attributed("same")), 4)
        XCTAssertEqual(attributed("").commonPrefixLength(with: attributed("x")), 0)
        XCTAssertEqual(attributed("abc").commonPrefixLength(with: attributed("abcdef")), 3)
    }

    func testCommonPrefixStopsWhereAttributesFirstDiffer() {
        let old = NSMutableAttributedString(string: "plain bold tail", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let new = NSMutableAttributedString(attributedString: old)
        new.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14), range: NSRange(location: 6, length: 4))
        XCTAssertEqual(old.commonPrefixLength(with: new), 6)
        XCTAssertEqual(new.commonPrefixLength(with: old), 6)
    }

    func testCommonPrefixNeverSplitsACharacter() {
        // 👍 and 👎 share their first UTF-16 unit; é and e + ◌́ + ◌̂ share "e" and an accent
        XCTAssertEqual(attributed("ok 👍").commonPrefixLength(with: attributed("ok 👎")), 3)
        XCTAssertEqual(attributed("e\u{301}").commonPrefixLength(with: attributed("e\u{301}\u{302}")), 0)
    }

    func testStorageEndsUpReadingTheNewTextAndSaysWhetherItChanged() {
        let font = NSFont.systemFont(ofSize: 14)
        let storage = NSTextStorage(attributedString: attributed("The quick brown", [.font: font]))

        XCTAssertFalse(storage.setKeepingCommonPrefix(attributed("The quick brown", [.font: font])))
        XCTAssertTrue(storage.setKeepingCommonPrefix(attributed("The quick brown fox", [.font: font])))
        XCTAssertEqual(storage.string, "The quick brown fox")
        XCTAssertTrue(storage.setKeepingCommonPrefix(attributed("The slow", [.font: font])))
        XCTAssertEqual(storage.string, "The slow")
        XCTAssertTrue(storage.setKeepingCommonPrefix(attributed("")))
        XCTAssertEqual(storage.length, 0)
    }

    /// The edit the text view is told about is the tail alone, and the layout
    /// of everything above it is still standing afterwards.
    func testAGrownReplyEditsAndLaysOutOnlyItsTail() {
        final class Edits: NSObject, NSTextStorageDelegate {
            var ranges: [NSRange] = []
            func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                             range: NSRange, changeInLength delta: Int) {
                ranges.append(range)
            }
        }
        let body = (1...40).map { "Paragraph \($0) with **bold** and `code`.\n\n- item\n\n```\nlet x = \($0)\n```" }
            .joined(separator: "\n\n")
        let first = MarkdownRenderer.render("# Title\n\n\(body)\n\nSome text", isDark: true)
        let grown = MarkdownRenderer.render("# Title\n\n\(body)\n\nSome text that grew", isDark: true)

        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        storage.setKeepingCommonPrefix(first)
        layoutManager.ensureLayout(for: container)
        let edits = Edits()
        storage.delegate = edits

        storage.setKeepingCommonPrefix(grown)

        XCTAssertEqual(storage.string, grown.string)
        let lastParagraph = (first.string as NSString).range(of: "Some text").location
        XCTAssertEqual(edits.ranges.count, 1)
        XCTAssertGreaterThanOrEqual(edits.ranges.first?.location ?? 0, lastParagraph, "the edit is in the last paragraph")
        XCTAssertGreaterThanOrEqual(layoutManager.firstUnlaidCharacterIndex(), lastParagraph,
                                    "everything above the last paragraph is still laid out")
    }

    // MARK: - The text host

    private func host(showing text: String, width: CGFloat = 400) -> SelectableTextHost {
        let host = SelectableTextHost(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        host.setContent(MarkdownRenderer.render(text, isDark: true))
        return host
    }

    func testAskingForTheHeightAgainDoesNotLayTheTextOutAgain() {
        let host = host(showing: "one\n\ntwo\n\nthree")
        let height = host.intrinsicContentSize.height
        XCTAssertGreaterThan(height, 20)
        XCTAssertEqual(host.measurementCount, 1)

        host.layout()
        XCTAssertEqual(host.intrinsicContentSize.height, height)
        XCTAssertEqual(host.measurementCount, 1, "same width, same text: nothing to measure")
    }

    func testNewTextOrANewWidthIsMeasuredAfresh() {
        let host = host(showing: String(repeating: "word ", count: 80))
        let wide = host.intrinsicContentSize.height

        host.setContent(MarkdownRenderer.render(String(repeating: "word ", count: 160), isDark: true))
        let longer = host.intrinsicContentSize.height
        XCTAssertGreaterThan(longer, wide)
        XCTAssertEqual(host.measurementCount, 2)

        host.frame.size.width = 200
        XCTAssertGreaterThan(host.intrinsicContentSize.height, longer, "narrower wraps onto more lines")
        XCTAssertEqual(host.measurementCount, 3)
    }

    func testSettingTheSameTextAgainChangesNothing() {
        let host = host(showing: "unchanged")
        _ = host.intrinsicContentSize
        host.setContent(MarkdownRenderer.render("unchanged", isDark: true))
        _ = host.intrinsicContentSize
        XCTAssertEqual(host.measurementCount, 1)
        XCTAssertEqual(host.content.string, "unchanged")
    }

    // MARK: - Tool output

    private func outputView(_ text: String) -> NSTextView {
        let textView = ToolOutputText.makeTextView()
        textView.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        ToolOutputText.show(text, in: textView, font: .monospacedSystemFont(ofSize: 10, weight: .regular), color: .labelColor)
        return textView
    }

    func testAShortOutputGetsABoxItsOwnHeight() {
        let one = ToolOutputText.height(of: outputView("ok"), atWidth: 400, upTo: 200)
        let three = ToolOutputText.height(of: outputView("a\nb\nc"), atWidth: 400, upTo: 200)
        XCTAssertGreaterThan(one, 12)
        XCTAssertLessThan(one, 40)
        XCTAssertGreaterThan(three, one)
        XCTAssertLessThan(three, 200)
    }

    func testALongOutputGetsTheTallestBoxAndIsNotLaidOutWhole() throws {
        let log = (1...50_000).map { "line \($0): something the build said" }.joined(separator: "\n")
        let view = outputView(log)

        XCTAssertEqual(ToolOutputText.height(of: view, atWidth: 400, upTo: 200), 200)
        let layoutManager = try XCTUnwrap(view.layoutManager)
        XCTAssertLessThan(layoutManager.firstUnlaidCharacterIndex(), log.utf16.count / 10,
                          "only what the box shows is laid out")
    }

    func testAnOutputThatWrapsIsMeasuredAtTheWidthItIsGiven() {
        let line = String(repeating: "wide ", count: 60)
        XCTAssertGreaterThan(ToolOutputText.height(of: outputView(line), atWidth: 200, upTo: 200),
                             ToolOutputText.height(of: outputView(line), atWidth: 2_000, upTo: 200))
    }

    /// The view itself, hosted: its box is the output's own height when that
    /// is short, and the tallest it may be when the output is long.
    func testTheHostedOutputBoxIsAsTallAsItsTextUpToTheLimit() {
        func hostedHeight(_ text: String) -> CGFloat {
            let host = NSHostingView(rootView: ToolOutputText(text: text).frame(width: 300))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let short = hostedHeight("one\ntwo")
        XCTAssertGreaterThan(short, 12)
        XCTAssertLessThan(short, 200)
        XCTAssertEqual(hostedHeight((1...2_000).map { "line \($0)" }.joined(separator: "\n")), 200)
    }

    func testTheHostedReplyDrawsItsMarkdown() {
        let host = NSHostingView(rootView: SelectableMarkdownView(markdown: "# Title\n\nbody", isStreaming: true)
            .frame(width: 300))
        host.layoutSubtreeIfNeeded()
        func textHost(in view: NSView) -> SelectableTextHost? {
            (view as? SelectableTextHost) ?? view.subviews.lazy.compactMap(textHost(in:)).first
        }
        XCTAssertEqual(textHost(in: host)?.content.string, "Title\n\nbody")
    }


    func testAStreamedRepliesRowShowsItsTextAsItStandsNow() {
        let call = Message.toolCall(.init(id: "c1", name: "Read", input: "{}"), agent: "a")
        let asStreamed = Message.agentText("Hel", agent: "a")
        var now = asStreamed
        now.content = .text("Hello world")
        let rows: [ChatRow] = [.message(.human("hi")), .message(call), .message(asStreamed)]

        let shown = MessageListContainer.rows(rows, showing: asStreamed.id, from: [.human("hi"), call, now])

        XCTAssertEqual(shown.map(\.id), rows.map(\.id), "the same rows, in the same order")
        guard case .message(let last) = shown[2], case .text(let text) = last.content else { return XCTFail("not a text row") }
        XCTAssertEqual(text, "Hello world")
    }

    func testRowsAreLeftAloneWhenNothingWasStreamedOrTheReplyIsGone() {
        let reply = Message.agentText("done", agent: "a")
        let rows: [ChatRow] = [.message(reply)]
        XCTAssertEqual(MessageListContainer.rows(rows, showing: nil, from: [reply]).map(\.id), [reply.id])
        XCTAssertEqual(MessageListContainer.rows(rows, showing: UUID(), from: [reply]).map(\.id), [reply.id])
    }

    func testTheReplyARunningTurnIsWritingIsTheAgentsNewestOwnText() {
        let own = Message.agentText("mine", agent: "a")
        let subagent = Message.agentText("a subagent's", agent: "a", parent: "toolu_1")
        XCTAssertEqual(MessageListContainer.lastAgentTextID(in: [.human("q"), own, subagent]), own.id)
        XCTAssertNil(MessageListContainer.lastAgentTextID(in: [.human("q")]))
    }

    // MARK: - The view model's side

    /// A reply streamed in chunks ends up whole, and the view model names the
    /// message the chunks went into — the one row the list swaps in without
    /// working the rest out again.
    func testAStreamedReplyIsWholeAndNamedAsTheStreamedMessage() async throws {
        let directory = try makeTemporaryDirectory(prefix: "streamed-reply")
        let runtime = ScriptedAgentRuntime()
        runtime.scripts.append(.init(agentID: "alpha", trigger: "go", events: [
            .assistantText("Hel"), .assistantText("lo "), .assistantText("world"),
            .result(.init(text: "", costUSD: 0, durationMs: 1, inputTokens: 1, outputTokens: 1,
                          cacheCreationInputTokens: 0, cacheReadInputTokens: 0,
                          sessionID: "s-alpha", permissionDenials: [])),
        ]))
        let orchestrator = Orchestrator(runtime: runtime)
        orchestrator.addAgent(Agent(id: "alpha", name: "Alpha", model: "sonnet", systemPrompt: "", tools: [],
                                    denied: [], permissionMode: "default", state: .idle))
        try await orchestrator.startAgent("alpha", cwd: directory)
        let vm = ChatViewModel(agentID: "alpha", projectURL: directory, orchestrator: orchestrator)
        let shapeBefore = vm.messagesShape

        vm.inputText = "go"
        await vm.send()

        let reply = try XCTUnwrap(vm.messages.last { if case .text = $0.content, case .agent = $0.sender { true } else { false } })
        guard case .text(let text) = reply.content else { return XCTFail("not text") }
        XCTAssertEqual(text, "Hello world")
        XCTAssertEqual(vm.streamedMessageID, reply.id)
        XCTAssertGreaterThan(vm.messagesShape, shapeBefore, "a message added to the list is a change of shape")
    }
}
