import Charts
import SwiftUI

/// One project, in the order its Overview page on the Mac has it: what waits
/// on you, your to-dos, who is on duty and for what, the last thing each
/// routine said — and, for a project that runs its backlog unattended, the
/// autopilot's card and the queue. Refreshes every 10 s while it is up.
struct ProjectView: View {
    @Bindable var connection: ConnectionStore
    let project: String
    @State private var model: ProjectViewModel
    @State private var gates = NowViewModel()
    @State private var agents: AgentsViewModel
    /// Answers the rows that are answered where they are read.
    @State private var waiting = WaitingViewModel()
    @State private var hiring = false
    @State private var newTodo = ""
    @State private var now = Date()
    private let router = AppRouter.shared
    /// The routine's run a tapped notification asked for.
    @State private var routineRun: PushRoute?
    /// A message in Latest that no routine sent, opened to be read in full.
    @State private var reading: NoticeInfo?
    @AppStorage(ProjectViewModel.autopilotControlsKey) private var showsAutopilot = false
    /// The item a tapped approval asked to review, until its gate is read.
    @State private var wantedGate: String?
    /// The gate whose review that tap opened.
    @State private var reviewing: NowViewModel.Gate?
    /// Said when the approval that was tapped is no longer at its gate.
    @State private var gateNote: String?

    init(connection: ConnectionStore, project: String) {
        self.connection = connection
        self.project = project
        _model = State(initialValue: ProjectViewModel(project: project))
        let agents = AgentsViewModel()
        agents.project = project
        agents.holdsProject = true
        _agents = State(initialValue: agents)
    }

    private var client: ControlClient { ControlClient(baseURL: connection.baseURL, token: connection.token) }
    private var projectGates: [NowViewModel.Gate] { gates.gates.filter { $0.project == project } }

    var body: some View {
        VStack(spacing: 0) {
            RefreshStatusBar(state: model.freshness) { Task { await refreshAll() } }
            Divider()
            if model.isOpen {
                projectList
            } else {
                ContentUnavailableView("\(project) is not open", systemImage: "folder",
                                       description: Text("Open it in Kiteloop on the Mac and this page fills in."))
            }
        }
        .navigationTitle(project)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                await refreshAll()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        // Each time the router goes somewhere, and when this page first
        // appears: what was open over the page closes, and what was asked for opens.
        .onChange(of: router.generation, initial: true) { land() }
        .onChange(of: routineRun) { if routineRun == nil, case .run = router.over { router.over = nil } }
        .onChange(of: reviewing) { if reviewing == nil, wantedGate == nil, case .gate = router.over { router.over = nil } }
        .sheet(isPresented: Binding(get: { routineRun != nil }, set: { if !$0 { routineRun = nil } })) {
            if let route = routineRun {
                RoutineRunSheet(route: route, client: client) {
                    if let agent = route.agent { router.go(.chat(project: project, agent: agent)) }
                }
            }
        }
        .sheet(isPresented: $hiring) {
            HireAgentSheet(project: project) { hire in
                await agents.hire(client, hire) ? nil : (agents.error ?? "The Mac did not hire it.")
            }
        }
        .sheet(item: $reading) { NoticeTextSheet(notice: $0) }
        .navigationDestination(item: $reviewing) { gate in
            GateReviewView(model: gates, client: client, gate: gate)
        }
    }

    /// Opens the review a tapped approval asked for once the gates are read,
    /// or says the item has left its gate.
    private func openWantedGate() {
        guard let item = wantedGate, gates.loaded else { return }
        wantedGate = nil
        reviewing = NowViewModel.gate(item: item, project: project, in: gates.gates)
        gateNote = reviewing == nil ? "\(item) is no longer waiting for approval." : nil
        // An item that left its gate has no page: the project's is what shows.
        if reviewing == nil { router.over = nil }
    }

