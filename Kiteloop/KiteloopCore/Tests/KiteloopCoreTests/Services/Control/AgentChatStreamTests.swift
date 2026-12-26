import XCTest
import Observation
@testable import KiteloopCore
@testable import KiteloopAgents
@testable import KiteloopControl

/// A chat the stream can watch, with nothing behind it.
@Observable @MainActor
private final class ScriptedChat: AgentChatSource {
    var messages: [Message] = []
    var isStreaming = false
    var pendingHumanToolCallID: String?
    var hasOpenPlanCard = false
    var suggestedReply: String?
}

/// The agent chat stream: what it sends as a chat changes, when it wakes and
/// when it ends.
@MainActor
final class AgentChatStreamTests: XCTestCase {

    private func said(_ body: String) -> Message {
        Message(id: UUID(), timestamp: Date(timeIntervalSince1970: 0), sender: .agent("Builder"), content: .text(body))
    }

    /// A writer over one end of a socket pair, and the other end to read.
    private func stream() -> (HTTPServer.SSEWriter, Int32) {
        var pair: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        addTeardownBlock { [peer = pair[1]] in close(peer) }
        return (HTTPServer.SSEWriter(connection: SocketConnection(fileDescriptor: pair[0])), pair[1])
    }

    /// The next `count` frames off the socket, each as the JSON it carries.
    private func frames(_ count: Int, from peer: Int32) async throws -> [[String: Any]] {
        let payloads = await Task.detached { () -> [String] in
            var bytes: [UInt8] = []
            var byte: UInt8 = 0
            var ended = 0
            while ended < count, read(peer, &byte, 1) == 1 {
                bytes.append(byte)
                if bytes.suffix(2) == [10, 10] { ended += 1 }
            }
            return String(decoding: bytes, as: UTF8.self).components(separatedBy: "\n\n").filter { !$0.isEmpty }
        }.value
        return try payloads.map { frame in
            let json = try XCTUnwrap(frame.hasPrefix("data: ") ? String(frame.dropFirst(6)) : nil)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        }
    }

    func testAStreamSaysTheStateThenEachChangeAndEndsWhenTheClientLeaves() async throws {
        let chat = ScriptedChat()
        chat.messages = [said("already on the phone")]
        let (writer, peer) = stream()
        let running = Task { await AgentChatStream.run(chat, agentID: "a1", after: nil, limit: 10, writer: writer) }

        let opening = try await frames(1, from: peer)
        XCTAssertEqual(opening[0]["type"] as? String, "state")
        XCTAssertEqual(opening[0]["agent"] as? String, "a1")
        XCTAssertEqual(opening[0]["working"] as? Bool, false)

        let reply = said("done")
        chat.isStreaming = true
        chat.messages.append(reply)
        let next = try await frames(2, from: peer)
        XCTAssertEqual(next[0]["type"] as? String, "state")
        XCTAssertEqual(next[0]["working"] as? Bool, true)
        XCTAssertEqual(next[1]["type"] as? String, "message")
        let sent = try XCTUnwrap(next[1]["message"] as? [String: Any])
        XCTAssertEqual(sent["id"] as? String, reply.id.uuidString, "only the new message goes out, not the one the client holds")

        writer.close()
        await running.value
        XCTAssertTrue(writer.isClosed)
    }

    func testTheStateGoesOutAgainWithTheSuggestedReplyAndAgainWhenItPasses() async throws {
        let chat = ScriptedChat()
        let (writer, peer) = stream()
        let running = Task { await AgentChatStream.run(chat, agentID: "a1", after: nil, limit: 10, writer: writer) }
        let opening = try await frames(1, from: peer)
        XCTAssertNil(opening[0]["suggestion"])

        chat.suggestedReply = "Yes, move it to 70%"
        let offered = try await frames(1, from: peer)
        XCTAssertEqual(offered[0]["type"] as? String, "state")
        XCTAssertEqual(offered[0]["suggestion"] as? String, "Yes, move it to 70%")

        chat.suggestedReply = nil
        let passed = try await frames(1, from: peer)
        XCTAssertEqual(passed[0]["type"] as? String, "state")
        XCTAssertNil(passed[0]["suggestion"])

        writer.close()
        await running.value
    }

    func testAChangeThatLandsWhileNothingWaitsIsKeptForTheNextWait() async {
        let signal = AgentChatStream.ChangeSignal()
        signal.fire()
        await signal.wait()
        XCTAssertFalse(signal.isClosed)
    }

    func testAWaiterIsWokenByAChangeAndAClosedSignalNeverWaits() async {
        let signal = AgentChatStream.ChangeSignal()
        let waiter = Task { await signal.wait() }
        await Task.yield()
        signal.fire()
        await waiter.value

        signal.close()
        XCTAssertTrue(signal.isClosed)
        await signal.wait()
    }

    func testAStoppedTurnSaysWhatItWaitsOn() {
        let chat = ScriptedChat()
        XCTAssertNil(chat.waitingStatus)
        chat.hasOpenPlanCard = true
        XCTAssertEqual(chat.waitingStatus, "Plan ready for you")
        chat.pendingHumanToolCallID = "call-1"
        XCTAssertEqual(chat.waitingStatus, "Waiting for your answer", "a question outranks a plan card")
    }
}
