import Foundation

/// Outcomes as the control API reports them: each with its status worked
/// out, a test case's cells, a metric's latest reading, how the backlog items
/// serving it stand, and how many proposals wait on it.
package enum OutcomeReport {

    /// `backlogStatuses` maps a backlog item id to its status, as the
    /// project's backlog reads now.
    package static func json(_ book: OutcomeBook, backlogStatuses: [String: String]) -> [[String: Any]] {
        book.outcomes.map { json($0, in: book, backlogStatuses: backlogStatuses) }
    }

    package static func json(_ outcome: Outcome, in book: OutcomeBook, backlogStatuses: [String: String]) -> [String: Any] {
        var json = common(outcome)
        json["pendingProposals"] = book.proposals.filter { $0.outcome == outcome.id }.count
        json["backlog"] = rollup(outcome.servedBy, statuses: backlogStatuses)
        let blockedOn = OutcomeStatus.blockedOn(outcome, in: book.outcomes)
        json["blockedOn"] = blockedOn
        json["blocked"] = !blockedOn.isEmpty
        json.merge(kindFields(outcome)) { _, new in new }
        return json
    }

    /// How the items serving an outcome stand: a count per backlog status,
    /// and the ids the backlog no longer has.
    package static func rollup(_ servedBy: [String], statuses: [String: String]) -> [String: Any] {
        var counts: [String: Int] = [:]
        for id in servedBy {
            if let status = statuses[id] { counts[status, default: 0] += 1 }
        }
        return ["total": servedBy.count, "counts": counts, "missing": servedBy.filter { statuses[$0] == nil }]
    }

    package static func proposalJSON(_ proposal: OutcomeProposal) -> [String: Any] {
        [
            "id": proposal.id, "outcome": proposal.outcome, "status": proposal.status,
            "reason": proposal.reason, "files": proposal.files, "run": proposal.run ?? NSNull(),
            "by": proposal.by, "at": timestamp(proposal.at)
        ]
    }

    package static func evidenceJSON(_ evidence: OutcomeEvidence) -> [String: Any] {
        var json: [String: Any] = [
            "id": evidence.id, "at": timestamp(evidence.at), "by": evidence.by, "method": evidence.method.rawValue,
            "source": evidence.source ?? NSNull(), "files": evidence.files, "note": evidence.note ?? NSNull()
        ]
        if let cell = evidence.cell { json["cell"] = cell }
        if let result = evidence.result { json["result"] = result.rawValue }
        if let value = evidence.value { json["value"] = value }
        return json
    }

    package static func historyJSON(_ entry: OutcomeHistoryEntry) -> [String: Any] {
        var json: [String: Any] = ["at": timestamp(entry.at), "outcome": entry.outcome, "event": entry.event.rawValue]
        let optional: [String: Any?] = [
            "by": entry.by, "from": entry.from, "to": entry.to, "fields": entry.fields,
            "evidence": entry.evidence, "proposal": entry.proposal
        ]
        for (key, value) in optional { if let value { json[key] = value } }
        return json
    }

    // MARK: - Pieces

    private static func common(_ outcome: Outcome) -> [String: Any] {
        [
            "id": outcome.id, "kind": outcome.kind.rawValue, "title": outcome.title,
            "detail": outcome.detail ?? NSNull(), "status": OutcomeStatus.status(of: outcome),
            "servedBy": outcome.servedBy, "blockedBy": outcome.blockedBy,
            "evidence": outcome.evidence.map(evidenceJSON),
            "createdAt": timestamp(outcome.createdAt), "updatedAt": timestamp(outcome.updatedAt)
        ]
    }

    private static func kindFields(_ outcome: Outcome) -> [String: Any] {
        switch outcome.kind {
        case .hypothesis:
            return ["claim": outcome.claim ?? "", "positiveWhen": outcome.positiveWhen ?? "",
                    "locked": OutcomeStatus.status(of: outcome) != HypothesisStatus.open.rawValue]
        case .deliverable:
            return ["definitionOfDone": outcome.definitionOfDone ?? "", "due": outcome.due ?? NSNull(),
                    "steps": (outcome.steps ?? []).map(stepJSON)]
        case .testCase:
            return ["scenario": outcome.scenario ?? "", "axes": outcome.axes ?? [:],
                    "cells": OutcomeStatus.cells(of: outcome).map(cellJSON)]
        case .metric:
            return metricFields(outcome)
        }
    }

    private static func metricFields(_ outcome: Outcome) -> [String: Any] {
        let latest = OutcomeStatus.readings(of: outcome).last
        return [
            "unit": outcome.unit ?? "", "start": outcome.start ?? NSNull(), "target": outcome.target ?? NSNull(),
            "direction": outcome.direction?.rawValue ?? NSNull(), "guard": outcome.isGuard ?? false,
            "latest": latest.map { ["value": $0.value ?? 0, "at": timestamp($0.at), "evidence": $0.id] as [String: Any] }
                ?? NSNull()
        ]
    }

    private static func stepJSON(_ step: DeliverableStep) -> [String: Any] {
        var json: [String: Any] = ["title": step.title]
        if let state = step.state { json["state"] = state.rawValue }
        if let states = step.states { json["states"] = states.mapValues(\.rawValue) }
        return json
    }

    private static func cellJSON(_ cell: OutcomeStatus.Cell) -> [String: Any] {
        ["cell": cell.cell, "status": cell.status.rawValue, "evidence": cell.evidence?.id ?? NSNull(),
         "at": cell.evidence.map { timestamp($0.at) } ?? NSNull()]
    }

    private static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}
