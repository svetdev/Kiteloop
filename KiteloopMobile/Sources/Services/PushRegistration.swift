import Observation
import UIKit
import UserNotifications

/// Where a tapped notification leads: the project it came from, and the
/// agent's chat for a question or a finished turn.
struct PushRoute: Equatable {
    let project: String
    let agent: String?
    let kind: String
    /// For a routine's firing: the routine and the run the push is about,
    /// and what the alert was titled, which is the routine's name.
    var routine: String?
    var run: String?
    var title: String?
    /// The notice the push is about, as the Mac's inbox knows it, and how
    /// urgent it is: an `alarm` waits to be acknowledged.
    var notice: String?
    var urgency: String?
    /// For an item waiting at its gate: the item.
    var item: String?

    /// Reads the fields the Mac puts beside the alert (`APNs.payload`). A
    /// push leads somewhere when it names a project, or a notice to open.
    init?(userInfo: [AnyHashable: Any]) {
        let project = userInfo["project"] as? String ?? ""
        notice = (userInfo["notice"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        urgency = userInfo["urgency"] as? String
        guard !project.isEmpty || notice != nil else { return nil }
        self.project = project
        agent = (userInfo["agent"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        kind = userInfo["kind"] as? String ?? "finished"
        routine = userInfo["routine"] as? String
        run = userInfo["run"] as? String
        item = (userInfo["item"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Whether the tap should open an item's review at its gate.
    var opensGate: Bool { kind == "approval" && item != nil }

    /// Whether the tap should open the agent's chat rather than just the project.
    /// A routine's firing opens that run's reply; the chat is one tap further.
    var opensChat: Bool { agent != nil && kind != "approval" && !opensRun }

    /// Whether the tap should open one run of a routine: what it said, or why
    /// it said nothing.
    var opensRun: Bool { kind == "routine" && routine != nil && run != nil }

    /// Whether the tap should open a notice in the inbox: what a script
    /// said through the Mac, which belongs to no chat.
    var opensNotice: Bool { kind == "notice" && notice != nil }

    /// Whether it is an alarm, which waits to be acknowledged.
    var isAlarm: Bool { urgency == "alarm" }
}

/// This phone's push token, sent to the paired Mac so it can tell the phone
/// when something needs it. A tapped notification is handed to `AppRouter`.
@Observable @MainActor
final class PushRegistration: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PushRegistration()

    private(set) var deviceToken: String?
    /// The chat on screen right now, set by the chat view while it shows: a
    /// push about that agent says nothing the screen has not.
    var openChat: OpenChat?
    /// Why the last registration with the Mac did not take, for the Fleet screen.
    private(set) var problem: String?

    /// The push service this build's token belongs to: a build run from Xcode
    /// talks to the sandbox, a TestFlight build to production.
    nonisolated static var environment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }

    nonisolated static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }

    /// Takes the taps on notifications. Called while the app launches: a tap
    /// that started the app is handed over as soon as launch ends, and one
    /// with no delegate in place by then is dropped.
    func listenForTaps() {
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().setNotificationCategories([Self.alarmCategory])
    }

    /// The category the Mac gives an alarm's push (`APNs.alarmCategory`), and
    /// the button it hangs under the notification.
    static let alarmCategoryID = "alarm"
    static let acknowledgeActionID = "acknowledge"

    /// The Acknowledge button asks for the phone to be unlocked: the Mac's
    /// token is in the keychain, which a locked phone does not open.
    nonisolated static var alarmCategory: UNNotificationCategory {
        let acknowledge = UNNotificationAction(identifier: acknowledgeActionID, title: "Acknowledge",
                                               options: [.authenticationRequired])
        return UNNotificationCategory(identifier: alarmCategoryID, actions: [acknowledge], intentIdentifiers: [])
    }

    /// The Mac the phone is paired with, for an acknowledgement made from a
    /// notification while no screen is up.
    nonisolated(unsafe) static var currentClient: () -> ControlClient? = {
        let connection = ConnectionStore()
        guard connection.configured else { return nil }
        return ControlClient(baseURL: connection.baseURL, token: connection.token)
    }

    /// Tells the Mac an alarm has been seen. False when it could not be told.
    nonisolated static func acknowledge(_ notice: String, client: ControlClient?) async -> Bool {
        guard let client else { return false }
        return (try? await client.post("/v1/notices/\(notice)/acknowledge", [:])) != nil
    }

    /// Tells the Mac a notice has been opened, so its Inbox row reads as
    /// read on every device. A Mac that cannot be told leaves it unread.
    nonisolated static func opened(_ notice: String, client: ControlClient?) async {
        guard let client else { return }
        _ = try? await client.post("/v1/notices/\(notice)/opened", [:])
    }

    /// What a response to a notification asks for: the Acknowledge button
    /// says the alarm has been seen, and anything else opens what it is about.
    nonisolated static func asksToAcknowledge(action: String, route: PushRoute?) -> String? {
        action == acknowledgeActionID ? route?.notice : nil
    }

    /// Asks once for permission to notify, then for a token.
    func start() {
        listenForTaps()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else { return }
            Task { @MainActor in UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    func received(token: Data) {
        deviceToken = Self.hex(token)
    }

    /// Tells the Mac `client` reaches about this phone. Called when the token
    /// arrives or changes and whenever the phone switches Mac.
    func register(with client: ControlClient) async {
        guard let deviceToken else { return }
        do {
            let reply = try await client.post("/v1/devices/push", [
                "token": deviceToken, "environment": Self.environment, "name": UIDevice.current.name,
            ])
            problem = reply["problem"] as? String
        } catch {
            problem = error.localizedDescription
        }
    }

    /// The route a notification's content asks for, titled as the alert was.
    nonisolated static func route(for content: UNNotificationContent) -> PushRoute? {
        var route = PushRoute(userInfo: content.userInfo)
        route?.title = content.title
        return route
    }

    /// Goes where a tapped notification leads, then tells the system the tap is
    /// handled — on the main thread. UIKit snapshots the screen from inside
    /// `done` and aborts the app when that happens anywhere else, which is
    /// what the `async` form of the delegate method did on every tap.
    nonisolated func took(_ route: PushRoute?, then done: @escaping () -> Void) {
        Task { @MainActor in
            AppRouter.shared.go(route)
            done()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let route = Self.route(for: response.notification.request.content)
        guard let notice = Self.asksToAcknowledge(action: response.actionIdentifier, route: route) else {
            // A tap opens what the notification is about, wherever that is.
            if let tapped = route?.notice { Task { await Self.opened(tapped, client: Self.currentClient()) } }
            return took(route, then: completionHandler)
        }
        Task {
            // An alarm the Mac could not be told of is opened instead, where
            // its button can be pressed again.
            let told = await Self.acknowledge(notice, client: Self.currentClient())
            took(told ? nil : route, then: completionHandler)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let route = Self.route(for: notification.request.content)
        Task { @MainActor in completionHandler(Self.presentation(of: route, openChat: openChat)) }
    }

    /// The agent whose chat is open, in the project it belongs to.
    struct OpenChat: Equatable {
        let project: String
        let agent: String
    }

    /// How a push that arrives while the app is open is shown: a banner and a
    /// sound, except one about the agent whose chat is on screen — its reply
    /// is already there, so it is not shown at all. An alarm is always
    /// shown: it waits to be acknowledged, wherever the person is looking.
    nonisolated static func presentation(of route: PushRoute?, openChat: OpenChat?) -> UNNotificationPresentationOptions {
        guard let route, let openChat, route.urgency != "alarm", route.kind != "approval",
              route.agent == openChat.agent, name(route.project) == name(openChat.project) else { return [.banner, .sound] }
        return []
    }

    /// A project as its folder's name, which is what both a push and the
    /// phone's own requests call it; a path reads as its last component.
    private nonisolated static func name(_ project: String) -> String {
        project.split(separator: "/").last.map(String.init) ?? project
    }
}

/// Hands the push token UIKit delivers to the app delegate on to `PushRegistration`.
final class PushAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        PushRegistration.shared.listenForTaps()
        WatchLink.shared.start()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in PushRegistration.shared.received(token: deviceToken) }
    }
}
