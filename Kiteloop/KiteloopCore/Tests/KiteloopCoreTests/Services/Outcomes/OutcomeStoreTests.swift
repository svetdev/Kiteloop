import XCTest
import KiteloopTestSupport
@testable import KiteloopCore
@testable import KiteloopOutcomes

/// The two files on disk: a missing one reads as no outcomes, a change lands
/// in both, a refused change in neither, and an unreadable file is refused
/// rather than read as empty.
final class OutcomeStoreTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var root: URL!
    private var store: OutcomeStore!

    override func setUpWithError() throws {
        root = try makeTemporaryDirectory(prefix: "outcome-store")
        store = OutcomeStore(projectRoot: root)
    }

    private let metric: [String: Any] = ["kind": "metric", "title": "Startup time", "unit": "ms",
                                         "start": 900, "target": 600, "direction": "down"]

    func testAMissingFileIsAnEmptyBook() throws {
        XCTAssertTrue(try store.load().outcomes.isEmpty)
        XCTAssertTrue(store.history().isEmpty)
        XCTAssertEqual(store.fileURL.path(percentEncoded: false), root.appending(path: ".kiteloop/outcomes.json").path(percentEncoded: false))
    }

    func testAChangeIsWrittenToTheFileAndTheHistory() throws {
        let created = try store.update { try $0.create(OutcomeFields(metric), by: "control", at: now) }
        _ = try store.update { try $0.addEvidence(created.id, OutcomeFields(["method": "automated", "value": 800]), by: "ci", at: now) }

        let reread = try store.load()
        XCTAssertEqual(reread.outcomes.first?.evidence.first?.value, 800)
        XCTAssertEqual(OutcomeStatus.status(of: try reread.outcome(created.id)), "onTrack")
        XCTAssertEqual(store.history().map(\.event), [.statusChanged, .evidenceAdded, .created], "newest first")
        XCTAssertEqual(store.history(limit: 1).count, 1)
        XCTAssertEqual(store.history(outcome: "other").count, 0)
    }

    func testARefusedChangeWritesNothing() throws {
        XCTAssertThrowsError(try store.update { try $0.create(OutcomeFields(["kind": "metric", "title": "T"]), by: "c", at: now) })
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.historyURL.path(percentEncoded: false)))
    }

    func testAnUnreadableFileIsRefusedNotReadAsEmpty() throws {
        try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: store.fileURL)

        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual((error as? OutcomeError)?.status, 500)
        }
        XCTAssertTrue(try store.load().outcomes.isEmpty, "moved aside, so the next read starts fresh")
    }
}
