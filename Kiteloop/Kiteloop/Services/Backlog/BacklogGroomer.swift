import Foundation
import KiteloopCore

/// One agent pass that turns a draft item into something an unattended worker
/// could run: a `verify:`, a size, and a detail file's What / How / Validation
/// / Out of Scope — checked against the repo before a human ever sees it.
///
/// Pure apart from the one-shot runner it is handed: everything else it reads
/// is a value — the item, its (possibly absent) detail, the rest of the
/// backlog the Definition-of-Ready's dependency clause needs, and a
/// `GroundingCheck.Sources` the caller already built. Two earlier attempts at
/// this item reached for `BacklogViewModel` directly instead and were both
/// refused by `check-layering.py` (Services may not depend on ViewModels); this
/// stays a value in, value out function so that mistake cannot recur here.
enum BacklogGroomer {

    /// One proposed grooming, plus what the repo says about it — read once,
    /// before the preview is shown, rather than trusted after the fact.
    struct Proposal: Sendable, Equatable {
        /// The item this proposal is about. Forced onto the draft after
        /// parsing rather than trusted from the model's reply — see `propose`
        /// — so a proposal can never be mistaken for one about a different
        /// item, however it is carried.
        let itemID: String
        let draft: QueueRefill.Draft
        let readiness: DefinitionOfReady.Verdict
        let grounding: GroundingCheck.Verdict
    }

    /// The worker's turn budget and what this project's runs of each declared
    /// size took — what a size is measured against.
    typealias TurnHistory = GroomingTurnHistory

    enum GroomError: LocalizedError, Equatable {
        case emptyResponse
        case noDraft
        /// The reply held a draft, but one missing what an item needs — named,
        /// so the refusal says which section rather than nothing usable.
        case incompleteDraft(String)

        var errorDescription: String? {
            switch self {
            case .emptyResponse:
                return "The assistant returned an empty reply."
            case .noDraft:
                return "The assistant didn't propose a usable grooming."
            case .incompleteDraft(let missing):
                return "The assistant's grooming was incomplete: \(missing). Groom again, or write the missing section in the detail file."
            }
        }
    }

    /// How many times a proposal the grounding check refuses is handed back
    /// to the model to reword — `GroomingCorrection.maxRounds`, the bound a
    /// failing check already gets when it goes back to a worker.
    static let maxGroundingCorrections = GroomingCorrection.maxRounds

