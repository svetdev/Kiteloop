import Foundation
import Observation
import WatchConnectivity
// The phone's tests compile this file too, where the shared types it uses
// live in the phone app's module.
#if canImport(KiteloopMobile)
@testable import KiteloopMobile
#endif

/// What the watch knows and the one thing it does: which agents there are,
/// as the phone last said, and sending one of them a message by whichever
/// route is open (`WatchRoute`).
@Observable @MainActor
final class WatchModel: NSObject, WCSessionDelegate {
    enum Phase: Equatable {
        case idle
        case sending
        case done(String)
        case failed(String)
    }

    private(set) var context = WatchContext()
    var agent = ""
    var draft = ""
    private(set) var phase = Phase.idle

    /// The pieces a test swaps: whether the phone is in reach, and the three ways out.
    var phoneReachable: () -> Bool = { WCSession.default.activationState == .activated && WCSession.default.isReachable }
    var viaPhone: (WatchMessage) async -> String? = { await WatchModel.relay($0) }
    var direct: (WatchMessage, WatchContext) async -> String? = { await WatchModel.post($0, $1) }
    var queue: (WatchMessage) -> Void = { WCSession.default.transferUserInfo($0.dictionary) }

    private static let contextKey = "watchContext"
    private static let tokenAccount = "watchControlToken"

    var selected: WatchContext.Agent? {
        context.agents.first { $0.id == agent } ?? context.agents.first
    }

    func start() {
        adopt(Self.stored())
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Takes up what the phone handed over, and keeps it for the next launch:
    /// the token in the keychain, the rest in defaults.
    func adopt(_ new: WatchContext) {
        context = new
        if !context.agents.contains(where: { $0.id == agent }) { agent = context.agents.first?.id ?? "" }
    }

    private func keep(_ new: WatchContext) {
        var plain = new
        plain.token = ""
        UserDefaults.standard.set(plain.dictionary, forKey: Self.contextKey)
        Keychain.write(Self.tokenAccount, new.token)
    }

    private static func stored() -> WatchContext {
        var context = WatchContext(UserDefaults.standard.dictionary(forKey: contextKey) ?? [:])
        context.token = Keychain.read(tokenAccount) ?? ""
        return context
    }

    /// Sends the draft to the selected agent, by the first route that works.
    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = selected, !text.isEmpty, phase != .sending else { return }
        phase = .sending
        let message = WatchMessage(project: context.project, agent: target.id, text: text)
        var problem: String?
        for route in WatchRoute.order(phoneReachable: phoneReachable(), context: context) {
            problem = await leave(message, by: route)
            guard problem != nil else {
                draft = ""
                phase = .done(route.confirmation(agent: target.name))
                return
            }
        }
        phase = .failed(problem ?? "Not sent.")
    }

    /// One route tried: nil when the message left by it, or why it did not.
    private func leave(_ message: WatchMessage, by route: WatchRoute) async -> String? {
        switch route {
        case .phone: return await viaPhone(message)
        case .direct: return await direct(message, context)
        case .queued:
            queue(message)
            return nil
        }
    }

    nonisolated static func relay(_ message: WatchMessage) async -> String? {
        await withCheckedContinuation { continuation in
            WCSession.default.sendMessage(message.dictionary, replyHandler: { reply in
                continuation.resume(returning: WatchReply.problem(in: reply))
            }, errorHandler: { error in
                continuation.resume(returning: error.localizedDescription)
            })
        }
    }

    nonisolated static func post(_ message: WatchMessage, _ context: WatchContext) async -> String? {
        guard let request = message.request(to: context) else { return "The Mac's address cannot be read." }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return WatchMessage.problem(status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - WCSessionDelegate

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        let received = WatchContext(session.receivedApplicationContext)
        guard received.hasAgents else { return }
        Task { @MainActor in self.take(received) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let received = WatchContext(applicationContext)
        Task { @MainActor in self.take(received) }
    }

    #if os(iOS)
    // Only the phone's delegate has these two; they are here for the phone's
    // tests, which compile this file.
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {}
    #endif

    private func take(_ received: WatchContext) {
        keep(received)
        adopt(received)
    }
}
