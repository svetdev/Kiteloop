import KiteloopCore
import SwiftUI

/// The project's front page: what waits on you, what is yours to do, who is on duty and for what,
/// the last thing each routine or script said, and the backlog's open work
/// where the project keeps one. Every card leads to the page that deals with
/// it — an agent's chat, the Routines page, the Backlog, the Autopilot.
struct ProjectOverviewView: View {
    /// Where a click on the page goes.
    enum Destination: Equatable {
        case agent(String)
        case routines
        case backlog
        case autopilot
        case waiting(WaitingOnYou.Row)
    }

    let projectName: String
    let reading: ProjectOverview.Reading
    /// The rows of the waiting list that are this project's.
    let waiting: [WaitingOnYou.Row]
    let center: NoticeCenter
    let board: TodoBoard
    @State private var todoWatcher: DirectoryWatcher?
    let projectRoot: URL
    let open: (Destination) -> Void

    @State private var notices: [Notice] = []
    /// What the project measures itself by, read from its files.
    @State private var numbers: [ProjectNumber] = []
    @State private var newTodo = ""
    @State private var problem: String?

    /// The waiting rows drawn under "Waiting on you": a to-do has its own
    /// section, with the ones not yet due beside the ones that are.
    private var gates: [WaitingOnYou.Row] {
        waiting.filter { if case .todo = $0.gate { false } else { true } }
    }

    private var overview: ProjectOverview { ProjectOverview.capture(reading, notices: notices) }

