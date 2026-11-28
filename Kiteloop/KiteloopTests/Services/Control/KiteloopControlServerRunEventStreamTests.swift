import XCTest
import KiteloopCore
import KiteloopTestSupport
@testable import Kiteloop

/// `GET /v1/runs/{id}/events`, below the socket: what the stream sends from
/// the bus's history, and what it sends while the run is still going. Each
/// half writes to one end of a socket pair and the test reads the other.
@MainActor
final class KiteloopControlServerRunEventStreamTests: XCTestCase {

    private var bus: EventBus!

    override func setUp() async throws {
        let directory = try makeTemporaryDirectory(prefix: "run-event-stream")
        bus = EventBus(eventsURL: directory.appending(path: "events.jsonl"))
    }

    private func event(_ type: KiteloopEvent.EventType, run: String) -> KiteloopEvent {
        KiteloopEvent(source: "test", type: type, payload: ["executionID": run])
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
            let json = Data(frame.dropFirst("data: ".count).utf8)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        }
    }

    private func runs(in frames: [[String: Any]]) -> [String?] {
        frames.map { ($0["payload"] as? [String: String])?["executionID"] }
    }

    func testTheBackfillSendsOnlyTheRunsOwnHistoryAndSaysItIsStillGoing() async throws {
        await bus.publish(event(.workflowStarted, run: "run-1"))
        await bus.publish(event(.workflowStarted, run: "run-2"))
        await bus.publish(event(.workflowTransitioned, run: "run-1"))
        let (writer, peer) = stream()

        let ended = await KiteloopControlServer.backfill("run-1", from: bus, to: writer)

        XCTAssertFalse(ended, "nothing in the history ends the run, so the stream goes on to follow it")
        let sent = try await frames(2, from: peer)
        XCTAssertEqual(sent.map { $0["type"] as? String }, ["workflow_started", "workflow_transitioned"])
        XCTAssertEqual(runs(in: sent), ["run-1", "run-1"])
    }

    func testTheBackfillOfAFinishedRunSaysThereIsNothingLeftToFollow() async throws {
        await bus.publish(event(.workflowStarted, run: "run-1"))
        await bus.publish(event(.workflowCompleted, run: "run-1"))
        let (writer, peer) = stream()

        let ended = await KiteloopControlServer.backfill("run-1", from: bus, to: writer)

        XCTAssertTrue(ended)
        let sent = try await frames(2, from: peer)
        XCTAssertEqual(sent.last?["type"] as? String, "workflow_completed")
    }

    func testFollowingSendsTheRunsEventsUntilItEndsAndThenLeavesTheBus() async throws {
        let (writer, peer) = stream()
        let bus = try XCTUnwrap(self.bus)
        let following = Task { await KiteloopControlServer.follow("run-1", as: "watcher", on: bus, to: writer) }
        try await eventually("the stream subscribes") { await bus.hasSubscription(agentID: "watcher") }

        await bus.publish(event(.workflowStarted, run: "run-2"))
        await bus.publish(event(.workflowTransitioned, run: "run-1"))
        await bus.publish(event(.workflowFailed, run: "run-1"))
        await following.value

        let sent = try await frames(2, from: peer)
        XCTAssertEqual(sent.map { $0["type"] as? String }, ["workflow_transitioned", "workflow_failed"])
        XCTAssertEqual(runs(in: sent), ["run-1", "run-1"], "another run's events are not this stream's")
        let stillSubscribed = await bus.hasSubscription(agentID: "watcher")
        XCTAssertFalse(stillSubscribed, "an ended stream must not keep the bus fanning events out to it")
    }

    func testFollowingStopsOnceTheClientHasHungUp() async throws {
        let (writer, _) = stream()
        let bus = try XCTUnwrap(self.bus)
        let following = Task { await KiteloopControlServer.follow("run-1", as: "watcher", on: bus, to: writer) }
        try await eventually("the stream subscribes") { await bus.hasSubscription(agentID: "watcher") }

        writer.close()
        await bus.publish(event(.workflowTransitioned, run: "run-1"))
        await following.value

        let stillSubscribed = await bus.hasSubscription(agentID: "watcher")
        XCTAssertFalse(stillSubscribed)
    }
}
