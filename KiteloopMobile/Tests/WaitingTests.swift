import XCTest
@testable import KiteloopMobile

/// The Waiting tab: what each row of the Mac's waiting list opens or is
/// answered with, how long it has waited, and what a memory proposal's yes
/// would do.
final class WaitingTests: XCTestCase {

    private let listing = """
    {"count": 5, "summary": "1 approval · 2 questions",
     "rows": [
      {"id": "p#approval:i1", "kind": "approval", "project": {"id": "p", "name": "alpha", "path": "/w/alpha"},
       "itemId": "i1", "agentId": null, "title": "Needs sign-off", "detail": "i1 — needs sign-off",
       "since": "2026-11-17T09:00:00Z", "gateRefusal": "verify failed on merged tree", "staleFileCount": null,
       "answer": {"method": "POST", "path": "/v1/backlog/approve"}},
      {"id": "p#question:a1", "kind": "prompt", "project": {"id": "p", "name": "alpha", "path": "/w/alpha"},
       "itemId": null, "agentId": "a1", "title": "Builder needs input", "detail": "Run rm -rf build?",
       "since": "2026-11-17T09:40:00Z", "answer": {"method": "POST", "path": "/v1/agents/permission"}},
      {"id": "#config:c9", "kind": "configChange", "project": {"id": "", "name": "Kiteloop", "path": ""},
       "itemId": null, "agentId": null, "title": "PUT /v1/settings", "detail": "{\\"autonomy\\": \\"full\\"}",
       "since": null, "caller": "operator", "answer": {"method": "POST", "path": "/v1/config-changes/c9/answer"}},
      {"id": "p#later:x", "kind": "somethingNewer", "project": {"id": "p", "name": "alpha", "path": "/w/alpha"},
       "title": "A kind from a newer Mac"},
      {"id": "#later:y", "kind": "somethingNewer", "project": {"id": "", "name": "Kiteloop", "path": ""}}
    ]}
    """

    private func rows() throws -> [AttentionRow] {
        try XCTUnwrap(JSONDecoder().decode(AttentionReply.self, from: Data(listing.utf8)).rows)
    }

    // MARK: - Where a row leads

    func testAnItemAtItsGateOpensItsProject() throws {
        let row = try rows()[0]

        let route = try XCTUnwrap(row.route)
        XCTAssertEqual(row.waitingKind, .approval)
        XCTAssertEqual(route.project, "alpha")
        XCTAssertFalse(route.opensChat, "the gate is reviewed on the project screen")
        XCTAssertFalse(row.isAnsweredHere)
    }

    func testAnAgentsCardOpensThatAgentsChat() throws {
        let row = try rows()[1]

        let route = try XCTUnwrap(row.route)
        XCTAssertEqual(row.waitingKind, .prompt)
        XCTAssertEqual(route.agent, "a1")
        XCTAssertTrue(route.opensChat)
    }

    func testASettingsChangeIsAnsweredHereThroughTheCallItNames() throws {
        let row = try rows()[2]

        XCTAssertEqual(row.waitingKind, .configChange)
        XCTAssertTrue(row.isAnsweredHere)
        XCTAssertNil(row.route, "it has no chat and no item to open")
        XCTAssertEqual(row.changeID, "c9")
        XCTAssertEqual(row.projectName, "", "a change that names no open project belongs to none")
    }

