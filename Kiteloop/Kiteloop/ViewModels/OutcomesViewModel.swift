import Foundation
import KiteloopCore
import os.log

private let outcomesLog = Logger(subsystem: "ai.kasatkin.kiteloop", category: "outcomes")

/// The Outcomes page of one project: its outcomes as `OutcomeStore` reads
/// them, the latest changes from their history, and the pending proposals a
/// person answers here — through the same `OutcomeBook.answer` the control
/// API's approve and reject routes call.
///
/// Re-read whenever `outcomes.json` changes on disk — an agent's evidence or
/// proposal over the API, a run's settlement — with the watcher the backlog
/// uses, which survives the atomic replace every write makes.
@Observable
@MainActor
final class OutcomesViewModel {
    /// How many history lines the page shows.
    nonisolated static let historyLimit = 20

    let store: OutcomeStore
    private(set) var book = OutcomeBook()
    private(set) var history: [OutcomeHistoryEntry] = []
    /// Why the last read or answer failed; nil when it worked.
    private(set) var lastError: String?
    private(set) var hasLoaded = false
    /// The project's goal line, from its settings.
    private(set) var goal: String?

    @ObservationIgnored private weak var backlog: BacklogViewModel?
    @ObservationIgnored private let project: KiteloopProject?
    @ObservationIgnored private var watcher: BacklogFileWatcher?

    init(project: KiteloopProject?, store: OutcomeStore, backlog: BacklogViewModel?) {
        self.project = project
        self.store = store
        self.backlog = backlog
    }

    /// A page over fixed contents, for a preview: nothing is read or watched.
    init(preview book: OutcomeBook, history: [OutcomeHistoryEntry], goal: String?) {
        self.project = nil
        self.store = OutcomeStore(projectRoot: URL(fileURLWithPath: "/dev/null"))
        self.book = book
        self.history = history
        self.goal = goal
        self.hasLoaded = true
    }

    // MARK: - Reading

    func start() {
        reload()
        guard watcher == nil, project != nil else { return }
        let fileWatcher = BacklogFileWatcher { [weak self] in
            Task { @MainActor [weak self] in self?.reload() }
        }
        fileWatcher.watch(url: store.fileURL)
        watcher = fileWatcher
    }

    func stop() {
        watcher?.stop()
        watcher = nil
    }

    func reload() {
        guard project != nil else { return }
        let store = store, project = project
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) { () -> Result<(OutcomeBook, [OutcomeHistoryEntry]), Error> in
                Result(catching: { (try store.load(), store.history(limit: OutcomesViewModel.historyLimit)) })
            }.value
            let goal = project?.loadConfig().goal
            self?.apply(read, goal: goal)
        }
    }

    private func apply(_ read: Result<(OutcomeBook, [OutcomeHistoryEntry]), Error>, goal: String?) {
        self.goal = goal
        hasLoaded = true
        switch read {
        case .success(let (book, history)):
            self.book = book
            self.history = history
            lastError = nil
        case .failure(let error):
            lastError = String(describing: error)
            outcomesLog.error("Outcomes not read: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - What the page shows

    var outcomes: [Outcome] { book.outcomes }
    var proposals: [OutcomeProposal] { book.proposals }

    func outcomes(of kind: OutcomeKind) -> [Outcome] {
        book.outcomes.filter { $0.kind == kind }
    }

    /// How many outcomes are in each status, most first, then by name.
    var statusCounts: [(status: String, count: Int)] {
        let counts = Dictionary(grouping: book.outcomes, by: OutcomeStatus.status(of:)).mapValues(\.count)
        return counts.map { ($0.key, $0.value) }.sorted { ($0.count, $1.status) > ($1.count, $0.status) }
    }

    func status(of outcome: Outcome) -> String { OutcomeStatus.status(of: outcome) }

    func blockedOn(_ outcome: Outcome) -> [String] {
        OutcomeStatus.blockedOn(outcome, in: book.outcomes)
    }

    /// The backlog items serving an outcome, counted by status.
    func servedBy(_ outcome: Outcome) -> OutcomeRollup {
        OutcomeRollup(servedBy: outcome.servedBy, statuses: backlogStatuses)
    }

    private var backlogStatuses: [String: String] {
        let items = backlog?.backlogFile?.sections.flatMap(\.items) ?? []
        return Dictionary(items.map { ($0.id, $0.status.rawValue) }) { first, _ in first }
    }

    func title(of outcomeID: String) -> String {
        book.outcomes.first { $0.id == outcomeID }?.title ?? outcomeID
    }

    // MARK: - Answering a proposal

    /// The person's answer, written as the gated API routes write it.
    func answer(_ proposal: OutcomeProposal, approve: Bool) {
        let store = store, id = proposal.id
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<OutcomeProposal, Error> in
                Result(catching: { try store.update { try $0.answer(id, approve: approve, by: OutcomesViewModel.personName, at: Date()) } })
            }.value
            if case .failure(let error) = result { self?.lastError = String(describing: error) }
            self?.reload()
        }
    }

    /// Who the history names for an answer given on this page.
    nonisolated static let personName = "person (in the app)"
}

/// The backlog items serving an outcome: how many are done, in flight,
/// blocked, not started, and named but no longer in the backlog.
struct OutcomeRollup: Equatable {
    var done = 0
    var active = 0
    var blocked = 0
    var waiting = 0
    var missing = 0

    init(servedBy: [String], statuses: [String: String]) {
        for id in servedBy { count(statuses[id]) }
    }

    var total: Int { done + active + blocked + waiting + missing }

    private mutating func count(_ status: String?) {
        switch status {
        case "done": done += 1
        case "active", "in-review", "awaiting-approval": active += 1
        case "blocked": blocked += 1
        case nil: missing += 1
        default: waiting += 1
        }
    }
}