    var body: some View {
        // Redrawn each minute, so "next in 20 minutes" does not go stale on a
        // page nothing else is changing.
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            page(overview)
        }
        // Read off the main thread, and again whenever a notice is raised or
        // acknowledged — on this Mac or from the phone.
        .task(id: center.revision) {
            let log = center.log
            notices = await Task.detached { log.all() }.value
        }
        // The file may have been edited by hand or by an agent since — and
        // may be again while the page is open: its folder is watched, and a
        // change there reads the file again.
        .task {
            board.reload(projectRoot)
            let board = board, root = projectRoot
            await readNumbers()
            todoWatcher = DirectoryWatcher(directories: [root.appending(path: ".kiteloop")]) {
                Task { @MainActor in
                    board.reload(root)
                    await readNumbers()
                }
            }
        }
        .onDisappear { todoWatcher = nil }
        .accessibilityIdentifier("project-overview")
    }

    private func page(_ overview: ProjectOverview) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xl) {
                VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                    Text(projectName).font(.title2.weight(.semibold))
                    Text(overview.summary(waiting: gates.count))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("overview-summary")
                }
                if !gates.isEmpty {
                    OverviewSection(title: "Waiting on you", id: "waiting") {
                        ForEach(gates) { row in waitingRow(row) }
                    }
                }
                if !numbers.isEmpty {
                    OverviewSection(title: "Numbers", id: "numbers") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: KiteloopTokens.Spacing.lg, alignment: .top)],
                                  alignment: .leading, spacing: KiteloopTokens.Spacing.lg) {
                            ForEach(numbers) { OverviewNumberCard(number: $0) }
                        }
                    }
                }
                OverviewSection(title: "Yours to do", id: "todos") {
                    ForEach(overview.todos) { entry in
                        OverviewTodoRow(entry: entry) { change { _ = try await board.setDone(entry.id, true, in: projectRoot) } }
                    }
                    addTodo
                }
                OverviewSection(title: "On duty", id: "duty") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: KiteloopTokens.Spacing.lg, alignment: .top)],
                              alignment: .leading, spacing: KiteloopTokens.Spacing.lg) {
                        ForEach(overview.cards) { card in
                            OverviewAgentCard(card: card, open: open)
                        }
                    }
                    if overview.cards.allSatisfy(\.isOnCall) { noRoutines }
                }
                if !overview.recent.isEmpty {
                    OverviewSection(title: "Latest", id: "recent") {
                        ForEach(overview.recent) { notice in
                            OverviewNoticeRow(notice: notice,
                                              destination: Self.destination(for: notice, members: reading.members),
                                              open: open)
                        }
                    }
                }
                if let work = overview.work {
                    OverviewSection(title: "Work in flight", id: "work") {
                        OverviewWorkRow(work: work, open: open)
                    }
                }
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(KiteloopTokens.Spacing.xl + KiteloopTokens.Spacing.md)
            .frame(maxWidth: .infinity)
        }
    }

    private func readNumbers() async {
        let store = NumberStore(projectRoot: projectRoot)
        numbers = await Task.detached { store.numbers(now: Date(), calendar: .current) }.value
    }

    /// An alarm's row carries the button that acknowledges it; every other
    /// row leads to the page that deals with it.
    @ViewBuilder
    private func waitingRow(_ row: WaitingOnYou.Row) -> some View {
        if case .alarm(let noticeID) = row.gate {
            OverviewAlarmRow(title: row.title, detail: row.detail, source: row.agentName, since: row.since) {
                _ = center.acknowledge(noticeID)
            }
            .accessibilityIdentifier("overview-alarm-\(noticeID)")
        } else {
            OverviewLinkRow(symbol: Self.symbol(for: row.gate), tint: .orange, title: row.title,
                            detail: row.subtitle, when: row.since) { open(.waiting(row)) }
        }
    }

    private var addTodo: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
            HStack(spacing: KiteloopTokens.Spacing.md) {
                TextField("Add something to do…", text: $newTodo)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                    .accessibilityIdentifier("overview-todo-field")
                Button("Add", action: add)
                    .disabled(newTodo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("overview-todo-add")
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func add() {
        let title = newTodo
        change {
            if case .failure(let refusal) = try await board.add(["title": title], by: nil, in: projectRoot) {
                problem = refusal.reason
            } else {
                newTodo = ""
            }
        }
    }

    /// Makes a change to the to-dos, and says so under the field when the
    /// project's file could not be written.
    private func change(_ work: @escaping @MainActor () async throws -> Void) {
        problem = nil
        Task {
            do { try await work() } catch { problem = "Could not write the to-dos: \(error.localizedDescription)" }
        }
    }

    private var noRoutines: some View {
        HStack(spacing: KiteloopTokens.Spacing.md) {
            Text("No routines yet. A routine sends an agent a prompt on a schedule, or when something happens.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Routines…") { open(.routines) }
                .buttonStyle(.link)
                .accessibilityIdentifier("overview-add-routine")
        }
    }

    // MARK: - Reading the project

    /// Where a notice leads: its agent's chat when the team has that agent,
    /// the Routines page for a routine's, and nowhere for a script's.
    static func destination(for notice: Notice, members: [ProjectOverview.Member]) -> Destination? {
        let key = notice.agent?.lowercased()
        if let member = members.first(where: { $0.id.lowercased() == key || $0.name.lowercased() == key }) {
            return .agent(member.id)
        }
        return notice.routine == nil ? nil : .routines
    }

    static func symbol(for gate: WaitingOnYou.Row.Gate) -> String {
        switch gate {
        case .approval: return "checkmark.seal"
        case .question: return "questionmark.bubble"
        case .stale: return "hourglass"
        case .configChange: return "gearshape"
        case .alarm: return "bell.badge.fill"
        case .todo: return "circle"
        }
    }
}

/// A titled block of the page.
private struct OverviewSection<Content: View>: View {
    let title: String
    let id: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.md) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("overview-section-\(id)")
            content()
        }
    }
}

/// The page's card surface, shared with the routine cards' look.
private struct OverviewCardSurface: ViewModifier {
    var tint: Color = .primary

    func body(content: Content) -> some View {
        content
            .padding(KiteloopTokens.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: KiteloopTokens.Radius.lg))
            .overlay(RoundedRectangle(cornerRadius: KiteloopTokens.Radius.lg)
                .strokeBorder(tint.opacity(KiteloopTokens.Opacity.medium)))
    }
}

