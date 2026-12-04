import Foundation

/// One piece of evidence, read off a request and checked against the outcome
/// it is posted to: a test case's evidence names one of its cells and a
/// result, a metric's carries a value, and neither of those fields is taken
/// anywhere else — evidence on a hypothesis or a deliverable is attached and
/// moves nothing.
package enum OutcomeEvidenceReader {

    package static let fields: Set<String> = ["method", "source", "files", "note", "cell", "result", "value"]

    package static func read(_ fields: OutcomeFields, for outcome: Outcome, id: String, by: String, at now: Date) throws -> OutcomeEvidence {
        try refuseStrangers(fields)
        guard let method = try fields.choice("method", EvidenceMethod.self) else {
            throw OutcomeError("Must include \"method\": one of \(EvidenceMethod.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        var evidence = OutcomeEvidence(id: id, at: now, by: by, method: method)
        evidence.source = try fields.clearable("source") ?? nil
        evidence.note = try fields.clearable("note") ?? nil
        evidence.files = try fields.strings("files") ?? []
        try readKindFields(fields, for: outcome, into: &evidence)
        return evidence
    }

    private static func refuseStrangers(_ fields: OutcomeFields) throws {
        let named = fields.values.keys.filter { $0 != "project" && $0 != "outcome" }.sorted()
        if let stranger = named.first(where: { !Self.fields.contains($0) }) {
            throw OutcomeError("\"\(stranger)\" is not a field of evidence; it takes: \(Self.fields.sorted().joined(separator: ", "))")
        }
    }

    private static func readKindFields(_ fields: OutcomeFields, for outcome: Outcome, into evidence: inout OutcomeEvidence) throws {
        switch outcome.kind {
        case .testCase:
            try refuse(["value"], in: fields, on: outcome.kind)
            evidence.cell = try cell(fields, axes: outcome.axes ?? [:])
            guard let result = try fields.choice("result", CellResult.self) else {
                throw OutcomeError("Test-case evidence must include \"result\": pass, fail or blocked")
            }
            evidence.result = result
        case .metric:
            try refuse(["cell", "result"], in: fields, on: outcome.kind)
            guard let value = try fields.number("value") else { throw OutcomeError("A metric reading must include \"value\"") }
            evidence.value = value
        case .hypothesis, .deliverable:
            try refuse(["cell", "result", "value"], in: fields, on: outcome.kind)
        }
    }

    private static func refuse(_ keys: [String], in fields: OutcomeFields, on kind: OutcomeKind) throws {
        if let key = keys.first(where: fields.has) {
            throw OutcomeError("\"\(key)\" does not apply to evidence on a \(kind.rawValue)")
        }
    }

    /// The cell must name every axis, and only those, each with one of its values.
    private static func cell(_ fields: OutcomeFields, axes: [String: [String]]) throws -> [String: String] {
        let cell = try fields.stringMap("cell") ?? [:]
        guard Set(cell.keys) == Set(axes.keys) else {
            throw OutcomeError("\"cell\" must name exactly the axes: \(axes.keys.sorted().joined(separator: ", "))")
        }
        for (axis, value) in cell where !(axes[axis] ?? []).contains(value) {
            throw OutcomeError("\"\(value)\" is not a value of the axis \"\(axis)\": \((axes[axis] ?? []).joined(separator: ", "))")
        }
        return cell
    }
}
