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

    /// Last in the type, as in `RoutinesViewModel`.
    private func listed(_ client: ControlClient) async throws -> NoticesReply {
        try await client.get("/v1/notices", as: NoticesReply.self)
    }
}
