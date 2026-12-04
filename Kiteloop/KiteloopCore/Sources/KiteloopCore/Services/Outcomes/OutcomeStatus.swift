import Foundation

/// An outcome's status: the judgement for a hypothesis or a deliverable, and
/// for a test case or a metric a reading of its evidence, computed on every
/// call and never stored.
///
/// **Test case.** Its cells are every combination of its axes' values (one
/// cell, `{}`, with no axes). A cell reads its latest evidence — the last one
/// posted for exactly that combination: `pass` is passing, `fail` failing,
/// `blocked` blocked, none at all `notVerified`. The case is `failing` when
/// any cell fails, `passing` when all pass, `blocked` when every cell that
/// does not pass is blocked, `notVerified` when none has evidence, and
/// `partial` otherwise.
///
/// **Metric.** Its readings are the `value`s of its evidence in the order they
/// were posted. Checked in this order:
/// - no reading: `noData`;
/// - a guard: `regressed` when the latest reading is past its target on the
///   wrong side (above it for `down`, below it for `up`), else `onTrack`;
/// - the latest reading at or past the target: `met`;
/// - the latest reading worse than the best one before it — `start` and every
///   earlier reading, best meaning nearest the target: `regressed`;
/// - the last `stallWindow` readings all equal: `stalled`;
/// - otherwise `onTrack` — moving toward the target, or holding for fewer
///   than `stallWindow` readings.
package enum OutcomeStatus {

    /// How many equal readings in a row read as no movement at all.
    package static let stallWindow = 3

    /// One cell of a test case and what its latest evidence says.
    package struct Cell: Equatable, Sendable {
        package var cell: [String: String]
        package var status: TestCellStatus
        package var evidence: OutcomeEvidence?
    }

    package static func status(of outcome: Outcome) -> String {
        switch outcome.kind {
        case .hypothesis, .deliverable:
            return outcome.judgement ?? outcome.kind.judgedStatuses.first ?? ""
        case .testCase:
            return testCaseStatus(cells(of: outcome)).rawValue
        case .metric:
            return metricStatus(of: outcome).rawValue
        }
    }

    // MARK: - Blockers

    /// Whether an outcome has reached the end it was after: a hypothesis
    /// judged either way, a deliverable shipped, a test case passing, a
    /// metric met — or, for a guard, holding.
    package static func isResolved(_ outcome: Outcome) -> Bool {
        let status = status(of: outcome)
        switch outcome.kind {
        case .hypothesis: return ["supported", "refuted", "inconclusive"].contains(status)
        case .deliverable: return status == DeliverableStatus.shipped.rawValue
        case .testCase: return status == TestCaseStatus.passing.rawValue
        case .metric:
            return status == (outcome.isGuard == true ? MetricStatus.onTrack : MetricStatus.met).rawValue
        }
    }

    /// The outcomes in `blockedBy` that are not resolved yet, in the order named.
    package static func blockedOn(_ outcome: Outcome, in outcomes: [Outcome]) -> [String] {
        outcome.blockedBy.filter { id in
            outcomes.first(where: { $0.id == id }).map { !isResolved($0) } ?? false
        }
    }

    // MARK: - Test case

    /// Every combination of the axes, axes taken in name order and each
    /// axis's values in the order given.
    package static func combinations(_ axes: [String: [String]]) -> [[String: String]] {
        axes.keys.sorted().reduce([[:]]) { partial, axis in
            partial.flatMap { cell in
                (axes[axis] ?? []).map { value in cell.merging([axis: value]) { _, new in new } }
            }
        }
    }

    package static func cells(of outcome: Outcome) -> [Cell] {
        combinations(outcome.axes ?? [:]).map { cell in
            let latest = outcome.evidence.last { ($0.cell ?? [:]) == cell && $0.result != nil }
            return Cell(cell: cell, status: cellStatus(latest?.result), evidence: latest)
        }
    }

    private static func cellStatus(_ result: CellResult?) -> TestCellStatus {
        switch result {
        case .pass: return .passing
        case .fail: return .failing
        case .blocked: return .blocked
        case nil: return .notVerified
        }
    }

    package static func testCaseStatus(_ cells: [Cell]) -> TestCaseStatus {
        let statuses = cells.map(\.status)
        if statuses.contains(.failing) { return .failing }
        if statuses.allSatisfy({ $0 == .passing }) { return .passing }
        if statuses.allSatisfy({ $0 == .passing || $0 == .blocked }) { return .blocked }
        if statuses.allSatisfy({ $0 == .notVerified }) { return .notVerified }
        return .partial
    }

    // MARK: - Metric

    package static func readings(of outcome: Outcome) -> [OutcomeEvidence] {
        outcome.evidence.filter { $0.value != nil }
    }

    package static func metricStatus(of outcome: Outcome) -> MetricStatus {
        let values = readings(of: outcome).compactMap(\.value)
        guard let latest = values.last, let target = outcome.target else { return .noData }
        let better = outcome.direction ?? .down
        if outcome.isGuard == true {
            return isBetterOrEqual(latest, than: target, better) ? .onTrack : .regressed
        }
        if isBetterOrEqual(latest, than: target, better) { return .met }
        if let best = best(of: values.dropLast() + [outcome.start].compactMap { $0 }, better),
           !isBetterOrEqual(latest, than: best, better) {
            return .regressed
        }
        return isStalled(values) ? .stalled : .onTrack
    }

    /// The reading nearest the target in `better`'s direction.
    private static func best(of values: [Double], _ better: MetricDirection) -> Double? {
        better == .down ? values.min() : values.max()
    }

    /// Whether `value` is at `reference` or on the better side of it.
    private static func isBetterOrEqual(_ value: Double, than reference: Double, _ better: MetricDirection) -> Bool {
        better == .down ? value <= reference : value >= reference
    }

    private static func isStalled(_ values: [Double]) -> Bool {
        guard values.count >= stallWindow else { return false }
        let window = values.suffix(stallWindow)
        return window.allSatisfy { $0 == window.first }
    }
}
