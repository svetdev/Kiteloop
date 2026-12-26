import Foundation
import KiteloopCore

/// Notices in the control API: `POST /v1/notify` tells the person something
/// with no agent's turn, `GET /v1/notices` is what they were told, and
/// `POST /v1/notices/{id}/acknowledge` is their word that they saw an alarm.
@MainActor
struct NoticeEndpoints {
    let center: NoticeCenter
    /// The name of the credential that called, for a notice that names no source.
    let caller: String

    /// How many notices a listing returns when it does not say.
    static let defaultLimit = 50

    func answer(_ route: NoticeRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .notify: return await notify(KiteloopControlServer.jsonBody(req.body))
        case .listNotices: return list(req.query)
        case .acknowledgeNotice(let id):
            guard let notice = center.acknowledge(id) else { return .error("No notice \(id)", status: 404) }
            return .json(notice.json)
        case .openNotice(let id):
            guard let notice = center.open(id) else { return .error("No notice \(id)", status: 404) }
            return .json(notice.json)
        }
    }

    private func notify(_ fields: [String: Any]) async -> HTTPServer.Response {
        switch Self.notice(from: fields, caller: caller, at: center.now()) {
        case .failure(let refusal): return .error(refusal.reason, status: 400)
        case .success(let notice): return .json(await center.raise(notice).json)
        }
    }

    /// The notice a request body describes, or what is wrong with it.
    static func notice(from fields: [String: Any], caller: String, at date: Date) -> Result<Notice, Routine.Refusal> {
        let level = fields["urgency"] as? String
        guard let urgency = level.map(Notice.Urgency.init(rawValue:)) ?? .normal else {
            let levels = Notice.Urgency.allCases.map(\.rawValue).joined(separator: ", ")
            return .failure(Routine.Refusal(problems: ["\"urgency\" is one of \(levels)"]))
        }
        let notice = Notice(at: date, title: fields["title"] as? String ?? "", text: fields["text"] as? String ?? "",
                            source: text(fields["source"]) ?? caller, project: text(fields["project"]),
                            url: text(fields["url"]), urgency: urgency, remind: Notice.Remind.parse(fields["remind"]))
        return notice.problems.isEmpty ? .success(notice) : .failure(Routine.Refusal(problems: notice.problems))
    }

    private static func text(_ value: Any?) -> String? {
        (value as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    private func list(_ query: [String: String]) -> HTTPServer.Response {
        let limit = query["limit"].flatMap(Int.init).map { max(1, $0) } ?? Self.defaultLimit
        let notices = center.recent(limit: limit, waitingOnly: query["waiting"] == "true",
                                    unreadOnly: query["unread"] == "true")
        return .json(["notices": notices.map(\.json), "waiting": center.waitingCount, "unread": center.unreadCount])
    }
}