    /// Runs an agent pass over `item` and checks what it proposes against the
    /// repo. Throws rather than returning a proposal there is no reason to
    /// preview: an empty reply or a reply with nothing `QueueRefill.Draft.parse`
    /// can use is not something to show for approval.
    ///
    /// A proposal the grounding check refuses goes back to the model with the
    /// check's own summary, up to `maxGroundingCorrections` times, and the
    /// pass ends at the first grounded one. Pickup refuses the same citations
    /// and parks the item for a person; here the model that wrote them is
    /// still at hand to reword them. A correction reply that is empty or holds
    /// no usable draft ends the rounds and keeps the last proposal, with its
    /// own verdicts — `BacklogViewModel.writeGrooming` refuses to write one
    /// that is still ungrounded.
    ///
    /// - Parameter sources: what the repo actually contains, built once by the
    ///   caller (`GroundingCheck.Sources.repository(root:vault:)`) rather than
    ///   here — building it walks the tree, and this stays pure.
    /// - Parameter turns: the worker's turn budget and what this project's
    ///   runs of each size took, for the prompt to size against; nil says
    ///   nothing about either.
    /// - Parameter runOneShot: the model call itself, already scoped to this
    ///   project by the caller.
    ///
    /// `@MainActor` because its one caller (`BacklogItemDetailViewModel.groom()`)
    /// and the `BacklogAIEditor` its closure calls into both already are — a
    /// `runOneShot` that crossed an actor boundary would have to be `@Sendable`,
    /// and the view model it closes over is not.
    @MainActor
    static func propose(
        item: BacklogItem,
        detail: BacklogItemDetail?,
        backlog: BacklogFile,
        sources: GroundingCheck.Sources,
        turns: TurnHistory? = nil,
        runOneShot: (String) async throws -> String
    ) async throws -> Proposal {
        let prompt = buildPrompt(item: item, detail: detail, backlog: backlog, turns: turns)
        let response = try await runOneShot(prompt)
        guard !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GroomError.emptyResponse
        }
        let parsed = QueueRefill.Draft.parseAll(response)
        guard let draft = parsed.first(where: { $0.problems.isEmpty })?.draft else {
            if let incomplete = parsed.first { throw GroomError.incompleteDraft(incomplete.problems.joined(separator: ", ")) }
            throw GroomError.noDraft
        }
        let subject = Subject(item: item, repos: detail?.repos,
                              dependencies: DefinitionOfReady.Dependencies(file: backlog), sources: sources)
        return try await GroomingCorrection.settle(subject.proposal(from: draft), grounding: \.grounding) { refused, summary in
            let reply = try await runOneShot(correctionPrompt(original: prompt, refused: refused.draft,
                                                              summary: summary))
            return QueueRefill.Draft.parse(reply).first.map(subject.proposal(from:))
        }
    }

    /// The item a pass is about and what its proposals are judged against —
    /// the same for the first proposal and every correction of it.
    private struct Subject {
        let item: BacklogItem
        let repos: [String]?
        let dependencies: DefinitionOfReady.Dependencies
        let sources: GroundingCheck.Sources

        /// One parsed reply as a proposal about `item`, with both gates' verdicts.
        func proposal(from parsed: QueueRefill.Draft) -> Proposal {
            var draft = parsed
            // The id and title are `item`'s, not whatever the model echoed back —
            // overriding is simpler than reconciling a mismatch, and it is what
            // keeps a proposal from ever landing on the wrong item: there is
            // nothing for a caller to compare against and get wrong.
            draft.id = item.id
            draft.title = item.title
            // And the repositories it spans: the model is not asked for them, and
            // a rewrite that dropped the line would make the item single-repository.
            draft.repos = repos

            var groomedItem = item
            groomedItem.verify = draft.verify
            groomedItem.size = ItemSize(rawValue: draft.size.uppercased())

            let readiness = DefinitionOfReady.evaluate(item: groomedItem, detail: draft.detail,
                                                       dependencies: dependencies)
            let grounding = GroundingCheck.evaluate(item: groomedItem, detail: draft.detail, sources: sources)
            return Proposal(itemID: item.id, draft: draft, readiness: readiness, grounding: grounding)
        }
    }

    /// The prompt for one correction round: `original`, the proposal the
    /// grounding check refused, and the check's `summary` of why, verbatim.
    static func correctionPrompt(original: String, refused: QueueRefill.Draft, summary: String) -> String {
        var proposal = "verify: \(refused.verify)\nSize: \(refused.size.uppercased())\n"
            + "\nWhat:\n\(refused.what)\n\nHow:\n\(refused.how)\n"
            + "\nValidation:\n" + refused.validation.map { "- \($0)" }.joined(separator: "\n")
        if !refused.outOfScope.isEmpty {
            proposal += "\n\nOut of Scope:\n" + refused.outOfScope.map { "- \($0)" }.joined(separator: "\n")
        }
        return GroomingCorrection.prompt(original: original, refused: proposal, summary: summary)
    }

    /// The correction prompt for a draft the Planner's bulk grooming wrote and
    /// the grounding check refused: this file's own one-item grooming prompt
    /// for the item the draft would become — turn history included — then the
    /// refused draft and the check's `summary`. A bulk pass asks for several
    /// items at once; a correction is about one, so it is asked the way the
    /// Groom button asks.
    static func correctionPrompt(redrafting refused: QueueRefill.Draft, backlog: BacklogFile,
                                 turns: TurnHistory?, summary: String) -> String {
        let original = buildPrompt(item: refused.item(status: .draft), detail: nil, backlog: backlog, turns: turns)
        return correctionPrompt(original: original, refused: refused, summary: summary)
    }

    /// `refused` with the rewording in `reply` applied: the size, the `verify:`
    /// and the four sections are the reply's, and everything the correction
    /// was not asked for — the id and title, the epic, `from`, `needs`, the
    /// premise, the repositories — stays the draft's own. The reply's item is
    /// the one carrying the draft's id, or its first when none does; nil when
    /// the reply holds no usable draft at all.
    static func reworded(_ refused: QueueRefill.Draft, by reply: String) -> QueueRefill.Draft? {
        let parsed = QueueRefill.Draft.parse(reply)
        guard let answer = parsed.first(where: { $0.id == refused.id }) ?? parsed.first else { return nil }
        var draft = refused
        draft.size = answer.size
        draft.verify = answer.verify
        draft.what = answer.what
        draft.how = answer.how
        draft.validation = answer.validation
        draft.outOfScope = answer.outOfScope
        return draft
    }

    /// The one-shot's system prompt, appended after whatever persona and repo
    /// access the caller already composed (`RepoRead.contract(for:)`) — this is
    /// only what is specific to grooming, not the reading rules, which the
    /// caller states once for every Planner-style pass.
    static let personaPrompt = """
        You groom one draft backlog item into something an unattended worker \
        can run: a `verify:` command, a size, and a detail with What, How, \
        Validation and Out of Scope. Respond with JSON only — no prose, no \
        code fences.
        """

    static func buildPrompt(item: BacklogItem, detail: BacklogItemDetail?, backlog: BacklogFile,
                            turns: TurnHistory? = nil) -> String {
        var current = "Item id: \(item.id)\nTitle: \(item.title)\n"
        if let verify = item.verify, !verify.isEmpty { current += "Current verify: \(verify)\n" }
        if let size = item.size { current += "Current size: \(size.rawValue)\n" }
        current += existingDetailSection(detail)
        current += turnsSection(turns)

        return """
        Groom this draft backlog item for the "\(backlog.project)" project, so an unattended \
        worker could pick it up. Read the repository first — a `verify:` that names a path or \
        an executable nothing in the repo has will be refused before anyone runs it. Propose a \
        `verify:` that actually runs from the project root, a size (XS, S or M — autopilot \
        cannot pick up L or XL), and a detail with What, How, Validation and Out of Scope.

        Long work does not belong inside a worker run: a run that drives simulators, a full test \
        matrix or a batch over many inputs is killed at its deadline and leaves scratch behind. \
        If this item needs a command that runs longer than a few minutes, do not ask the worker \
        to run it — say in How that it should be split into three items: one that writes the \
        script, a `flow:job` item that runs it (its detail gives `run:`, `timeout:` and the \
        `commit:` paths it writes), and a write-up that `needs:` the job and reads its output.

        \(current)
        Return ONLY JSON, no prose, no code fences, in this shape:
        {"items": [{"id": "\(item.id)", "title": "\(item.title)", "size": "M",
                    "verify": "cd … && …", "what": "…", "how": "…",
                    "validation": ["…", "…"], "outOfScope": ["…"]}]}
        """
    }

    /// The worker's turn budget and this project's measured turns per size, as
    /// `buildPrompt` folds them in — empty when the caller gave none.
    private static func turnsSection(_ turns: TurnHistory?) -> String {
        guard let turns else { return "" }
        return "\n\(turns.promptSection)\n"
    }

    /// The "Existing …" block `buildPrompt` folds into the prompt for a
    /// re-groom — empty for a draft with no detail file yet.
    private static func existingDetailSection(_ detail: BacklogItemDetail?) -> String {
        guard let detail else { return "" }
        var section = ""
        if let what = detail.what, !what.isEmpty { section += "\nExisting What:\n\(what)\n" }
        if let approach = detail.approach, !approach.isEmpty {
            section += "\nExisting How:\n\(approach)\n"
        }
        if !detail.acceptanceCriteria.isEmpty {
            section += "\nExisting Validation:\n"
                + detail.acceptanceCriteria.map { "- \($0)" }.joined(separator: "\n") + "\n"
        }
        if !detail.outOfScope.isEmpty {
            section += "\nExisting Out of Scope:\n"
                + detail.outOfScope.map { "- \($0)" }.joined(separator: "\n") + "\n"
        }
        if !detail.premise.isEmpty {
            section += "\nExisting Premise:\n"
                + detail.premise.map { "- \($0)" }.joined(separator: "\n") + "\n"
        }
        return section
    }
}

extension GroomingTurnHistory {

    /// This project's runs out of the ledger: the records for `projectPath`
    /// (the filter `BacklogAutopilot.landedPhaseSamples` applies) that carry
    /// both a declared size and a worker turn count. A record missing either
    /// measured nothing a size can be held against.
    init(records: [TaskMetricRecord], projectPath: String?, budget: Int) {
        guard let projectPath else {
            self.init(samples: [], budget: budget)
            return
        }
        let samples = records.compactMap { record -> Sample? in
            guard KiteloopProject.isSamePath(record.projectPath, projectPath),
                  let size = record.declaredSize, let turns = record.workerTurns else { return nil }
            return Sample(size: size, turns: turns, cutShort: record.workerCutShort == true)
        }
        self.init(samples: samples, budget: budget)
    }
}
