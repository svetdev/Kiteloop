import SwiftUI

/// The front page: every project open on the Mac, each with what waits on
/// you, its agents and what each does next. A project's name opens its page,
/// its chevron folds its agents away; an agent opens its chat. Refreshes every 10 s while it is up.
struct HomeView: View {
    @Bindable var connection: ConnectionStore
    @State private var model = HomeViewModel()
    /// Home's stack is the router's: a tap that leads somewhere rebuilds it.
    @Bindable private var router = AppRouter.shared
    /// The projects whose agents are folded away, as `HomeFolds` keeps them.
    @AppStorage(HomeFolds.key) private var folds = ""

    private var client: ControlClient { ControlClient(baseURL: connection.baseURL, token: connection.token) }

    var body: some View {
        NavigationStack(path: $router.path) {
            VStack(spacing: 0) {
                RefreshStatusBar(state: model.freshness) { Task { await model.refresh(client) } }
                if let banner = model.compatibility.banner(macName: connection.current?.name ?? "this Mac") {
                    Label(banner, systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.vertical, 6)
                        .accessibilityIdentifier("api-version-banner")
                }
                Divider()
                content
            }
            .navigationTitle("Home")
            .navigationDestination(for: ProjectRoute.self) { route in
                ProjectView(connection: connection, project: route.project)
                    .id(route.project)
                    .onAppear { router.opened(project: route.project) }
            }
            // The chat is registered here, at the stack's root, so a stack
            // built in one step — a tap on a notification — finds it.
            .navigationDestination(for: ChatRoute.self) { route in
                ChatScreen(connection: connection, route: route).id(route)
            }
            .task {
                while !Task.isCancelled {
                    await model.refresh(client)
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        }
    }

    /// The list, or — when nothing has ever loaded — a plain statement of
    /// why, so an empty screen is never a mystery.
    @ViewBuilder
    private var content: some View {
        if model.projects.isEmpty {
            if let problem = model.freshness.problem {
                ContentUnavailableView(problem.title, systemImage: "wifi.exclamationmark", description: Text(problem.advice))
            } else if model.freshness.phase == .refreshing {
                ContentUnavailableView("Connecting to the Mac…", systemImage: "antenna.radiowaves.left.and.right",
                                       description: Text(connection.baseURL))
            } else {
                ContentUnavailableView("No projects open", systemImage: "folder",
                                       description: Text("Open a project in Kiteloop on the Mac and it appears here."))
            }
        } else {
            List {
                ForEach(model.projects) { project in
                    let folded = HomeFolds.isFolded(project.project, in: folds)
                    Section {
                        header(project, folded: folded)
                        if !folded {
                            ForEach((project.onDuty ?? []).filter(\.isOnTeam)) { agent in
                                Button { open(agent, in: project.project) } label: { HomeAgentRow(agent: agent) }
                                    .accessibilityIdentifier("home-agent-\(agent.name ?? agent.id)")
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await model.refresh(client) }
        }
    }

    /// A project's row: the chevron folds its agents away, the rest opens
    /// its page. Neither takes the row's own style, so the two are separate
    /// things to tap.
    private func header(_ project: ProjectOverviewInfo, folded: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                withAnimation { folds = HomeFolds.toggling(project.project, in: folds) }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .rotationEffect(.degrees(folded ? -90 : 0))
                    .frame(width: 28, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(folded ? "Show \(project.project)'s agents" : "Hide \(project.project)'s agents")
            .accessibilityIdentifier("home-fold-\(project.project)")
            Button { router.go(.project(project.project)) } label: { title(project, folded: folded) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home-project-\(project.project)")
        }
    }

    private func title(_ project: ProjectOverviewInfo, folded: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(project.project).font(.headline).foregroundStyle(.primary)
                Text(project.line(folded: folded)).font(.caption)
                    .foregroundStyle(folded && project.hasWorkingAgent ? .green : .secondary)
                if let numbers = project.numbersLine {
                    Text(numbers).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityIdentifier("home-numbers-\(project.project)")
                }
            }
            Spacer(minLength: 0)
            if folded, project.hasAgentNeedingALook {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    .accessibilityLabel("An agent needs a look")
            }
            if !project.asking.isEmpty {
                Text("\(project.asking.count) waiting")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
            }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    /// An agent's chat: its project's page, and the chat on top of it.
    private func open(_ agent: ProjectOverviewInfo.Agent, in project: String) {
        router.go(.chat(project: project, agent: agent.id))
    }
}

/// One agent on the Home tab: alive while it works, and what it does next.
struct HomeAgentRow: View {
    let agent: ProjectOverviewInfo.Agent

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: agent.isWorking ? "circle.hexagongrid.fill" : "person.crop.circle")
                .foregroundStyle(agent.isWorking ? .green : .secondary)
                .symbolEffect(.variableColor.iterative.reversing, isActive: agent.isWorking)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name ?? agent.id).font(.callout).foregroundStyle(.primary)
                Text(agent.line()).font(.caption2).foregroundStyle(agent.isWorking ? .green : .secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if agent.needsALook == true {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    .accessibilityLabel("Needs a look")
            }
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
        }
    }
}
