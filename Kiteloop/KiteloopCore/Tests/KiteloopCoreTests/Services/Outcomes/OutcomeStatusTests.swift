import XCTest
@testable import KiteloopCore
@testable import KiteloopOutcomes

/// The statuses computed from evidence: a test case's cells and roll-up, and
/// a metric read off its readings, guard included.
final class OutcomeStatusTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Test case

    private func testCase(axes: [String: [String]]?) -> Outcome {
        var outcome = Outcome(id: "playback-starts", kind: .testCase, title: "Playback starts", at: now)
        outcome.scenario = "Tap play on a cold launch"
        outcome.axes = axes
        return outcome
    }

    private func result(_ result: CellResult, _ cell: [String: String], to outcome: inout Outcome) {
        var evidence = OutcomeEvidence(id: "ev-\(outcome.evidence.count)", at: now, by: "control", method: .automated)
        evidence.cell = cell
        evidence.result = result
        outcome.evidence.append(evidence)
    }

    func testCellsAreEveryCombinationOfTheAxesInNameOrder() {
        let cells = OutcomeStatus.combinations(["platform": ["ios", "android"], "network": ["wifi", "cellular"]])
        XCTAssertEqual(cells, [
            ["network": "wifi", "platform": "ios"], ["network": "wifi", "platform": "android"],
            ["network": "cellular", "platform": "ios"], ["network": "cellular", "platform": "android"]
        ])
        XCTAssertEqual(OutcomeStatus.combinations([:]), [[:]], "no axes is one cell")
    }

    func testATestCaseWithNoEvidenceIsNotVerified() {
        let outcome = testCase(axes: ["platform": ["ios", "android"]])
        XCTAssertEqual(OutcomeStatus.status(of: outcome), "notVerified")
        XCTAssertEqual(OutcomeStatus.cells(of: outcome).map(\.status), [.notVerified, .notVerified])
    }

    func testOneCellPassingOfTwoIsPartial() {
        var outcome = testCase(axes: ["platform": ["ios", "android"]])
        result(.pass, ["platform": "ios"], to: &outcome)
        XCTAssertEqual(OutcomeStatus.status(of: outcome), "partial")
    }

    func testEveryCellPassingIsPassing() {
        var outcome = testCase(axes: ["platform": ["ios", "android"]])
        result(.pass, ["platform": "ios"], to: &outcome)
        result(.pass, ["platform": "android"], to: &outcome)
        XCTAssertEqual(OutcomeStatus.status(of: outcome), "passing")
    }

    func testAnyCellFailingIsFailingAndTheLatestEvidenceForACellWins() {
        var outcome = testCase(axes: ["platform": ["ios", "android"]])
        result(.pass, ["platform": "ios"], to: &outcome)
        result(.pass, ["platform": "android"], to: &outcome)
        result(.fail, ["platform": "android"], to: &outcome)
        XCTAssertEqual(OutcomeStatus.status(of: outcome), "failing")
        XCTAssertEqual(OutcomeStatus.cells(of: outcome).map(\.status), [.passing, .failing])

        result(.pass, ["platform": "android"], to: &outcome)
        XCTAssertEqual(OutcomeStatus.status(of: outcome), "passing", "a later pass replaces the failure")
    }

    func testABlockedCellBesidePassingOnesIsBlocked() {
        var outcome = testCase(axes: ["platform": ["ios", "android"]])
        result(.pass, ["platform": "ios"], to: &outcome)
        result(.blocked, ["platform": "android"], to: &outcome)
        XCTAssertEqual(OutcomeStatus.cells(of: outcome).map(\.status), [.passing, .blocked])
        XCTAssertEqual(OutcomeStatus.status(of: outcome), "blocked")
    }

    func testABlockedCellBesideAnUnverifiedOneIsPartial() {
        var outcome = testCase(axes: ["platform": ["ios", "android", "web"]])
        result(.pass, ["platform": "ios"], to: &outcome)
        result(.blocked, ["platform": "android"], to: &outcome)
        XCTAssertEqual(OutcomeStatus.status(of: outcome), "partial")
    }

    func testATestCaseWithNoAxesIsOneCell() {
        var outcome = testCase(axes: nil)
        result(.pass, [:], to: &outcome)
        XCTAssertEqual(OutcomeStatus.status(of: outcome), "passing")
    }

    // MARK: - Metric

    private func metric(start: Double? = 100, target: Double = 50, direction: MetricDirection = .down,
                        isGuard: Bool = false, readings: [Double]) -> Outcome {
        var outcome = Outcome(id: "startup-time", kind: .metric, title: "Startup time", at: now)
        outcome.unit = "ms"
        outcome.start = start
        outcome.target = target
        outcome.direction = direction
        outcome.isGuard = isGuard
        for (index, value) in readings.enumerated() {
            var evidence = OutcomeEvidence(id: "ev-\(index)", at: now, by: "control", method: .automated)
            evidence.value = value
            outcome.evidence.append(evidence)
        }
        return outcome
    }

    func testAMetricWithNoReadingsHasNoData() {
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [])), .noData)
    }

    func testMovingTowardTheTargetIsOnTrack() {
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [90])), .onTrack, "first reading, against start")
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [90, 80])), .onTrack)
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(target: 200, direction: .up, readings: [110, 150])), .onTrack)
    }

    func testReachingTheTargetIsMet() {
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [80, 50])), .met)
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [80, 40])), .met, "past it counts")
    }

    func testMovingAwayFromTheTargetIsRegressed() {
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [80, 85])), .regressed)
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [110])), .regressed, "worse than start")
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [50, 60])), .regressed, "met, then lost")
    }

    func testRegressedIsMeasuredAgainstTheBestReadingSoFar() {
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [60, 70, 65])), .regressed,
                       "better than the last reading, still worse than the best")
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [60, 70, 60])), .onTrack, "back to the best")
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(target: 200, direction: .up, readings: [150, 120, 140])), .regressed)
    }

    // MARK: - Blockers

    func testABlockerIsResolvedAtItsKindsGoodEnd() {
        var hypothesis = Outcome(id: "h", kind: .hypothesis, title: "H", at: now)
        var deliverable = Outcome(id: "d", kind: .deliverable, title: "D", at: now)
        deliverable.blockedBy = ["h", "g"]
        let guarded = metric(start: 0, target: 0, isGuard: true, readings: [0])
        var renamedGuard = guarded
        renamedGuard.id = "g"
        XCTAssertEqual(OutcomeStatus.blockedOn(deliverable, in: [hypothesis, deliverable, renamedGuard]), ["h"])
        hypothesis.judgement = "refuted"
        XCTAssertEqual(OutcomeStatus.blockedOn(deliverable, in: [hypothesis, deliverable, renamedGuard]), [])
        XCTAssertFalse(OutcomeStatus.isResolved(metric(readings: [80])))
        XCTAssertTrue(OutcomeStatus.isResolved(metric(readings: [50])))
    }

    func testHoldingIsOnTrackUntilTheStallWindowThenStalled() {
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [80, 80])), .onTrack)
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [90, 80, 80, 80])), .stalled)
        XCTAssertEqual(OutcomeStatus.metricStatus(of: metric(readings: [80, 80, 80, 70])), .onTrack, "moving again")
    }

    func testAGuardHoldsOrIsBreached() {
        let held = metric(start: 0, target: 0, isGuard: true, readings: [0, 0, 0, 0])
        XCTAssertEqual(OutcomeStatus.metricStatus(of: held), .onTrack, "a guard holding never stalls or is met")
        let breached = metric(start: 0, target: 0, isGuard: true, readings: [0, 2])
        XCTAssertEqual(OutcomeStatus.metricStatus(of: breached), .regressed)
        let floor = metric(start: 99, target: 99, direction: .up, isGuard: true, readings: [99.5, 98])
        XCTAssertEqual(OutcomeStatus.metricStatus(of: floor), .regressed)
    }

    // MARK: - Judged kinds

    func testAJudgedKindReadsItsJudgementOrWhereItStarts() {
        var hypothesis = Outcome(id: "h", kind: .hypothesis, title: "H", at: now)
        XCTAssertEqual(OutcomeStatus.status(of: hypothesis), "open")
        hypothesis.judgement = "supported"
        XCTAssertEqual(OutcomeStatus.status(of: hypothesis), "supported")
        XCTAssertEqual(OutcomeStatus.status(of: Outcome(id: "d", kind: .deliverable, title: "D", at: now)), "planned")
    }
}
