import Foundation

/// A project's outcomes and pending proposals, and every change that can be
/// made to them. A value: each operation checks the whole request before it
/// changes anything, then changes the file and appends what happened to
/// `history`, which `OutcomeStore` writes out beside it.
package struct OutcomeBook: Sendable {
    package var file: OutcomesFile
    /// What the operations since the book was read have done, oldest first.
    package private(set) var history: [OutcomeHistoryEntry] = []

    package init(file: OutcomesFile = OutcomesFile()) {
        self.file = file
    }

    package var outcomes: [Outcome] { file.outcomes }
    package var proposals: [OutcomeProposal] { file.proposals }

    package func outcome(_ id: String) throws -> Outcome {
        guard let outcome = file.outcomes.first(where: { $0.id == id }) else {
            throw OutcomeError("No outcome '\(id)' in this project", status: 404)
        }
        return outcome
    }

    // MARK: - Shape

    /// Creates an outcome from a request's fields: `kind` and `title`
    /// required, `id` slugged from the title when not given.
    package mutating func create(_ fields: OutcomeFields, by: String, at now: Date) throws -> Outcome {
        guard let kind = try fields.choice("kind", OutcomeKind.self) else {
            throw OutcomeError("Must include \"kind\": one of \(OutcomeKind.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        let title = try fields.required("title")
        let id = try newID(fields, title: title)
        var outcome = Outcome(id: id, kind: kind, title: title, at: now)
        try OutcomeShape.apply(fields, to: &outcome)
        try checkBlockers(outcome)
        file.outcomes.append(outcome)
        record(.created, outcome: id, by: by, at: now)
        return outcome
    }

    /// Changes the fields a request names. Answers the outcome as it now is
    /// and the fields named.
    package mutating func update(_ id: String, _ fields: OutcomeFields, by: String, at now: Date) throws -> (Outcome, [String]) {
        let before = try outcome(id)
        var after = before
        let named = try OutcomeShape.apply(fields, to: &after)
        guard !named.isEmpty else {
            throw OutcomeError("Must include at least one field to change")
        }
        try checkRuleNotUnderReview(before, after)
        try checkBlockers(after)
        after.updatedAt = now
        replace(after)
        var entry = OutcomeHistoryEntry(at: now, outcome: id, event: .edited, by: by)
        entry.fields = named
        history.append(entry)
        recordTransition(from: before, to: after, by: by, at: now)
        return (after, named)
    }

    /// Removes an outcome and its pending proposals. Refused while another
    /// outcome names it in `blockedBy`.
    package mutating func delete(_ id: String, by: String, at now: Date) throws {
        _ = try outcome(id)
        let dependents = file.outcomes.filter { $0.blockedBy.contains(id) }.map(\.id)
        guard dependents.isEmpty else {
            throw OutcomeError("\(dependents.joined(separator: ", ")) blocked by '\(id)'; take it out of their blockedBy first",
                               status: 409)
        }
        file.outcomes.removeAll { $0.id == id }
        file.proposals.removeAll { $0.outcome == id }
        record(.deleted, outcome: id, by: by, at: now)
    }

    // MARK: - Evidence

    /// Appends one piece of evidence. On a test case or a metric it can move
    /// the computed status, and a move is recorded as its own line.
    package mutating func addEvidence(_ id: String, _ fields: OutcomeFields, by: String, at now: Date) throws -> OutcomeEvidence {
        let before = try outcome(id)
        let evidence = try OutcomeEvidenceReader.read(fields, for: before, id: Self.newToken("ev"), by: by, at: now)
        var after = before
        after.evidence.append(evidence)
        after.updatedAt = now
        replace(after)
        var entry = OutcomeHistoryEntry(at: now, outcome: id, event: .evidenceAdded, by: by)
        entry.evidence = evidence.id
        history.append(entry)
        recordTransition(from: before, to: after, by: by, at: now)
        return evidence
    }

    // MARK: - Pieces

    private func newID(_ fields: OutcomeFields, title: String) throws -> String {
        let given = try fields.text("id")
        let id = Self.slug(given ?? title)
        guard !id.isEmpty else { throw OutcomeError("\"id\" needs a letter or a digit") }
        guard !file.outcomes.contains(where: { $0.id == id }) else {
            throw OutcomeError("An outcome '\(id)' already exists", status: 409)
        }
        return id
    }

    private func checkBlockers(_ outcome: Outcome) throws {
        if outcome.blockedBy.contains(outcome.id) {
            throw OutcomeError("An outcome cannot be blocked by itself")
        }
        let known = Set(file.outcomes.map(\.id))
        if let unknown = outcome.blockedBy.first(where: { !known.contains($0) }) {
            throw OutcomeError("\"blockedBy\" names '\(unknown)', which is no outcome in this project")
        }
        if let loop = outcome.blockedBy.first(where: { reaches(outcome.id, from: $0) }) {
            throw OutcomeError("\"blockedBy\" would make a cycle: '\(loop)' is already blocked, directly or not, by '\(outcome.id)'",
                               status: 409)
        }
    }

    /// Whether following `blockedBy` from `start` arrives at `target`.
    private func reaches(_ target: String, from start: String) -> Bool {
        var seen: Set<String> = [], queue = [start]
        while let id = queue.popLast() {
            if id == target { return true }
            guard seen.insert(id).inserted else { continue }
            queue += file.outcomes.first(where: { $0.id == id })?.blockedBy ?? []
        }
        return false
    }

    /// A hypothesis's rule cannot be rewritten while a proposal on it waits:
    /// the person answering would be judging against a rule that moved.
    private func checkRuleNotUnderReview(_ before: Outcome, _ after: Outcome) throws {
        guard before.positiveWhen != after.positiveWhen,
              file.proposals.contains(where: { $0.outcome == before.id }) else { return }
        throw OutcomeError("\"positiveWhen\" is locked while a proposal on '\(before.id)' is pending", status: 409)
    }

    mutating func replace(_ outcome: Outcome) {
        guard let index = file.outcomes.firstIndex(where: { $0.id == outcome.id }) else { return }
        file.outcomes[index] = outcome
    }

    mutating func record(_ event: OutcomeHistoryEntry.Event, outcome: String, by: String, at now: Date) {
        history.append(OutcomeHistoryEntry(at: now, outcome: outcome, event: event, by: by))
    }

    mutating func append(_ entry: OutcomeHistoryEntry) {
        history.append(entry)
    }

    /// A line for a status that moved, judged or computed.
    mutating func recordTransition(from before: Outcome, to after: Outcome, by: String, at now: Date) {
        let from = OutcomeStatus.status(of: before), to = OutcomeStatus.status(of: after)
        guard from != to else { return }
        var entry = OutcomeHistoryEntry(at: now, outcome: after.id, event: .statusChanged, by: by)
        entry.from = from
        entry.to = to
        history.append(entry)
    }

    /// Lowercase letters, digits and single hyphens.
    package static func slug(_ text: String) -> String {
        let pieces = text.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return pieces.joined(separator: "-")
    }

    static func newToken(_ prefix: String) -> String {
        prefix + "-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12)
    }
}


/// Moving a judged outcome — a hypothesis or a deliverable — to another
/// status. Anyone may ask; only a person's approval moves it.
extension OutcomeBook {

    /// Files a proposal: `outcome`, `status` and `reason` required, `files`
    /// and `run` saying what it rests on.
    package mutating func fileProposal(_ fields: OutcomeFields, by: String, at now: Date) throws -> OutcomeProposal {
        let target = try outcome(try fields.required("outcome"))
        let status = try fields.required("status")
        try checkMove(target, to: status)
        var proposal = OutcomeProposal(id: Self.newToken("op"), outcome: target.id, status: status,
                                       reason: try fields.required("reason"), by: by, at: now)
        proposal.files = try fields.strings("files") ?? []
        proposal.run = try fields.clearable("run") ?? nil
        proposal.item = try fields.clearable("item") ?? nil
        file.proposals.append(proposal)
        var entry = OutcomeHistoryEntry(at: now, outcome: target.id, event: .proposalFiled, by: by)
        entry.proposal = proposal.id
        entry.from = OutcomeStatus.status(of: target)
        entry.to = status
        append(entry)
        return proposal
    }

    /// Approves or rejects a pending proposal and takes it off the list. An
    /// approval moves the outcome; a proposal whose move no longer makes
    /// sense — the outcome already there — is refused and stays pending.
    package mutating func answer(_ proposalID: String, approve: Bool, by: String, at now: Date,
                                 run: String? = nil, reason: String? = nil) throws -> OutcomeProposal {
        guard let proposal = file.proposals.first(where: { $0.id == proposalID }) else {
            throw OutcomeError("No pending outcome proposal '\(proposalID)' in this project", status: 404)
        }
        if approve { try apply(proposal, by: by, at: now) }
        file.proposals.removeAll { $0.id == proposalID }
        var entry = OutcomeHistoryEntry(at: now, outcome: proposal.outcome,
                                        event: approve ? .proposalApproved : .proposalRejected, by: by)
        entry.proposal = proposal.id
        entry.to = proposal.status
        entry.run = run
        entry.reason = reason
        append(entry)
        return proposal
    }

    /// Answers every pending proposal a run filed, as its ending says: a run
    /// the review gate landed approves them, one that was blocked or
    /// cancelled rejects them, and any other ending leaves them for a person.
    /// An approval whose move no longer makes sense is rejected with why.
    /// Answers the proposals settled.
    package mutating func settle(run: String, _ settlement: OutcomeRunSettlement, at now: Date) -> [OutcomeProposal] {
        let filed = file.proposals.filter { $0.run == run }
        switch settlement {
        case .leave:
            return []
        case .approve:
            return filed.map { approveSettled($0, run: run, at: now) }
        case .reject(let reason):
            return filed.map { rejectSettled($0, run: run, at: now, reason: reason) }
        }
    }

    private mutating func approveSettled(_ proposal: OutcomeProposal, run: String, at now: Date) -> OutcomeProposal {
        do {
            return try answer(proposal.id, approve: true, by: OutcomeRunSettlement.reviewGate, at: now,
                              run: run, reason: "the review gate passed and landed the run")
        } catch {
            return rejectSettled(proposal, run: run, at: now,
                                 reason: "the review gate landed the run, but the move no longer applies: \(error)")
        }
    }

    /// Rejecting moves nothing, so it cannot be refused: the proposal leaves
    /// the list and the history says why.
    private mutating func rejectSettled(_ proposal: OutcomeProposal, run: String, at now: Date, reason: String) -> OutcomeProposal {
        file.proposals.removeAll { $0.id == proposal.id }
        var entry = OutcomeHistoryEntry(at: now, outcome: proposal.outcome, event: .proposalRejected,
                                        by: OutcomeRunSettlement.reviewGate)
        entry.proposal = proposal.id
        entry.to = proposal.status
        entry.run = run
        entry.reason = reason
        append(entry)
        return proposal
    }

    private mutating func apply(_ proposal: OutcomeProposal, by: String, at now: Date) throws {
        let before = try outcome(proposal.outcome)
        try checkMove(before, to: proposal.status)
        var after = before
        after.judgement = proposal.status
        after.updatedAt = now
        replace(after)
        recordTransition(from: before, to: after, by: by, at: now)
    }

    private func checkMove(_ outcome: Outcome, to status: String) throws {
        guard outcome.kind.isJudged else {
            throw OutcomeError("A \(outcome.kind.rawValue)'s status is computed from its evidence; there is nothing to propose",
                               status: 409)
        }
        guard outcome.kind.judgedStatuses.contains(status) else {
            throw OutcomeError("\"status\" must be one of: \(outcome.kind.judgedStatuses.joined(separator: ", "))")
        }
        guard OutcomeStatus.status(of: outcome) != status else {
            throw OutcomeError("'\(outcome.id)' is already \(status)", status: 409)
        }
    }
}
