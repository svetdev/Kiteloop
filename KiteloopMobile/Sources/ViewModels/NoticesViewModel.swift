import Foundation
import Observation

/// What the Mac told the person, newest first, and the one move a phone
/// makes on it: saying an alarm has been seen.
@Observable @MainActor
final class NoticesViewModel {
    var notices: [NoticeInfo] = []
    /// How many alarms nobody has acknowledged: the tab's badge.
    var waiting = 0
    var freshness = RefreshState(interval: 15)
    var error: String?
    /// The notice an acknowledgement is in flight for.
    var acting: String?

    func refresh(_ client: ControlClient) async {
        freshness.begin()
        do {
            let reply = try await listed(client)
            notices = reply.notices ?? []
            waiting = reply.waiting ?? 0
            freshness.succeed(at: Date())
        } catch { freshness.fail(error, host: ProjectViewModel.host(of: client.baseURL)) }
    }

    func notice(_ id: String) -> NoticeInfo? { notices.first { $0.id == id } }

    /// Says an alarm has been seen, which stops its reminders.
    func acknowledge(_ client: ControlClient, _ id: String) async {
        acting = id
        defer { acting = nil }
        do {
            _ = try await client.post("/v1/notices/\(id)/acknowledge", [:])
            error = nil
        } catch { self.error = NowViewModel.refusalText(error) }
        await refresh(client)
    }

    /// Tells the Mac a notice has been opened, the first time it is, and
    /// shows it as read at once. One the list does not have yet is told of
    /// too: a notification is often tapped before the list has it.
    func markOpened(_ client: ControlClient, _ id: String) async {
        guard notice(id)?.isUnread != false else { return }
        if let index = notices.firstIndex(where: { $0.id == id }) {
            notices[index].openedAt = ISO8601DateFormatter().string(from: Date())
        }
        await PushRegistration.opened(id, client: client)
    }

    /// Last in the type, as in `RoutinesViewModel`.
    private func listed(_ client: ControlClient) async throws -> NoticesReply {
        try await client.get("/v1/notices", as: NoticesReply.self)
    }
}
