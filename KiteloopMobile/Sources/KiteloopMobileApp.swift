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
    /// Asks to notify — or, in a debug build started with a page to open,
    /// goes to that page and asks nothing, so the page can be looked at.
    private func start() {
        #if DEBUG
        if let page = AppRouter.launchDestination(ProcessInfo.processInfo.environment["KITELOOP_OPEN"]) {
            return router.go(page)
        }
        #endif
        push.start()
    }
}

struct RootTabView: View {
    typealias Tab = AppRouter.Tab

    @Bindable var connection: ConnectionStore
    private let push = PushRegistration.shared
    /// Which tab is up, and what each shows, is the router's to say.
    @Bindable private var router = AppRouter.shared
    /// Held here, not by its screen: the badge counts while another tab is up.
    @State private var waiting = WaitingViewModel()
    /// What the Mac told the person; held here for the same reason.
    @State private var notices = NoticesViewModel()

    var client: ControlClient {
        ControlClient(baseURL: connection.baseURL, token: connection.token)
    }

    var body: some View {
        TabView(selection: $router.tab) {
            HomeView(connection: connection)
                .tabItem { Label("Home", systemImage: "house") }
                .tag(Tab.home)
            WaitingView(model: waiting, client: client) { router.go($0) }
            .tabItem { Label("Waiting", systemImage: "bell") }
            .badge(waiting.count)
            .tag(Tab.waiting)
            InboxView(model: notices, client: client, opened: $router.notice)
                .tabItem { Label("Inbox", systemImage: "tray") }
                .badge(notices.waiting)
                .tag(Tab.inbox)
            SettingsView(connection: connection)
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        // Switching Mac rebuilds every screen against the new one, so no view
        // model keeps showing the last Mac's projects.
        .id(connection.currentID)
        // Paired, so ask to notify; the token goes to whichever Mac is current.
        .task { start() }
        .task(id: "\(push.deviceToken ?? "")|\(connection.currentID ?? "")") { await push.register(with: client) }
        // Another Mac: no page of the last one's stays up.
        .onChange(of: connection.currentID) { router.reset() }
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
