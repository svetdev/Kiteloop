import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents

/// A chat owns the CLI session it answers from. These hold the three rules
/// that follow from it: which chat an agent comes back to, where an id kept
/// under an agent's *name* goes when it is moved onto the chats, and how a
/// session that is no longer on disk is told from one that is.
final class SessionOwnershipTests: XCTestCase {
    private var projectDir: URL!

    override func setUpWithError() throws {
        projectDir = try makeTemporaryDirectory(prefix: "session-ownership")
    }

    private func chat(_ store: SessionStore, agent: String, at seconds: TimeInterval,
                      routine: String? = nil, sessionID: String? = nil) -> ChatSession {
        var chat = store.createSession(agentID: agent, routine: routine)
        chat.lastMessageAt = Date(timeIntervalSince1970: seconds)
        chat.messageCount = 1
        chat.claudeSessionID = sessionID
        store.updateSession(chat)
        return chat
    }

    // MARK: - The chat an agent comes back to

    func testARoutinesRunIsNotTheChatItsAgentComesBackTo() {
        let store = SessionStore(projectDir: projectDir)
        let mine = chat(store, agent: "a", at: 100)
        let run = chat(store, agent: "a", at: 200, routine: "Morning brief")

        XCTAssertEqual(store.sessions(for: "a").first?.id, run.id, "the run is the newest chat")
        XCTAssertEqual(store.openSession(for: "a")?.id, mine.id)
    }

    func testAnAgentWithOnlyRoutineRunsHasNoChatToComeBackTo() {
        let store = SessionStore(projectDir: projectDir)
        _ = chat(store, agent: "a", at: 100, routine: "Morning brief")
        XCTAssertNil(store.openSession(for: "a"))
    }

    func testARoutinesMarkSurvivesAReload() {
        _ = chat(SessionStore(projectDir: projectDir), agent: "a", at: 100, routine: "Morning brief")
        XCTAssertEqual(SessionStore(projectDir: projectDir).sessions(for: "a").first?.routine, "Morning brief")
    }

    func testAnIndexWrittenBeforeRoutinesWereMarkedDecodesAsAPersonsChat() throws {
        let json = """
        {"id":"\(UUID().uuidString)","agentID":"a","createdAt":0,"title":"Old chat",
         "lastMessageAt":0,"messageCount":2,"claudeSessionID":"s-1"}
        """
        XCTAssertNil(try JSONDecoder().decode(ChatSession.self, from: Data(json.utf8)).routine)
    }

    // MARK: - Ids kept by agent name

    func testAnIdKeptUnderANameGoesToThatAgentsNewestChat() {
        let store = SessionStore(projectDir: projectDir)
        let older = chat(store, agent: "id-1", at: 100, sessionID: "placeholder")
        let newest = chat(store, agent: "id-1", at: 200)

        store.adopt(sessionIDsByName: ["Claude": "cli-1"], agents: [("id-1", "Claude")])

        let chats = SessionStore(projectDir: projectDir).sessions(for: "id-1")
        XCTAssertEqual(chats.first { $0.id == newest.id }?.claudeSessionID, "cli-1")
        XCTAssertEqual(chats.first { $0.id == older.id }?.claudeSessionID, "placeholder", "no other chat is touched")
    }

    /// Two agents of one name wrote to one entry; the last to answer wrote
    /// last, and its chat is the newer.
    func testTwoAgentsOfOneNameDoNotBothTakeTheId() {
        let store = SessionStore(projectDir: projectDir)
        let first = chat(store, agent: "builder-1", at: 100)
        let second = chat(store, agent: "builder-2", at: 300)

        store.adopt(sessionIDsByName: ["Builder": "cli-9"],
                    agents: [("builder-1", "Builder"), ("builder-2", "Builder")])

        XCTAssertEqual(store.sessions(for: "builder-2").first?.claudeSessionID, "cli-9")
        XCTAssertNil(store.sessions(for: "builder-1").first?.claudeSessionID)
        XCTAssertEqual(store.sessions(for: "builder-1").first?.id, first.id)
        XCTAssertEqual(store.sessions(for: "builder-2").first?.id, second.id)
    }

    func testAnIdUnderANameNoAgentCarriesIsDropped() {
        let store = SessionStore(projectDir: projectDir)
        _ = chat(store, agent: "id-1", at: 100)

        store.adopt(sessionIDsByName: ["Gone": "cli-1", "Claude": ""], agents: [("id-1", "Claude")])

        XCTAssertNil(store.sessions(for: "id-1").first?.claudeSessionID)
    }

    // MARK: - A session that is still on disk

    func testASessionIsFoundInWhicheverProjectFolderHoldsIt() throws {
        let config = try makeTemporaryDirectory(prefix: "claude-config")
        let folder = config.appending(path: "projects/-Users-someone-repo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: config.appending(path: "projects/-Users-someone-other"), withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: "abc-123.jsonl"))

        XCTAssertTrue(ClaudeSessionFiles.exists("abc-123", configDirectory: config))
        XCTAssertFalse(ClaudeSessionFiles.exists("abc-999", configDirectory: config))
        XCTAssertFalse(ClaudeSessionFiles.exists("", configDirectory: config))
    }

    func testNothingIsFoundWhereTheCLIHasNeverRun() throws {
        let config = try makeTemporaryDirectory(prefix: "claude-config-empty")
        XCTAssertFalse(ClaudeSessionFiles.exists("abc-123", configDirectory: config))
    }

    // MARK: - Whose call a usage block is

    func testACallOfTheSessionsOwnConversationIsToldFromASubagents() throws {
        let own = #"{"type":"assistant","message":{"usage":{"input_tokens":3,"cache_read_input_tokens":40000}},"parent_tool_use_id":null}"#
        let subagent = #"{"type":"assistant","message":{"usage":{"input_tokens":5,"cache_read_input_tokens":900}},"parent_tool_use_id":"toolu_1"}"#

        let ownCall = try XCTUnwrap(StreamEvent.assistantCall(inLine: own))
        XCTAssertTrue(ownCall.ownConversation)
        XCTAssertEqual(ownCall.usage.cacheReadTokens, 40000)
        XCTAssertEqual(StreamEvent.assistantCall(inLine: subagent)?.ownConversation, false)
        XCTAssertNil(StreamEvent.assistantCall(inLine: #"{"type":"user","message":{"usage":{"input_tokens":5}}}"#))
    }
}
