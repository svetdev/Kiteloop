import AppKit
import KiteloopCore
import SwiftUI
import XCTest
@testable import Kiteloop

/// A node of the run in flight as the Autopilot page's trace draws it.
@MainActor
final class AutopilotSpanRowTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func span(_ outcome: ExecutionSpan.SpanOutcome?, ended: Bool = true) -> ExecutionSpan {
        ExecutionSpan(nodeID: "worker", agentName: "Worker", startedAt: start,
                      completedAt: ended ? start.addingTimeInterval(90) : nil, outcome: outcome)
    }

    func testASpanIsBlueWhileItRunsThenTheColourOfHowItEnded() {
        XCTAssertEqual(AutopilotSpanRow.tint(of: span(nil, ended: false)), .blue)
        XCTAssertEqual(AutopilotSpanRow.tint(of: span(.success)), .green)
        XCTAssertEqual(AutopilotSpanRow.tint(of: span(.failed("no work"))), .red)
        XCTAssertEqual(AutopilotSpanRow.tint(of: span(nil)), .gray, "ended without saying how")
    }

    func testOnlyASpanThatEndedHasAMark() {
        XCTAssertEqual(AutopilotSpanRow.symbol(for: .success), "checkmark")
        XCTAssertEqual(AutopilotSpanRow.symbol(for: .failed("no work")), "xmark")
        XCTAssertNil(AutopilotSpanRow.symbol(for: .running))
        XCTAssertNil(AutopilotSpanRow.symbol(for: nil))
    }

    func testEveryKindOfRowIsDrawnOneLineHigh() {
        let rows = [AutopilotSpanRow(span: span(nil, ended: false), isLast: false),
                    AutopilotSpanRow(span: span(.success), isLast: false),
                    AutopilotSpanRow(span: span(.failed("no work")), isLast: true)]

        for row in rows {
            let host = NSHostingView(rootView: row.frame(width: 320))
            host.layoutSubtreeIfNeeded()

            XCTAssertEqual(host.fittingSize.height, 22, "\(row.span.outcome.map { "\($0)" } ?? "running")")
        }
    }
}