    func testAnAlarmIsAcknowledgedHereAndAToDoTickedHere() throws {
        func row(_ fields: String, project: String = #"{"id": "p", "name": "house"}"#) throws -> AttentionRow {
            let json = #"{"id": "x", "project": \#(project), "title": "Water on the floor", \#(fields)}"#
            return try JSONDecoder().decode(AttentionRow.self, from: Data(json.utf8))
        }
        let alarm = try row(#""kind": "alarm", "noticeId": "leak", "answer": {"method": "POST", "path": "/v1/elsewhere"}"#)
        let todo = try row(#""kind": "todo", "todoId": "order-paint""#)

        XCTAssertEqual([alarm.waitingKind, todo.waitingKind], [.alarm, .todo])
        XCTAssertTrue(alarm.isAnsweredHere && todo.isAnsweredHere)
        XCTAssertTrue(alarm.needsAnswer && todo.needsAnswer, "both are counted on the badge")
        XCTAssertNil(alarm.route)
        let acknowledge = try XCTUnwrap(WaitingViewModel.clearing(alarm))
        XCTAssertEqual(acknowledge.path, "/v1/notices/leak/acknowledge", "from its id, not from the path the row names")
        XCTAssertEqual(acknowledge.done, "Water on the floor — acknowledged")
        let done = try XCTUnwrap(WaitingViewModel.clearing(todo))
        XCTAssertEqual(done.path, "/v1/todos/order-paint/done")
        XCTAssertEqual(done.body, ["project": "house"])
        XCTAssertEqual([alarm.waitingKind.label, todo.waitingKind.label], ["Alarm", "To do"])

        XCTAssertNil(WaitingViewModel.clearing(try row(#""kind": "alarm""#)), "an alarm that names no notice")
        XCTAssertNil(WaitingViewModel.clearing(try row(#""kind": "todo", "todoId": "t""#, project: #"{"id": "", "name": "Kiteloop"}"#)),
                     "a to-do with no project has no list to be ticked in")
        XCTAssertNil(WaitingViewModel.clearing(try row(#""kind": "approval", "noticeId": "leak", "todoId": "t""#)))
        XCTAssertNil(WaitingViewModel.clearing(try rows()[2]), "a settings change has its own two answers")
    }

    func testAChangeIsAnsweredOnlyThroughTheCallThatAnswersChanges() throws {
        func row(answering path: String) throws -> AttentionRow {
            let json = #"{"id": "x", "kind": "configChange", "project": {"id": "", "name": "Kiteloop"}, "answer": {"method": "POST", "path": "\#(path)"}}"#
            return try JSONDecoder().decode(AttentionRow.self, from: Data(json.utf8))
        }

        XCTAssertEqual(try row(answering: "/v1/config-changes/6F1C/answer").changeID, "6F1C")
        for other in ["/v1/backlog/approve", "/v1/config-changes/6F1C", "/v1/config-changes/6F1C/answer/more", "/v2/config-changes/6F1C/answer", ""] {
            XCTAssertNil(try row(answering: other).changeID, other)
            XCTAssertFalse(try row(answering: other).isAnsweredHere, other)
        }
    }

    func testAKindThisBuildDoesNotKnowStillOpensItsProject() throws {
        let all = try rows()

        XCTAssertEqual(all[3].waitingKind, .other)
        XCTAssertEqual(all[3].route?.project, "alpha")
        XCTAssertNil(all[4].route, "with no project there is nowhere to open")
        XCTAssertFalse(all[4].isAnsweredHere)
    }

    func testEveryKindHasALabelAndASymbol() {
        let kinds: [AttentionRow.Kind] = [.approval, .question, .plan, .prompt, .stale, .configChange, .other]

        XCTAssertEqual(Set(kinds.map(\.label)).count, kinds.count, "two kinds that read the same cannot be told apart")
        XCTAssertEqual(Set(kinds.map(\.symbol)).count, kinds.count)
    }

    // MARK: - How long

    func testAWaitIsSaidInItsLargestWholeUnit() throws {
        let since = try XCTUnwrap(try rows()[0].waitingSince)

        XCTAssertEqual(WaitingAge.line(since: since, now: since.addingTimeInterval(20)), "Just now")
        XCTAssertEqual(WaitingAge.line(since: since, now: since.addingTimeInterval(59 * 60 + 59)), "59 min")
        XCTAssertEqual(WaitingAge.line(since: since, now: since.addingTimeInterval(60 * 60)), "1 h")
        XCTAssertEqual(WaitingAge.line(since: since, now: since.addingTimeInterval(23 * 3600 + 3599)), "23 h")
        XCTAssertEqual(WaitingAge.line(since: since, now: since.addingTimeInterval(3 * 86400 + 5)), "3 d")
        XCTAssertEqual(WaitingAge.line(since: since, now: since.addingTimeInterval(-30)), "Just now",
                       "a Mac whose clock runs ahead is not a negative wait")
    }

    func testARowWhoseNoticeIsGoneSaysOnlyThatItWaits() throws {
        let row = try rows()[2]

        XCTAssertNil(row.waitingSince)
        XCTAssertEqual(WaitingAge.line(since: nil, now: Date()), "Waiting")
    }

    // MARK: - Memory proposals

    private func proposals() throws -> [MemoryProposalInfo] {
        let json = """
        {"project": "alpha", "count": 4, "proposals": [
          {"id": "1", "agent": "builder", "status": "pending", "source": "agent", "operation": "add",
           "content": "The build script lives at scripts/make-release.sh.", "rationale": null, "evidence": null},
          {"id": "2", "agent": "builder", "source": "librarian", "operation": "delete", "topics": ["legacy-deploy-path"],
           "content": "The old deploy path no longer exists.", "rationale": "Contradicted.", "evidence": "No reference."},
          {"id": "3", "agent": "builder", "source": "librarian", "operation": "merge", "topics": ["a", "b"]},
          {"id": "4", "source": "librarian", "operation": "archive"}
        ]}
        """
        return try XCTUnwrap(JSONDecoder().decode(MemoryProposalsReply.self, from: Data(json.utf8)).proposals)
    }

    func testAProposalSaysWhatYesWouldDo() throws {
        let all = try proposals()

        XCTAssertEqual(all.map(\.effect), ["Remember a new fact", "Delete legacy-deploy-path", "Merge a, b into one fact", "Archive a fact"])
        XCTAssertEqual(all.map(\.removes), [false, true, false, true])
    }

    func testAProposalNamesWhoMadeIt() throws {
        let all = try proposals()

        XCTAssertEqual(all[0].proposer, "builder")
        XCTAssertEqual(all[1].proposer, "Librarian, for builder")
        XCTAssertEqual(all[3].proposer, "Librarian, for an agent")
    }

    func testTheSameProposalIdInTwoProjectsIsTwoRows() throws {
        let one = try proposals()[0]

        XCTAssertNotEqual(PendingProposal(project: "alpha", proposal: one).id, PendingProposal(project: "beta", proposal: one).id)
    }

    // MARK: - What an answer says back

    func testAnAnswerSaysWhatBecameOfIt() throws {
        let removal = try proposals()[1]

        XCTAssertEqual(WaitingViewModel.changeConfirmation(title: "PUT /v1/settings", approve: true), "PUT /v1/settings — approved and applied")
        XCTAssertEqual(WaitingViewModel.changeConfirmation(title: "", approve: false), "The change — declined, nothing changed")
        XCTAssertEqual(WaitingViewModel.proposalConfirmation(removal, approve: true), "Delete legacy-deploy-path — done")
        XCTAssertEqual(WaitingViewModel.proposalConfirmation(removal, approve: false), "Proposal rejected, memory unchanged")
    }

    @MainActor
    func testTheBadgeCountsRowsAndProposalsTogether() throws {
        let model = WaitingViewModel()
        model.rows = try rows()
        XCTAssertTrue(model.quiet.isEmpty)
        model.proposals = try proposals().map { PendingProposal(project: "alpha", proposal: $0) }

        XCTAssertEqual(model.count, 9)
    }

    @MainActor
    func testItemsGoneQuietAreListedApartAndLeftOffTheBadge() throws {
        let json = """
        {"rows": [
          {"id": "p#stale:i3", "kind": "stale", "project": {"id": "p", "name": "alpha"}, "itemId": "i3", "title": "Old idea"},
          {"id": "p#question:a1", "kind": "question", "project": {"id": "p", "name": "alpha"}, "agentId": "a1"},
          {"id": "p#stale:i4", "kind": "stale", "project": {"id": "p", "name": "alpha"}, "itemId": "i4"}
        ]}
        """
        let model = WaitingViewModel()
        model.rows = try XCTUnwrap(JSONDecoder().decode(AttentionReply.self, from: Data(json.utf8)).rows)

        XCTAssertEqual(model.asking.map(\.id), ["p#question:a1"])
        XCTAssertEqual(model.quiet.map(\.id), ["p#stale:i3", "p#stale:i4"])
        XCTAssertEqual(model.count, 1, "nothing is held up on a quiet item, so the badge does not count it")
        XCTAssertEqual(model.quiet[0].route?.project, "alpha", "it still opens its project")
    }
}
