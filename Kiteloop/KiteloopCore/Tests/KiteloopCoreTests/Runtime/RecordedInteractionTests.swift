import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents

/// A recorded session has to replay as the events that were recorded: every
/// kind of event goes to disk and comes back the same.
final class RecordedInteractionTests: XCTestCase {

    private let result = StreamEvent.ResultPayload(
        text: "done", costUSD: 0.25, durationMs: 1200, inputTokens: 10, outputTokens: 20,
        cacheCreationInputTokens: 3, cacheReadInputTokens: 4, sessionID: "session-1",
        permissionDenials: [StreamEvent.PermissionDenial(toolName: "Bash", detail: "rm -rf /")])

    /// Every event but `system`, whose payload is JSON and is compared apart.
    private var events: [StreamEvent] {
        [
            .thinking("hm", parentToolUseID: "tool-1"),
            .assistantText("hello", parentToolUseID: nil),
            .toolUse(id: "tool-1", name: "Read", input: "{\"path\":\"a\"}", parentToolUseID: "tool-0"),
            .toolResult(id: "tool-1", output: "contents", parentToolUseID: nil),
            .image(base64Data: "AAAA", mimeType: "image/png"),
            .hook(StreamEvent.HookPayload(hookType: "PreToolUse", hookName: "guard", toolName: "Bash",
                                          output: "denied", exitCode: 2)),
            .mcpToolCall(StreamEvent.MCPToolCallPayload(requestID: "request-1", toolName: "ask_human", input: "{}")),
            .result(result),
            .unknown("{\"type\":\"future\"}")
        ]
    }

    /// Through the recording's own JSON, as a session on disk goes.
    private func replayed(_ event: StreamEvent) throws -> StreamEvent {
        let recorded = TimestampedEvent(offsetMs: 5, event: .from(event))
        let decoded = try JSONDecoder().decode(TimestampedEvent.self, from: JSONEncoder().encode(recorded))
        XCTAssertEqual(decoded.offsetMs, 5)
        return decoded.event.toStreamEvent()
    }

    func testEveryKindOfEventReplaysAsItWasRecorded() throws {
        for event in events {
            let back = try replayed(event)
            XCTAssertEqual(String(describing: back), String(describing: event))
        }
    }

    func testAToolEventIsNeverRecordedAsOneThisBuildCouldNotName() {
        for event in events {
            guard case .unknown = CodableStreamEvent.from(event) else { continue }
            guard case .unknown = event else {
                return XCTFail("\(event) was recorded as unknown")
            }
        }
    }

    func testASystemEventKeepsItsSubtypeAndItsPayload() throws {
        let back = try replayed(.system(subtype: "init", payload: SystemPayload(["model": "opus", "turns": 3])))

        guard case .system(let subtype, let payload) = back else { return XCTFail("replayed as \(back)") }
        XCTAssertEqual(subtype, "init")
        XCTAssertEqual(payload.json["model"] as? String, "opus")
        XCTAssertEqual(payload.json["turns"] as? Int, 3)
    }

    func testASystemEventWhosePayloadWasLostReplaysWithItsSubtype() {
        let back = CodableStreamEvent.system(subtype: "init", payloadJSON: "not json").toStreamEvent()

        guard case .system(let subtype, let payload) = back else { return XCTFail("replayed as \(back)") }
        XCTAssertEqual(subtype, "init")
        XCTAssertEqual(payload.json["subtype"] as? String, "init")
        XCTAssertEqual(payload.json["type"] as? String, "system")
    }

    func testAWholeSessionSurvivesTheDisk() throws {
        let interaction = RecordedInteraction(
            requestType: .sendToolResult, timestamp: Date(timeIntervalSince1970: 100), message: "go",
            attachments: [RecordedAttachment(filename: "a.png", mimeType: "image/png", dataBase64: "AAAA")],
            toolCallID: "tool-1",
            events: events.enumerated().map { TimestampedEvent(offsetMs: $0.offset, event: .from($0.element)) })
        let session = RecordedSession(agentID: "builder", sessionID: "session-1",
                                      recordedAt: Date(timeIntervalSince1970: 50), interactions: [interaction])

        let back = try JSONDecoder().decode(RecordedSession.self, from: JSONEncoder().encode(session))

        XCTAssertEqual(back.agentID, "builder")
        XCTAssertEqual(back.sessionID, "session-1")
        XCTAssertEqual(back.recordedAt, Date(timeIntervalSince1970: 50))
        let replay = try XCTUnwrap(back.interactions.first)
        XCTAssertEqual(replay.requestType, .sendToolResult)
        XCTAssertEqual(replay.message, "go")
        XCTAssertEqual(replay.toolCallID, "tool-1")
        XCTAssertEqual(replay.attachments.map(\.filename), ["a.png"])
        XCTAssertEqual(replay.attachments.first?.dataBase64, "AAAA")
        XCTAssertEqual(replay.events.map(\.offsetMs), Array(events.indices))
        XCTAssertEqual(replay.events.map { String(describing: $0.event.toStreamEvent()) },
                       events.map { String(describing: $0) })
    }
}
