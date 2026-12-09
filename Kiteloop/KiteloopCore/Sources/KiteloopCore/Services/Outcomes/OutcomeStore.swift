import Foundation
import KiteloopFoundation

/// Where a project keeps its outcomes: `.kiteloop/outcomes.json` — the
/// outcomes and the proposals still pending — and
/// `.kiteloop/outcomes-history.jsonl`, an append-only line per change. Both
/// are under `.kiteloop/`, which Kiteloop keeps out of git.
///
/// No file reads as no outcomes. A file the decoder refuses is moved aside
/// by `QuarantiningJSONFile` and the read throws, so the first caller to meet
/// it is told rather than handed an empty set it would then save over it.
///
/// A change writes its history lines first and the file second, both
/// through `AtomicFileWriter`: a file that could not be written leaves a line
/// for a change that did not land, never a change with no line.
package struct OutcomeStore: Sendable {
    package let fileURL: URL
    package let historyURL: URL

    package init(projectRoot: URL) {
        let directory = projectRoot.appending(path: ".kiteloop")
        fileURL = directory.appending(path: Self.fileName)
        historyURL = directory.appending(path: Self.historyFileName)
    }

    package static let fileName = "outcomes.json"
    package static let historyFileName = "outcomes-history.jsonl"

    package func load() throws -> OutcomeBook {
        let read = QuarantiningJSONFile.read(OutcomesFile.self, from: fileURL, store: "Outcomes", decoder: Self.decoder())
        if let problem = read.problem {
            throw OutcomeError("\(Self.fileName) could not be read: \(problem)", status: 500)
        }
        return OutcomeBook(file: read.value ?? OutcomesFile())
    }

    /// Reads the book, runs `change` on it, and writes what it did. Nothing is
    /// written when `change` throws.
    package func update<T>(_ change: (inout OutcomeBook) throws -> T) throws -> T {
        var book = try load()
        let answer = try change(&book)
        try save(book)
        return answer
    }

    package func save(_ book: OutcomeBook) throws {
        let encoder = Self.encoder()
        do {
            if !book.history.isEmpty {
                let lines = try book.history.map { String(decoding: try encoder.encode($0), as: UTF8.self) + "\n" }
                try AtomicFileWriter.append(Data(lines.joined().utf8), to: historyURL)
            }
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try AtomicFileWriter.write(try encoder.encode(book.file), to: fileURL)
        } catch {
            throw OutcomeError("The outcomes could not be written: \(error)", status: 500)
        }
    }

    /// The history, newest first, for one outcome or all of them.
    package func history(outcome: String? = nil, limit: Int = 100) -> [OutcomeHistoryEntry] {
        let entries = AtomicFileWriter.loadLines(from: historyURL, as: OutcomeHistoryEntry.self)
        return Array(entries.reversed().lazy.filter { outcome == nil || $0.outcome == outcome }.prefix(max(0, limit)))
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
