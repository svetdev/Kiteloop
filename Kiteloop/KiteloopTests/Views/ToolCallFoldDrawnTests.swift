import AppKit
import SwiftUI
import XCTest
import KiteloopCore
@testable import Kiteloop

/// The chat as it is drawn with tool calls folded: a run of calls that went
/// fine takes one line's room, calls that failed each keep their row, the
/// preference turns folding off, and an open fold is its line plus its calls.
@MainActor
final class ToolCallFoldDrawnTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        windows.forEach { $0.orderOut(nil) }
        windows = []
    }

    private func preferences(folding: Bool) -> UserDefaults {
        let defaults = UserDefaults(suiteName: "ToolCallFoldDrawnTests.\(UUID().uuidString)") ?? .standard
        defaults.set(folding, forKey: ToolCallFoldPreference.key)
        return defaults
    }

    /// A chat whose one turn made six calls, each answering `output`.
    private func chat(answering output: String) async throws -> ChatViewModel {
        let dir = try makeTemporaryDirectory(prefix: "tool-call-fold")
        let mock = MockAgentRuntime()
        let calls = (1...6).flatMap { index -> [StreamEvent] in
            [.toolUse(id: "call-\(index)", name: "Bash", input: #"{"command":"make"}"#),
             .toolResult(id: "call-\(index)", output: output)]
        }
        mock.events = calls + [
            .assistantText("Done."),
            .result(.init(text: "Done.", costUSD: 0.001, durationMs: 50, inputTokens: 5, outputTokens: 3,
                          cacheCreationInputTokens: 0, cacheReadInputTokens: 0, sessionID: "s", permissionDenials: []))
        ]
        let orchestrator = Orchestrator(runtime: mock)
        orchestrator.addAgent(Agent(id: "test", name: "Test", model: "sonnet", systemPrompt: "", tools: [],
                                    denied: [], permissionMode: "default", state: .idle))
        try await orchestrator.startAgent("test", cwd: dir)
        let vm = ChatViewModel(agentID: "test", projectURL: dir, orchestrator: orchestrator)
        vm.contextWindowDefaults = UserDefaults(suiteName: "ToolCallFoldDrawnTests.\(UUID().uuidString)") ?? .standard
        vm.inputText = "build it"
        await vm.send()
        try await eventually("the turn to finish") { !vm.isStreaming && vm.messages.count > 6 }
        return vm
    }

    /// Draws the chat's list in a window and answers how tall the whole
    /// conversation is.
    private func conversationHeight(_ vm: ChatViewModel, folding: Bool) async throws -> CGFloat {
        let list = MessageListContainer(viewModel: vm, isTranscriptMode: false, isStreaming: false,
                                        lastCompletedDuration: nil, elapsedSeconds: 0,
                                        preferences: preferences(folding: folding))
        let host = NSHostingView(rootView: list.frame(width: 480, height: 300))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        windows.append(window)
        var height: CGFloat = 0
        try await eventually("the list is drawn in a scroll view") {
            height = Self.scrollView(in: host)?.documentView?.bounds.height ?? 0
            return height > 0
        }
        return height
    }

    private static func scrollView(in root: NSView) -> NSScrollView? {
        var pending: [NSView] = [root]
        while let view = pending.popLast() {
            if let found = view as? NSScrollView { return found }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }

    func testSixCallsThatWentFineTakeLessRoomFoldedThanWithFoldingOff() async throws {
        let vm = try await chat(answering: "ok")

        let folded = try await conversationHeight(vm, folding: true)
        let unfolded = try await conversationHeight(vm, folding: false)

        XCTAssertLessThan(folded, unfolded, "six rows became one line")
    }

    func testSixCallsThatFailedEachKeepTheirRow() async throws {
        let vm = try await chat(answering: "Error: no rule to make target")

        let folded = try await conversationHeight(vm, folding: true)
        let unfolded = try await conversationHeight(vm, folding: false)

        XCTAssertEqual(folded, unfolded, accuracy: 0.5, "a failed call is never folded away")
    }

    func testAnOpenFoldIsItsLineAndTheCallsUnderIt() async throws {
        let vm = try await chat(answering: "ok")
        let results = Dictionary(uniqueKeysWithValues: vm.messages.compactMap { message -> (String, Message.ToolResult)? in
            guard case .toolResult(let result) = message.content else { return nil }
            return (result.toolCallID, result)
        })
        let rows = ToolCallFolding.rows(vm.messages.filter(MessageListContainer.shouldDisplay),
                                        context: ToolCallFolding.Context(results: results))
        let fold = try XCTUnwrap(rows.compactMap { row -> ToolCallFold? in
            if case .fold(let fold) = row { return fold }
            return nil
        }.first)
        XCTAssertEqual(fold.summary, "6 steps: 6 commands")

        func height(expanded: Bool) async throws -> CGFloat {
            let row = ToolCallFoldRow(fold: fold, isExpanded: expanded, toggle: {}) {
                ForEach(fold.calls) { _ in Text("a call").frame(height: 20) }
            }
            let host = NSHostingView(rootView: row.frame(width: 420))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 300),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFront(nil)
            windows.append(window)
            host.layoutSubtreeIfNeeded()
            try await eventually("the row is laid out") { host.fittingSize.height > 0 }
            return host.fittingSize.height
        }
        let closed = try await height(expanded: false)
        let open = try await height(expanded: true)

        XCTAssertGreaterThanOrEqual(open - closed, 6 * 20, "the six calls are drawn under the line")
    }
}