    private var projectList: some View {
        List {
            notes
            if let pinned = model.project?.pinned, let name = model.project?.pinnedName {
                Section {
                    NavigationLink(value: FileRoute(path: pinned)) {
                        Label(name, systemImage: "pin.fill")
                    }
                    .accessibilityIdentifier("project-pinned-document")
                }
            }
            waitingSection
            numbersSection
            todoSection
            agentsSection
            Section {
                NavigationLink(value: RoutinesRoute(project: project)) {
                    Label("Routines", systemImage: "clock.arrow.2.circlepath")
                }
                .accessibilityIdentifier("project-routines")
            }
            latestSection
            if model.usesAutopilot(controlsShown: showsAutopilot) { autopilotSections }
            Section("Workspace") {
                NavigationLink(value: WorkspaceDestination.changes) {
                    Label("Uncommitted changes", systemImage: "plusminus")
                }
                NavigationLink(value: WorkspaceDestination.files) {
                    Label("Files", systemImage: "folder")
                }
                NavigationLink(value: WorkspaceDestination.preview) {
                    Label("Web preview", systemImage: "safari")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationDestination(for: NowViewModel.Gate.self) { gate in
            GateReviewView(model: gates, client: client, gate: gate)
        }
        .navigationDestination(for: String.self) { project in
            QueueListView(connection: connection, project: project)
        }
        .navigationDestination(for: RoutinesRoute.self) { route in
            RoutinesView(connection: connection, project: route.project)
        }
        .navigationDestination(for: WorkspaceDestination.self) { destination in
            switch destination {
            case .changes: ChangesView(project: project, client: client)
            case .files: FileView(project: project, path: "", client: client)
            case .preview: PreviewView(project: project, client: client)
            }
        }
        .navigationDestination(for: FileRoute.self) { route in
            FileView(project: project, path: route.path, client: client)
        }
        .refreshable { await refreshAll() }
    }

    @ViewBuilder
    private var notes: some View {
        ForEach([model.error, waiting.error, agents.error, gates.error].compactMap { $0 }, id: \.self) { error in
            Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red)
        }
        if let note = waiting.confirmation {
            Label(note, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
        }
        if let gateNote {
            Label(gateNote, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - Waiting on you

    /// Items at their gate, and the cards, alarms and settings changes of
    /// the Mac's waiting list that are this project's.
    @ViewBuilder
    private var waitingSection: some View {
        let cards = model.overview?.cards ?? []
        if !projectGates.isEmpty || !cards.isEmpty {
            Section("Waiting on you") {
                ForEach(projectGates) { gate in
                    NavigationLink(value: gate) { gateRow(gate) }
                }
                ForEach(cards) { row in
                    WaitingRow(row: row, now: now, model: waiting, client: client,
                               open: { router.go($0) },
                               answered: { await refreshAll() })
                }
            }
        }
    }

    private func gateRow(_ gate: NowViewModel.Gate) -> some View {
        let refused = gate.item.gate?.state == "refused"
        return Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(gate.item.title ?? gate.item.id).font(.callout)
                if refused, let reason = gate.item.gate?.reason {
                    Text("Refused: \(reason)").font(.caption2).foregroundStyle(.red).lineLimit(2)
                }
            }
        } icon: {
            Image(systemName: refused ? "xmark.octagon.fill" : "hand.raised.fill")
                .foregroundStyle(refused ? .red : .orange)
        }
    }

    // MARK: - To do

    /// The person's own list: tick one, or add one.
    /// What the project measures itself by; left out where it keeps nothing.
    @ViewBuilder
    private var numbersSection: some View {
        if let numbers = model.overview?.numbers, !numbers.isEmpty {
            Section("Numbers") {
                ForEach(numbers) { NumberRow(number: $0) }
            }
        }
    }

    private var todoSection: some View {
        Section("To do") {
            ForEach(model.overview?.todos ?? []) { todo in
                HStack(alignment: .top, spacing: 10) {
                    Button { Task { await model.finish(client, todo: todo) } } label: {
                        Image(systemName: "circle").font(.title3).foregroundStyle(todo.isDue ? .orange : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Mark \(todo.title ?? "to-do") done")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(todo.title ?? "").font(.callout)
                        if let detail = todo.detail, !detail.isEmpty {
                            Text(detail).font(.caption2).foregroundStyle(todo.isDue ? .orange : .secondary)
                        }
                    }
                }
                .accessibilityIdentifier("project-todo")
            }
            HStack {
                TextField("Add a to-do", text: $newTodo)
                    .submitLabel(.done)
                    .onSubmit { addTodo() }
                    .accessibilityIdentifier("project-todo-new")
                if !newTodo.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Add") { addTodo() }
                }
            }
        }
    }

    private func addTodo() {
        let title = newTodo
        Task { if await model.addTodo(client, title: title) { newTodo = "" } }
    }

    // MARK: - Agents

    /// Each agent with what it does next; a tap opens the conversation.
    private var agentsSection: some View {
        Section("Agents") {
            if agents.loaded, agents.agents.isEmpty {
                Text("No agents hired for this project yet.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(agents.agents) { agent in
                Button { router.go(.chat(project: project, agent: agent.id)) } label: {
                    HomeAgentRow(agent: onDuty(agent))
                }
            }
            Button { hiring = true } label: {
                Label("Hire an agent", systemImage: "person.badge.plus")
            }
            .accessibilityIdentifier("hire-agent")
        }
    }

    /// The agent as the overview has it, routines and all; before the
    /// overview has answered, what the agent list says of it.
    private func onDuty(_ agent: AgentInfo) -> ProjectOverviewInfo.Agent {
        model.overview?.onDuty?.first { $0.id == agent.id }
            ?? ProjectOverviewInfo.Agent(id: agent.id, name: agent.name, state: agent.state, standing: agent.model)
    }

    // MARK: - Latest

    /// The last thing each routine or script said about the project.
    @ViewBuilder
    private var latestSection: some View {
        let latest = model.overview?.latest ?? []
        if !latest.isEmpty {
            Section("Latest") {
                ForEach(latest) { notice in
                    Button { open(notice) } label: { NoticeRow(notice: notice) }.buttonStyle(.plain)
                }
            }
        }
    }

    /// A routine's message opens that run, in full; any other, its own text.
    private func open(_ notice: NoticeInfo) {
        guard let routine = notice.routine, let run = notice.run else {
            reading = notice
            return
        }
        var info = ["project": project, "kind": "routine", "routine": routine, "run": run]
        if let agent = notice.agent { info["agent"] = agent }
        routineRun = PushRoute(userInfo: info)
    }

    // MARK: - Autopilot

    @ViewBuilder
    private var autopilotSections: some View {
        Section("Autopilot") {
            StatusCard(state: model.state, run: model.autopilot?.run,
                       spend: model.autopilot?.sessionSpendUSD, cap: model.autopilot?.sessionCostCapUSD,
                       acting: model.acting) { Task { await model.toggle(client) } }
        }
        if let gate = model.project?.gate, let item = gate.item {
            Section("Merge gate") {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Verifying the merged tree").font(.callout)
                        Text(item).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        queueSection
    }

    /// What the router asked for over this page: a routine's run, or an
    /// item's review once the gates are read. Whatever was open closes first.
    private func land() {
        guard router.project == project else { return }
        hiring = false
        reading = nil
        gateNote = nil
        wantedGate = nil
        reviewing = nil
        routineRun = nil
        switch router.over {
        case .run(let route): routineRun = route
        case .gate(let item):
            wantedGate = item
            openWantedGate()
        case nil: break
        }
    }

    private func refreshAll() async {
        await model.refresh(client)
        await agents.refresh(client)
        await gates.refresh(client)
        openWantedGate()
        now = Date()
        WatchLink.shared.update(WatchContext(
            baseURL: connection.baseURL, token: connection.token, project: project,
            agents: agents.agents.map { WatchContext.Agent(id: $0.id, name: $0.name ?? $0.id) }))
    }

    private var queueSection: some View {
        Section("Queue") {
            NavigationLink(value: project) {
                if let queue = model.project?.queue {
                    HStack(spacing: 14) {
                        readyCount(queue)
                        count(queue.active ?? 0, "running", .green)
                        count(queue.awaitingApproval ?? 0, "at gates", .orange)
                        count(queue.blocked ?? 0, "blocked", .red)
                    }
                } else {
                    Text("Open the queue")
                }
            }
        }
    }

    /// "1 of 5 can start" when the Mac says fewer can run than are ready;
    /// otherwise — or from an older Mac without `runnable` — the ready count.
    @ViewBuilder
    private func readyCount(_ queue: QueueCounts) -> some View {
        let ready = queue.ready ?? 0
        if let runnable = queue.runnable, runnable < ready {
            count(runnable, "of \(ready) can start", .blue)
        } else {
            count(ready, "ready", .blue)
        }
    }

    private func count(_ n: Int, _ label: String, _ tint: Color) -> some View {
        VStack(spacing: 1) {
            Text("\(n)").font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(n == 0 ? .secondary : tint)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// The project's Workspace section: its working tree and its web preview.
enum WorkspaceDestination: Hashable {
    case changes, files, preview
}

/// One of the project's numbers: where it stands, how it moved, and a line
/// of the past days.
struct NumberRow: View {
    let number: NumberInfo

    private var tint: Color { number.belowFloor == true ? .red : number.reachedGoal == true ? .green : .primary }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(number.title).font(.callout)
                if !number.detail.isEmpty {
                    Text(number.detail).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let points = number.points, points.count > 1 {
                Chart(points, id: \.day) { point in
                    LineMark(x: .value("Day", point.day), y: .value(number.title, point.value))
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartYScale(domain: .automatic(includesZero: false))
                .foregroundStyle(tint.opacity(0.7))
                .frame(width: 64, height: 24)
                .accessibilityHidden(true)
            }
            Text(number.valueWords).font(.title3.weight(.semibold)).foregroundStyle(tint).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("project-number-\(number.name)")
    }
}