/// One number the project keeps: where it stands, how it moved over the
/// week, its goal if it has one, and a line of the past days.
private struct OverviewNumberCard: View {
    let number: ProjectNumber

    private var tint: Color { number.belowFloor ? .red : number.reachedGoal ? .green : .primary }

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
            Text(number.label).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: KiteloopTokens.Spacing.md) {
                Text(ProjectNumber.words(number.value)).font(.title.weight(.semibold)).foregroundStyle(tint)
                if let goal = number.definition.goal {
                    Text("of \(ProjectNumber.words(goal))").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                NumberLine(values: number.points.map(\.value)).stroke(tint.opacity(0.7), lineWidth: 1.5)
                    .frame(width: 64, height: 24)
            }
            Text(number.changeWords ?? "as of \(number.at.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundStyle(.secondary)
        }
        .modifier(OverviewCardSurface(tint: tint))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("overview-number-\(number.name)")
    }
}

/// A number's past days as a line from its lowest value to its highest.
struct NumberLine: Shape {
    let values: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1, let low = values.min(), let high = values.max() else { return path }
        let span = high - low
        for (index, value) in values.enumerated() {
            let x = rect.minX + rect.width * CGFloat(index) / CGFloat(values.count - 1)
            let y = span == 0 ? rect.midY : rect.maxY - rect.height * CGFloat((value - low) / span)
            if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}

/// One agent: its state, and each routine it carries with when that next
/// falls and how it last went.
private struct OverviewAgentCard: View {
    let card: ProjectOverview.Card
    let open: (ProjectOverviewView.Destination) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.md) {
            Button {
                open(card.state == nil ? .routines : .agent(card.id))
            } label: {
                HStack(spacing: KiteloopTokens.Spacing.md) {
                    Circle().fill(Self.tint(of: card.state)).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                        Text(card.name).font(.headline).lineLimit(1)
                        Text(card.standing).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(card.state == nil ? "A routine names \(card.name), and this project's team has no such agent."
                                    : "Open the chat with \(card.name)")
            .accessibilityIdentifier("overview-agent-\(card.id)")
            if !card.duties.isEmpty { Divider() }
            ForEach(card.duties) { duty in
                Button { open(.routines) } label: { dutyRow(duty) }
                    .buttonStyle(.plain)
                    .help("Open Routines")
                    .accessibilityIdentifier("overview-duty-\(duty.id)")
            }
        }
        .modifier(OverviewCardSurface(tint: card.needsALook ? .red : .primary))
    }

    private func dutyRow(_ duty: ProjectOverview.Duty) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: KiteloopTokens.Spacing.md) {
            Image(systemName: RoutineCard.symbol(for: duty.routine.trigger))
                .font(.caption)
                .foregroundStyle(duty.routine.armed ? Color.orange : Color.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                Text(duty.routine.name).font(.callout).lineLimit(1)
                HStack(spacing: KiteloopTokens.Spacing.sm) {
                    Circle().fill(RoutineCard.tint(of: duty.last)).frame(width: 6, height: 6)
                    Text(RoutineCard.status(for: duty.routine, next: duty.next, last: duty.last))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    static func tint(of state: ProjectOverview.Member.State?) -> Color {
        switch state {
        case .working: return .green
        case .idle: return .secondary
        case .stopped: return .orange
        case nil: return .red
        }
    }
}

/// An alarm nobody has acknowledged, with the button that does.
private struct OverviewAlarmRow: View {
    let title: String
    let detail: String?
    let source: String?
    let since: Date?
    let acknowledge: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: KiteloopTokens.Spacing.md) {
            Image(systemName: "bell.badge.fill").foregroundStyle(.red).frame(width: 20)
            VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                Text(title).font(.callout.weight(.semibold))
                if let detail, !detail.isEmpty {
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                }
                Text(Self.footnote(source: source, since: since)).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer(minLength: KiteloopTokens.Spacing.md)
            Button("Acknowledge", action: acknowledge)
                .help("Say you have seen it. Its reminders stop.")
        }
        .modifier(OverviewCardSurface(tint: .red))
    }

    static func footnote(source: String?, since: Date?) -> String {
        [source, since.map { $0.formatted(.relative(presentation: .named)) }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// One of the person's to-dos, with the circle that marks it done.
private struct OverviewTodoRow: View {
    let entry: ProjectOverview.OpenTodo
    let done: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: KiteloopTokens.Spacing.md) {
            Button(action: done) {
                Image(systemName: "circle").foregroundStyle(entry.isDue ? Color.teal : Color.secondary)
            }
            .buttonStyle(.plain)
            .help("Mark done")
            .accessibilityIdentifier("overview-todo-done-\(entry.id)")
            VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                Text(entry.todo.title).font(.callout.weight(entry.isDue ? .medium : .regular))
                    .foregroundStyle(entry.isDue ? Color.primary : Color.secondary)
                if !entry.detail.isEmpty {
                    Text(entry.detail).font(.caption)
                        .foregroundStyle(entry.detail.hasPrefix("overdue") ? Color.red : Color.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if let by = entry.todo.addedBy {
                Text(by).font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, KiteloopTokens.Spacing.xs)
    }
}

/// A row that leads somewhere: something waiting on the person.
private struct OverviewLinkRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    let when: Date?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: KiteloopTokens.Spacing.md) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 20)
                VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                    Text(title).font(.callout.weight(.medium)).lineLimit(2)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: KiteloopTokens.Spacing.md)
                if let when {
                    Text(when.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.tertiary)
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .modifier(OverviewCardSurface())
        }
        .buttonStyle(.plain)
    }
}

