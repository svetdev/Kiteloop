import Foundation

/// The fields an outcome is made of, read off a request and applied — the
/// shape, never the status. A judged kind's status moves only through an
/// approved proposal, and a computed kind's is read off its evidence, so a
/// request that names `status` is refused whichever kind it is.
package enum OutcomeShape {

    /// The fields every kind has.
    package static let commonFields = ["title", "detail", "servedBy", "blockedBy"]

    /// Fields that name the request rather than the outcome, ignored here.
    private static let requestFields: Set<String> = ["project", "outcome", "id", "kind"]

    /// The fields only this kind has.
    package static func kindFields(_ kind: OutcomeKind) -> [String] {
        switch kind {
        case .hypothesis: return ["claim", "positiveWhen"]
        case .deliverable: return ["definitionOfDone", "steps", "due"]
        case .testCase: return ["scenario", "axes"]
        case .metric: return ["unit", "start", "target", "direction", "guard"]
        }
    }

    /// The fields a kind cannot be without.
    package static func requiredFields(_ kind: OutcomeKind) -> [String] {
        switch kind {
        case .hypothesis: return ["claim", "positiveWhen"]
        case .deliverable: return ["definitionOfDone"]
        case .testCase: return ["scenario"]
        case .metric: return ["unit", "target", "direction"]
        }
    }

    /// Applies what the request names to `outcome` and answers which fields
    /// it named. Throws before writing anything the caller keeps: the caller
    /// applies to a copy and keeps it only when this returns.
    @discardableResult
    package static func apply(_ fields: OutcomeFields, to outcome: inout Outcome) throws -> [String] {
        try refuseStatus(fields, kind: outcome.kind)
        let named = try checkedNames(fields, kind: outcome.kind)
        try applyCommon(fields, to: &outcome)
        switch outcome.kind {
        case .hypothesis: try applyHypothesis(fields, to: &outcome)
        case .deliverable: try applyDeliverable(fields, to: &outcome)
        case .testCase: try applyTestCase(fields, to: &outcome)
        case .metric: try applyMetric(fields, to: &outcome)
        }
        try requireComplete(outcome)
        return named
    }

    // MARK: - What a request may name

    private static func refuseStatus(_ fields: OutcomeFields, kind: OutcomeKind) throws {
        guard fields.has("status") else { return }
        guard kind.isJudged else {
            throw OutcomeError("A \(kind.rawValue)'s status is computed from its evidence; post evidence with POST /v1/outcomes/evidence")
        }
        throw OutcomeError(
            "A \(kind.rawValue)'s status changes only through an approved proposal: POST /v1/outcomes/proposals",
            status: 409)
    }

    private static func checkedNames(_ fields: OutcomeFields, kind: OutcomeKind) throws -> [String] {
        let allowed = commonFields + kindFields(kind)
        let named = fields.values.keys.filter { !requestFields.contains($0) }.sorted()
        if let stranger = named.first(where: { !allowed.contains($0) }) {
            throw OutcomeError("\"\(stranger)\" is not a field of a \(kind.rawValue); it takes: \(allowed.joined(separator: ", "))")
        }
        return named
    }

    private static func requireComplete(_ outcome: Outcome) throws {
        let present: [String: Bool] = [
            "claim": outcome.claim != nil, "positiveWhen": outcome.positiveWhen != nil,
            "definitionOfDone": outcome.definitionOfDone != nil, "scenario": outcome.scenario != nil,
            "unit": outcome.unit != nil, "target": outcome.target != nil, "direction": outcome.direction != nil
        ]
        if let missing = requiredFields(outcome.kind).first(where: { present[$0] != true }) {
            throw OutcomeError("A \(outcome.kind.rawValue) must have \"\(missing)\"")
        }
    }

    // MARK: - Each kind's fields

    private static func applyCommon(_ fields: OutcomeFields, to outcome: inout Outcome) throws {
        if fields.has("title") { outcome.title = try fields.required("title") }
        if let detail = try fields.clearable("detail") { outcome.detail = detail }
        if let served = try fields.strings("servedBy") { outcome.servedBy = distinct(served) }
        if let blocked = try fields.strings("blockedBy") { outcome.blockedBy = distinct(blocked) }
    }

    /// `positiveWhen` is the hypothesis's pre-registration: once it has left
    /// `open` the rule it is judged by is fixed, so changing it is refused.
    private static func applyHypothesis(_ fields: OutcomeFields, to outcome: inout Outcome) throws {
        if fields.has("claim") { outcome.claim = try fields.required("claim") }
        guard fields.has("positiveWhen") else { return }
        let rule = try fields.required("positiveWhen")
        let status = OutcomeStatus.status(of: outcome)
        if outcome.positiveWhen != nil, rule != outcome.positiveWhen, status != HypothesisStatus.open.rawValue {
            throw OutcomeError("\"positiveWhen\" is locked: the hypothesis left open (it is \(status))", status: 409)
        }
        outcome.positiveWhen = rule
    }

    private static func applyDeliverable(_ fields: OutcomeFields, to outcome: inout Outcome) throws {
        if fields.has("definitionOfDone") { outcome.definitionOfDone = try fields.required("definitionOfDone") }
        if let steps = try steps(fields) { outcome.steps = steps }
        if let due = try fields.clearable("due") {
            try due.map(checkDate)
            outcome.due = due
        }
    }

    private static func applyTestCase(_ fields: OutcomeFields, to outcome: inout Outcome) throws {
        if fields.has("scenario") { outcome.scenario = try fields.required("scenario") }
        if let axes = try fields.axes("axes") { outcome.axes = axes }
    }

    private static func applyMetric(_ fields: OutcomeFields, to outcome: inout Outcome) throws {
        if fields.has("unit") { outcome.unit = try fields.required("unit") }
        if fields.values["start"] is NSNull {
            outcome.start = nil
        } else if let start = try fields.number("start") {
            outcome.start = start
        }
        if let target = try fields.number("target") { outcome.target = target }
        if let direction = try fields.choice("direction", MetricDirection.self) { outcome.direction = direction }
        if let isGuard = try fields.bool("guard") { outcome.isGuard = isGuard }
    }

    // MARK: - Pieces

    private static func steps(_ fields: OutcomeFields) throws -> [DeliverableStep]? {
        guard let value = fields.values["steps"] else { return nil }
        guard let list = value as? [[String: Any]] else {
            throw OutcomeError("\"steps\" must be an array of objects, each with a \"title\"")
        }
        do {
            return try list.map { try step(OutcomeFields($0)) }
        } catch let error as OutcomeError {
            throw OutcomeError("In \"steps\": \(error.message)")
        }
    }

    private static func step(_ fields: OutcomeFields) throws -> DeliverableStep {
        let states = try fields.stringMap("states")?.mapValues { raw -> StepState in
            guard let state = StepState(rawValue: raw) else {
                throw OutcomeError("\"states\" values must be one of: \(StepState.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return state
        }
        return DeliverableStep(title: try fields.required("title"),
                               state: try fields.choice("state", StepState.self), states: states)
    }

    private static func checkDate(_ text: String) throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        guard text.count == 10, formatter.date(from: text) != nil else {
            throw OutcomeError("\"due\" must be a date, YYYY-MM-DD")
        }
    }

    private static func distinct(_ list: [String]) -> [String] {
        var seen: Set<String> = []
        return list.filter { seen.insert($0).inserted }
    }
}
