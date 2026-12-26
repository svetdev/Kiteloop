import SwiftUI

@main
struct KiteloopMobileApp: App {
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var pushDelegate
    @State private var connection = ConnectionStore()

    var body: some Scene {
        WindowGroup {
            RootView(connection: connection)
        }
    }
}

struct RootView: View {
    @Bindable var connection: ConnectionStore

    var body: some View {
        if connection.configured {
            RootTabView(connection: connection)
        } else {
            ConnectView(connection: connection)
        }
    }
}

extension RootTabView {
    /// A tapped notification about a notice that belongs to no chat: the
    /// inbox opens it. Any other route is the project screen's to follow.
    private func openNotice(_ route: PushRoute?) {
        guard let route, route.opensNotice else { return }
        push.pendingRoute = nil
        openedNotice = route.notice
        tab = .inbox
    }
}

struct RootTabView: View {
    /// The tabs, so a row on Waiting can hand the person to Projects.
    enum Tab: Hashable { case projects, waiting, inbox, fleet }

    @Bindable var connection: ConnectionStore
    private let push = PushRegistration.shared
    @State private var tab = Tab.projects
    /// Held here, not by its screen: the badge counts while another tab is up.
    @State private var waiting = WaitingViewModel()
    /// What the Mac told the person; held here for the same reason.
    @State private var notices = NoticesViewModel()
    /// The notice a tapped notification asked the inbox to open.
    @State private var openedNotice: String?

    var client: ControlClient {
        ControlClient(baseURL: connection.baseURL, token: connection.token)
    }

    var body: some View {
        TabView(selection: $tab) {
            ProjectView(connection: connection)
                .tabItem { Label("Projects", systemImage: "folder") }
                .tag(Tab.projects)
            WaitingView(model: waiting, client: client) { route in
                push.pendingRoute = route
                tab = .projects
            }
            .tabItem { Label("Waiting", systemImage: "bell") }
            .badge(waiting.count)
            .tag(Tab.waiting)
            InboxView(model: notices, client: client, opened: $openedNotice)
                .tabItem { Label("Inbox", systemImage: "tray") }
                .badge(notices.waiting)
                .tag(Tab.inbox)
            FleetView(connection: connection)
                .tabItem { Label("Fleet", systemImage: "slider.horizontal.3") }
                .tag(Tab.fleet)
        }
        // Switching Mac rebuilds every screen against the new one, so no view
        // model keeps showing the last Mac's projects.
        .id(connection.currentID)
        // Paired, so ask to notify; the token goes to whichever Mac is current.
        .task { push.start() }
        .task(id: "\(push.deviceToken ?? "")|\(connection.currentID ?? "")") { await push.register(with: client) }
        .onChange(of: push.pendingRoute) { openNotice(push.pendingRoute) }
        .onAppear { openNotice(push.pendingRoute) }
        .task(id: connection.currentID) {
            waiting = WaitingViewModel()
            notices = NoticesViewModel()
            while !Task.isCancelled {
                await notices.refresh(client)
                await waiting.refresh(client)
                try? await Task.sleep(for: .seconds(waiting.freshness.interval))
            }
        }
    }
}