/// The last thing one routine or script said.
private struct OverviewNoticeRow: View {
    let notice: Notice
    let destination: ProjectOverviewView.Destination?
    let open: (ProjectOverviewView.Destination) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: KiteloopTokens.Spacing.md) {
            Image(systemName: notice.routine == nil ? "antenna.radiowaves.left.and.right" : "clock.arrow.2.circlepath")
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                Text(notice.title).font(.callout.weight(.medium)).lineLimit(1)
                if !notice.text.isEmpty {
                    Text(notice.text).font(.callout).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
                }
                Text(Self.footnote(for: notice)).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer(minLength: KiteloopTokens.Spacing.md)
            if let destination {
                Button("Open") { open(destination) }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("overview-notice-\(notice.id)")
            }
        }
        .modifier(OverviewCardSurface())
    }

    /// When it was said, and what became of telling the phone.
    static func footnote(for notice: Notice) -> String {
        ([notice.at.formatted(.relative(presentation: .named))] + [notice.told].compactMap { $0 })
            .joined(separator: " · ")
    }
}

/// The backlog's open work in one line, with the pages that deal with it.
private struct OverviewWorkRow: View {
    let work: ProjectOverview.Work
    let open: (ProjectOverviewView.Destination) -> Void

    var body: some View {
        HStack(spacing: KiteloopTokens.Spacing.lg) {
            Image(systemName: work.running ? "bolt.fill" : "checklist")
                .foregroundStyle(work.running ? Color.yellow : Color.indigo)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                Text(Self.line(for: work)).font(.callout.weight(.medium))
                Text(work.running ? "Autopilot is on an item now" : "Autopilot is not running")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: KiteloopTokens.Spacing.md)
            Button("Backlog") { open(.backlog) }.accessibilityIdentifier("overview-open-backlog")
            Button("Autopilot") { open(.autopilot) }.accessibilityIdentifier("overview-open-autopilot")
        }
        .modifier(OverviewCardSurface())
    }

    static func line(for work: ProjectOverview.Work) -> String {
        let counts = work.counts.map { "\($0.count) \($0.label)" }
        return counts.isEmpty ? "Nothing open in the backlog" : counts.joined(separator: " · ")
    }
}
