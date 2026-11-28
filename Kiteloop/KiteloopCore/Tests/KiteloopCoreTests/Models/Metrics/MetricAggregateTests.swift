import XCTest
@testable import KiteloopCore
@testable import KiteloopAgents
@testable import KiteloopMetrics

/// The shapes an aggregate over the metric index answers in, and the
/// averages they derive.
final class MetricAggregateTests: XCTestCase {

    private func group(runs: Int, producedWork: Int) -> RunAggregate {
        RunAggregate(key: "M", runs: runs, costUSD: 12, derivedCostUSD: nil, durationSeconds: 600,
                     reviewerRetries: 3, merged: producedWork, producedWork: producedWork, usage: nil, runsWithUsage: 0)
    }

    func testEveryGroupingButTheTotalNamesTheColumnItGroupsOn() {
        let columns = Dictionary(uniqueKeysWithValues: MetricGrouping.allCases.map { ($0, $0.column) })
        XCTAssertEqual(columns, [.size: "declared_size", .epic: "epic", .outcome: "outcome", .project: "project_id",
                                 .day: "day", .model: "model", .role: "role", .total: nil])
    }

    func testOnlyTheRoleGroupsTurns() {
        XCTAssertEqual(MetricGrouping.allCases.filter(\.isTurnDimension), [.role])
        XCTAssertEqual(MetricGrouping.unknownKey, "unknown")
    }

    func testAveragesAreTakenOverTheRunsAndCostPerItemOverTheRunsThatProducedWork() {
        let some = group(runs: 4, producedWork: 3)
        XCTAssertEqual(some.avgCostUSD, 3)
        XCTAssertEqual(some.avgDurationSeconds, 150)
        XCTAssertEqual(some.avgReviewerRetries, 0.75)
        XCTAssertEqual(some.costPerProducedRunUSD, 4)
    }

    func testAnEmptyGroupHasNoAveragesAndAGroupThatBuiltNothingHasNoCostPerItem() {
        let none = group(runs: 0, producedWork: 0)
        XCTAssertNil(none.avgCostUSD)
        XCTAssertNil(none.avgDurationSeconds)
        XCTAssertNil(none.avgReviewerRetries)
        XCTAssertNil(group(runs: 2, producedWork: 0).costPerProducedRunUSD)
    }

    func testARunHasATranscriptOnceAnythingWasIndexedForIt() {
        func summary(records: Int) -> RunTranscriptSummary {
            RunTranscriptSummary(runID: "r1", projectID: "p", itemID: "i1", title: "An item", executionID: nil,
                                 completedAt: Date(timeIntervalSince1970: 0), outcome: "merged", producedWork: true,
                                 recordCount: records, roleRecordCount: 0, agentRecordCount: 0,
                                 closingMessage: nil, closingMessageAt: nil)
        }
        XCTAssertFalse(summary(records: 0).hasTranscript)
        XCTAssertTrue(summary(records: 1).hasTranscript)
    }

    func testTwoTurnGroupsAreTheSameOnlyWhenTheirTokensAreToo() {
        func turns(output: Int) -> TurnAggregate {
            TurnAggregate(key: "reviewer", turns: 2, costUSD: 1.5, derivedCostUSD: 1.4, durationSeconds: 90,
                          usage: TokenUsage(inputTokens: 10, outputTokens: output), turnsWithUsage: 2)
        }
        XCTAssertEqual(turns(output: 5), turns(output: 5))
        XCTAssertNotEqual(turns(output: 5), turns(output: 6))
    }

    func testATranscriptLineKeepsWhoSaidItAndWhatKindItWas() {
        let line = TranscriptEntry(id: "m1", projectID: "p", executionID: "e1", role: "worker", agentID: "a1",
                                   sender: .agent, kind: .toolCall, toolName: "Bash",
                                   recordedAt: Date(timeIntervalSince1970: 0), text: nil, byteCount: 412)
        XCTAssertEqual(line.sender.rawValue, "agent")
        XCTAssertEqual(line.kind.rawValue, "toolCall")
        XCTAssertEqual(line.toolName, "Bash")
        XCTAssertNil(line.text, "a tool call is indexed without its payload")
        XCTAssertEqual(line.byteCount, 412)
    }
}
