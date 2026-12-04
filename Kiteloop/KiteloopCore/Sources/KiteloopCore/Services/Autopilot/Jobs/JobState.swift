import Foundation

/// One `flow:job` item's run, as `.kiteloop/jobs/<item>/state.json` records it.
///
/// Written when the job starts and at each change of phase, so a relaunched
/// app knows what it was watching: the pid and the kernel's start time for it
/// tell the same process from a later one that reused the number.
package struct JobState: Codable, Equatable, Sendable {
    package enum Phase: String, Codable, Sendable, CaseIterable {
        /// The command is running.
        case running
        /// The command exited 0 and the item's verify is running.
        case verifying
        /// Exited 0, verify passed, `commit:` paths committed, item done.
        case succeeded
        /// Exited non-zero, or the verify or the commit failed.
        case failed
        /// Ran past its `timeout:` and was stopped.
        case timedOut = "timed-out"
        /// Stopped by a person, from the Backlog or the control API.
        case cancelled
        /// Gone with no exit recorded — the app was not there to see it end.
        case lost

        /// Whether the job is over, whatever the outcome.
        package var isFinished: Bool { self != .running && self != .verifying }
    }

    package var itemID: String
    /// The command as it was started, from the committed detail file.
    package var command: String
    package var pid: Int32
    /// The kernel's start time for `pid`, read right after the spawn. Nil when
    /// it could not be read, in which case the pid alone identifies the job.
    package var processStartedAt: Date?
    package var startedAt: Date
    package var endedAt: Date?
    package var exitCode: Int32?
    package var phase: Phase
    /// Why it ended where it did, in a sentence — what the item's blocked
    /// reason and Notes quote.
    package var reason: String?
    /// The paths committed on success, as the committed detail named them
    /// when the job started — an edit to the detail mid-run changes nothing.
    package var commitPaths: [String]?
    /// The `timeout:` it started with.
    package var timeout: TimeInterval?
    /// The slot it was started in (`JobSlots`); nil in a state written before
    /// a project had two, which reads as long.
    package var slot: JobSlot?

    package init(itemID: String, command: String, pid: Int32, processStartedAt: Date?, startedAt: Date,
                 endedAt: Date? = nil, exitCode: Int32? = nil, phase: Phase = .running, reason: String? = nil,
                 commitPaths: [String]? = nil, timeout: TimeInterval? = nil, slot: JobSlot? = nil) {
        self.itemID = itemID
        self.command = command
        self.pid = pid
        self.processStartedAt = processStartedAt
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.exitCode = exitCode
        self.phase = phase
        self.reason = reason
        self.commitPaths = commitPaths
        self.timeout = timeout
        self.slot = slot
    }

    /// How long it has run, or ran.
    package func elapsed(now: Date) -> TimeInterval {
        max(0, (endedAt ?? now).timeIntervalSince(startedAt))
    }
}

/// Where one job keeps its files: `.kiteloop/jobs/<item>/` — gitignored
/// (`KiteloopProject.requiredGitignoreEntries`).
package struct JobFiles: Sendable {
    package let directory: URL

    package init(projectRoot: URL, itemID: String) {
        directory = Self.root(projectRoot: projectRoot).appending(path: itemID, directoryHint: .isDirectory)
    }

    package static func root(projectRoot: URL) -> URL {
        projectRoot.appending(path: ".kiteloop/jobs", directoryHint: .isDirectory)
    }

    /// The command's stdout and stderr, together.
    package var log: URL { directory.appending(path: "log") }
    package var state: URL { directory.appending(path: "state.json") }
    /// The exit status, written by the wrapper shell when the command ends —
    /// read after a relaunch, when the app is no longer the job's parent and
    /// cannot wait for it.
    package var exitStatus: URL { directory.appending(path: "exit") }
}

/// Reading and writing the job files.
package enum JobStore {

    package static func load(_ files: JobFiles) -> JobState? {
        guard let data = try? Data(contentsOf: files.state) else { return nil }
        return try? decoder.decode(JobState.self, from: data)
    }

    package static func save(_ state: JobState, to files: JobFiles) throws {
        try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
        try encoder.encode(state).write(to: files.state, options: .atomic)
    }

    /// Every job the project has a state file for, oldest start first.
    package static func all(projectRoot: URL) -> [JobState] {
        let root = JobFiles.root(projectRoot: projectRoot)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        return names.compactMap { load(JobFiles(projectRoot: projectRoot, itemID: $0)) }
            .sorted { $0.startedAt < $1.startedAt }
    }

    /// The exit status the wrapper wrote, or nil when the command has not
    /// ended — or ended without the wrapper seeing it.
    package static func recordedExit(_ files: JobFiles) -> Int32? {
        guard let data = try? Data(contentsOf: files.exitStatus) else { return nil }
        return Int32(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The last `lines` lines of the log, read from at most its last
    /// `maxBytes` — a multi-hour log is not read whole to show its tail.
    package static func logTail(_ files: JobFiles, lines: Int = 20, maxBytes: Int = 64 * 1024) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: files.log) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        var all = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if all.last == "" { all.removeLast() }
        if start > 0, !all.isEmpty { all.removeFirst() }  // a line cut by the window
        return Array(all.suffix(lines))
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
