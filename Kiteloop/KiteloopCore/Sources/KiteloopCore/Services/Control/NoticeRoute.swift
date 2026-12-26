import Foundation
import KiteloopRoutines

/// The `/v1/notify` and `/v1/notices…` endpoints: telling the person
/// something without an agent's turn, what they were told, and their word
/// that they have seen an alarm.
package enum NoticeRoute: Equatable, Sendable {
    case notify
    case listNotices
    case acknowledgeNotice(id: String)
    case openNotice(id: String)

    /// Reading is `read`; raising a notice and acknowledging one is `operate`.
    package var scope: ControlScope {
        self == .listNotices ? .read : .operate
    }

    /// An alarm waits for the person: an agent that could acknowledge one
    /// would be silencing it for them. Whether they opened a notice is
    /// theirs to say too: an agent that could would mark unread things read.
    package var answersForThePerson: Bool {
        switch self {
        case .acknowledgeNotice, .openNotice: return true
        case .notify, .listNotices: return false
        }
    }
}

/// What each `NoticeRoute` accepts and returns.
extension ControlAPISpec {
    static func noticeDetail(for route: NoticeRoute) -> Detail {
        switch route {
        case .notify: return notifyDetail()
        case .listNotices: return listNoticesDetail()
        case .acknowledgeNotice: return acknowledgeNoticeDetail()
        case .openNotice: return openNoticeDetail()
        }
    }

    static var noticeUrgency: [String: Any] {
        described(enumOf(Notice.Urgency.allCases.map(\.rawValue)), """
            normal is an ordinary notification, which a Focus holds back. time-sensitive is shown \
            through a Focus. alarm is time-sensitive, waits to be acknowledged, and with remind is \
            sent again while it waits.
            """)
    }

    static var noticeRemind: [String: Any] {
        described(object([
            "every": described(integer, "Minutes between reminders. 1 or more."),
            "times": described(integer, "How many reminders follow the first push. 1 or more.")
        ], required: ["every", "times"]), "How an alarm nobody acknowledged is sent again. Goes with urgency alarm.")
    }

    private static var noticeSchema: [String: Any] {
        object([
            "id": string, "at": ["type": "string", "format": "date-time"],
            "title": string, "text": string,
            "source": described(string, "Who raised it: routine, or the name the caller of /v1/notify gave."),
            "project": nullable(string), "agent": nullable(string),
            "routine": nullable(string), "run": nullable(string), "url": nullable(string),
            "urgency": noticeUrgency, "remind": nullable(noticeRemind),
            "told": described(nullable(string), "What became of the last push: how many phones took it, or why none did."),
            "sent": described(integer, "How many times it has been pushed, the first included."),
            "awaitsAcknowledgement": described(bool, "True for an alarm nobody has acknowledged."),
            "acknowledgedAt": nullable(["type": "string", "format": "date-time"]),
            "openedAt": described(nullable(["type": "string", "format": "date-time"]),
                                  "When the person first opened it on a device; absent for one nobody has opened."),
            "nextReminder": nullable(["type": "string", "format": "date-time"])
        ], required: ["id", "at", "title", "text", "source", "urgency", "sent", "awaitsAcknowledgement"])
    }

    private static func notifyDetail() -> Detail {
        Detail(
            id: "notify",
            summary: "Tell the person something now, with no agent's turn",
            description: """
            Raises a notification on the Mac and a push on every paired phone, and keeps the \
            notice so it can be found later. For a script that already knows what to say — a \
            sensor, a build, a monitor: no model is asked and nothing is spent. An alarm waits \
            to be acknowledged, and with `remind` is pushed again until it is.
            """,
            requestBody: object([
                "title": described(string, "The notification's title."),
                "text": described(string, "What it says. A notification shows the first line; the notice keeps all of it."),
                "source": described(string, "The name of what is calling, shown beside the notice. Defaults to the credential's name."),
                "project": described(string, "A project the notice is about: tapping it on the phone opens that project."),
                "url": described(string, "A link worth opening from the notice."),
                "urgency": noticeUrgency,
                "remind": noticeRemind
            ], required: ["title"]),
            responses: [
                Status(code: 200, description: "Raised; `told` says what became of the push.", schema: noticeSchema),
                errorStatus(400, "No title, an unknown urgency, or reminders on a notice that is no alarm.")
            ])
    }

    private static func listNoticesDetail() -> Detail {
        Detail(
            id: "listNotices",
            summary: "What the person was told, newest first",
            description: """
            Every notice kept — a routine's firing and what `/v1/notify` raised — each with \
            what became of its push and whether an alarm still waits to be acknowledged.
            """,
            query: [QueryParameter(name: "limit", required: false, schema: integer,
                                   description: "How many to return, newest first. Defaults to 50."),
                    QueryParameter(name: "waiting", required: false, schema: bool,
                                   description: "true returns only alarms nobody has acknowledged."),
                    QueryParameter(name: "unread", required: false, schema: bool,
                                   description: "true returns only notices nobody has opened.")],
            responses: [
                Status(code: 200, description: "The notices.", schema: object([
                    "notices": array(of: noticeSchema),
                    "waiting": described(integer, "How many alarms nobody has acknowledged."),
                    "unread": described(integer, "How many notices nobody has opened.")
                ], required: ["notices", "waiting", "unread"]))
            ])
    }

    private static func acknowledgeNoticeDetail() -> Detail {
        Detail(
            id: "acknowledgeNotice",
            summary: "Say an alarm has been seen",
            description: """
            Stops an alarm's reminders and records when it was acknowledged. A human gate: \
            the operator token is refused, since an agent that could acknowledge an alarm \
            would be silencing it for the person.
            """,
            responses: [
                Status(code: 200, description: "Acknowledged, or already was.", schema: noticeSchema),
                errorStatus(404, "No such notice.")
            ])
    }

    private static func openNoticeDetail() -> Detail {
        Detail(
            id: "openNotice",
            summary: "Say a notice has been opened",
            description: """
            Records when the person first opened a notice, so a list can show what is unread. \
            It acknowledges nothing: an alarm keeps waiting. A human gate: the operator token \
            is refused, since an agent that could would mark unread things read.
            """,
            responses: [
                Status(code: 200, description: "Opened, or already was.", schema: noticeSchema),
                errorStatus(404, "No such notice.")
            ])
    }
}
