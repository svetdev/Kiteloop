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

struct RootTabView: View {
    /// The tabs, so a row on Waiting can hand the person to Projects.
    enum Tab: Hashable { case projects, waiting, fleet }

    @Bindable var connection: ConnectionStore
    private let push = PushRegistration.shared
    @State private var tab = Tab.projects
    /// Held here, not by its screen: the badge counts while another tab is up.
    @State private var waiting = WaitingViewModel()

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
        .task(id: connection.currentID) {
            waiting = WaitingViewModel()
            while !Task.isCancelled {
                await waiting.refresh(client)
                try? await Task.sleep(for: .seconds(waiting.freshness.interval))
            }
        }
    }
}
