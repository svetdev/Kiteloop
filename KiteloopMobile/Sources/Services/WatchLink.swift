import Foundation
import WatchConnectivity

/// The phone's end of the watch app: it hands the watch the Mac's address,
/// the project in front and its agents, and sends on to the Mac what the
/// watch relays — a message dictated on the wrist reaches an agent even when
/// the watch has no route to the Mac itself.
final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()

    /// The Mac to deliver a relayed message to.
    var client: () -> ControlClient? = { PushRegistration.currentClient() }
    private var handedOver: WatchContext?

    /// Starts listening for the watch. Called while the app launches, so a
    /// message that wakes the app in the background finds someone to take it.
    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Hands the watch what it needs, when it differs from what it has.
    func update(_ context: WatchContext) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              context != handedOver else { return }
        do {
            try WCSession.default.updateApplicationContext(context.dictionary)
            handedOver = context
        } catch {
            handedOver = nil
        }
    }

    /// Sends a relayed message to the Mac and answers how it went.
    static func deliver(_ payload: [String: Any], client: ControlClient?) async -> [String: Any] {
        guard let message = WatchMessage(payload) else { return WatchReply.failed("The watch sent nothing to deliver.") }
        guard let client else { return WatchReply.failed("The iPhone is not paired with a Mac.") }
        do {
            _ = try await client.post(WatchMessage.path, message.body)
            return WatchReply.sent
        } catch {
            return WatchReply.failed(error.localizedDescription)
        }
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        let client = client()
        Task { replyHandler(await Self.deliver(message, client: client)) }
    }

    /// A message the watch queued while the phone was out of reach.
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let client = client()
        Task { _ = await Self.deliver(userInfo, client: client) }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
