import Foundation
import KiteloopFoundation

/// The notices, in `~/.kiteloop/notices.jsonl`, readable by this user alone.
/// A notice is one line when it is raised and another each time it is sent
/// again or acknowledged; read back, the later line for an id stands.
package struct NoticeLog: Sendable {
    package let url: URL

    package init(url: URL = KiteloopHome.url.appending(path: ".kiteloop/notices.jsonl")) {
        self.url = url
    }

    package func append(_ notice: Notice) {
        guard var line = try? Self.encoder.encode(notice) else { return }
        line.append(0x0A)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let url = url
        // As the routines' ledger does: the append waits for the drive, so it
        // leaves the caller's thread for the one queue that writes notices.
        Self.writes.async {
            let path = url.path(percentEncoded: false)
            if !FileManager.default.fileExists(atPath: path) {
                FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            try? AtomicFileWriter.append(line, to: url)
        }
    }

    private static let writes = DispatchQueue(label: "ai.kasatkin.kiteloop.notices")

    /// Returns once every notice handed to `append` so far is on the drive.
    package static func flush() { writes.sync {} }

    /// Every notice on file, oldest first, each as its last line left it,
    /// within the bounds the routines' ledger keeps.
    package func all(now: Date = Date()) -> [Notice] {
        Self.flush()
        return Self.fold(AtomicFileWriter.loadLines(from: url, as: Notice.self), now: now)
    }

    package func notice(_ id: String, now: Date = Date()) -> Notice? {
        all(now: now).last { $0.id == id }
    }

    static func fold(_ lines: [Notice], now: Date) -> [Notice] {
        var order: [String] = []
        var latest: [String: Notice] = [:]
        for line in lines {
            if latest[line.id] == nil { order.append(line.id) }
            latest[line.id] = line
        }
        let oldest = now.addingTimeInterval(-RoutineStore.retentionAge)
        return order.compactMap { latest[$0] }
            .filter { $0.at >= oldest }
            .suffix(RoutineStore.retentionLimit)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
}
