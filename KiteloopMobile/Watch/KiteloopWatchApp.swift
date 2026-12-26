import SwiftUI

/// Kiteloop on the wrist: say or type a message and it goes to an agent on
/// the Mac. The answer comes back as the notification the phone already gets.
@main
struct KiteloopWatchApp: App {
    @State private var model = WatchModel()

    var body: some Scene {
        WindowGroup {
            WatchRootView(model: model)
                .task { model.start() }
        }
    }
}
