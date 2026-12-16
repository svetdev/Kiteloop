import Foundation
import KiteloopCore
import KiteloopTestSupport
import os
import XCTest
@testable import Kiteloop

/// What the app does while macOS is still asking the person for Keychain
/// access: the server is built without waiting, accepts nothing and does not
/// listen until both tokens are read, and the window has a line to show.
@MainActor
final class KiteloopControlServerKeychainWaitTests: XCTestCase {

    private var directory: URL!
    private var controlFile: URL { directory.appending(path: "control-token") }
    private var operatorFile: URL { directory.appending(path: "operator-token") }

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory(prefix: "keychain-wait")
    }

    /// Returning at all is half the proof: the keeper answers nobody until
    /// it is released, so an initializer that asked it would hang here.
    func testBuildingTheServerDoesNotWaitOnTheKeeper() async throws {
        let keeper = heldKeeper()
        let server = makeServer(over: keeper)

        XCTAssertTrue(server.isWaitingForTokens)
        XCTAssertNotNil(server.keychainWaitNotice, "the window says what it is waiting for")

        keeper.release()
        try await eventually("the tokens to arrive") { !server.isWaitingForTokens }
        XCTAssertNil(server.keychainWaitNotice, "the line goes when the tokens arrive")
        XCTAssertEqual(server.token, "kept-control")
        XCTAssertEqual(server.operatorToken, "kept-operator")
        XCTAssertEqual(keeper.asked, [name(controlFile), name(operatorFile)], "each is read once")
        XCTAssertFalse(keeper.askedOnMainThread)
    }

    func testNothingIsAcceptedAndNothingListensUntilTheTokensAreRead() async throws {
        var whileWaiting: [Task<Void, Error>] = []
        let harness = try await ControlServerHarness.start(token: "kept-control") { _ in
            let keeper = heldKeeper()
            let server = makeServer(over: keeper)
            // Runs once the harness has asked for its port and is waiting.
            whileWaiting.append(Task {
                try await eventually("the keeper to be asked") { !keeper.asked.isEmpty }
                server.retryListening()
                XCTAssertNil(server.activePort, "no listener is made while the tokens are outstanding")
                XCTAssertFalse(server.isRunning)
                for bearer in ["kept-control", "kept-operator", "", "nil"] {
                    let refused = await server.handle(Self.projects(bearer: bearer))
                    XCTAssertEqual(refused.status, 401, "bearer '\(bearer)'")
                }
                XCTAssertNil(server.regenerateToken(), "there is no token to replace yet")
                keeper.release()
            })
            return server
        }
        defer { harness.stop() }
        for checks in whileWaiting { try await checks.value }

        for bearer in ["kept-control", "kept-operator"] {
            let (status, _) = try await harness.get("/v1/projects", bearer: bearer)
            XCTAssertEqual(status, 200, bearer)
        }
        let (refused, _) = try await harness.get("/v1/projects", bearer: "wrong")
        XCTAssertEqual(refused, 401)
    }

    /// Switched off in Settings before the person answered: the tokens still
    /// arrive, and nothing starts listening for them.
    func testAServerStoppedWhileWaitingDoesNotListenOnceTheTokensArrive() async throws {
        let keeper = heldKeeper()
        let server = makeServer(over: keeper)
        server.start(port: 49_151)
        server.stop()

        keeper.release()
        try await eventually("the tokens to arrive") { !server.isWaitingForTokens }
        XCTAssertNil(server.activePort)
    }

    func testAKeeperThatRefusesStillYieldsTokensForThisRunAndIsLeftAlone() async throws {
        let kept = [name(controlFile): "kept-control", name(operatorFile): "kept-operator"]
        let keeper = MemorySecrets(kept)
        keeper.refuses = true
        let server = makeServer(over: keeper)

        try await eventually("the tokens to arrive") { !server.isWaitingForTokens }
        let token = try XCTUnwrap(server.token)
        XCTAssertFalse(token.isEmpty)
        XCTAssertNotEqual(token, "kept-control")
        XCTAssertNotEqual(server.operatorToken, "kept-operator")
        XCTAssertEqual(keeper.kept, kept)
        let answered = await server.handle(Self.projects(bearer: token))
        XCTAssertEqual(answered.status, 200)
    }

    /// The server and an agent's start both read the operator token, and on a
    /// first launch both may find none: they have to end up with one.
    func testReadersThatBothFindNothingKeptEndUpWithOneToken() {
        let slot = SecretSlot.kept(in: MemorySecrets(), replacing: operatorFile)
        let tokens = OSAllocatedUnfairLock(initialState: Set<String>())
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            let token = KiteloopControlServer.loadOrCreateToken(in: slot)
            tokens.withLock { _ = $0.insert(token) }
        }
        XCTAssertEqual(tokens.withLock { $0.count }, 1)
    }

    /// An agent holding the operator token waits for the keeper when its
    /// session starts, off the main thread — not at its first message, which
    /// the main actor sends.
    func testAnAgentsOperatorTokenIsReadOffTheMainThread() async throws {
        let name = SecretSlot.inHome("operator-token").name
        let keeper = HeldSecrets([name: "kept-operator"])
        let before = SecretHome.keeper
        SecretHome.keeper = keeper
        defer {
            keeper.release()
            SecretHome.keeper = before
        }
        var agent = Agent.defaultCoder
        agent.operatorToolsEnabled = true
        let (runtime, starting) = (ClaudeCodeCLIRuntime(), agent)
        let cwd: URL = directory

        let session = Task { try await runtime.startSession(agent: starting, cwd: cwd, strategy: .fresh) }
        try await eventually("the operator token to be asked for") { keeper.asked.contains(name) }
        keeper.release()

        _ = try await session.value
        XCTAssertFalse(keeper.askedOnMainThread)
    }

    // MARK: - Helpers

    private func name(_ file: URL) -> String { file.path(percentEncoded: false) }

    private func heldKeeper() -> HeldSecrets {
        let keeper = HeldSecrets([name(controlFile): "kept-control", name(operatorFile): "kept-operator"])
        addTeardownBlock { keeper.release() }
        return keeper
    }

    private func makeServer(over keeper: any SecretKeeping) -> KiteloopControlServer {
        KiteloopControlServer(registry: ControlSessionRegistry(),
                              tokenSlot: .kept(in: keeper, replacing: controlFile),
                              operatorTokenSlot: .kept(in: keeper, replacing: operatorFile))
    }

    private static func projects(bearer: String) -> HTTPServer.Request {
        HTTPServer.Request(method: "GET", path: "/v1/projects", query: [:],
                           headers: ["authorization": "Bearer \(bearer)"], body: Data())
    }
}

/// A keeper whose reads wait until the test releases them, as the Keychain's
/// do while its dialog is up.
private final class HeldSecrets: SecretKeeping {
    private struct State {
        var asked: [String] = []
        var askedOnMainThread = false
        var released = false
    }

    private let kept: MemorySecrets
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let answer = DispatchGroup()

    init(_ kept: [String: String]) {
        self.kept = MemorySecrets(kept)
        answer.enter()
    }

    /// The names read so far, in order.
    var asked: [String] { state.withLock { $0.asked } }
    var askedOnMainThread: Bool { state.withLock { $0.askedOnMainThread } }

    /// The person answers the dialog. Every read, waiting or later, goes on.
    func release() {
        let first = state.withLock { state in
            defer { state.released = true }
            return !state.released
        }
        if first { answer.leave() }
    }

    func read(_ name: String) throws -> String? {
        let onMain = Thread.isMainThread
        state.withLock {
            $0.asked.append(name)
            $0.askedOnMainThread = $0.askedOnMainThread || onMain
        }
        answer.wait()
        return try kept.read(name)
    }

    func write(_ value: String, as name: String) throws { try kept.write(value, as: name) }
    func remove(_ name: String) throws { try kept.remove(name) }
}
