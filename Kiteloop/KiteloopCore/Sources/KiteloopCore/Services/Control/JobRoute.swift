import Foundation

/// The `/v1/jobs…` endpoints: a project's `flow:job` items — one shell command
/// each, run as a supervised process instead of an agent's turn.
package enum JobRoute: Equatable, Sendable {
    case listJobs
    case startJob
    case cancelJob

    /// Reading is `read`; starting and stopping a job is `operate`, as
    /// starting and cancelling a run is.
    package var scope: ControlScope {
        self == .listJobs ? .read : .operate
    }

    /// Starting a job by hand is the approval a project below `land` waits
    /// for: an agent that could start one would be approving its own
    /// unattended shell command.
    package var answersForThePerson: Bool { self == .startJob }
}

/// What each `JobRoute` accepts and returns.
extension ControlAPISpec {
    static func jobDetail(for route: JobRoute) -> Detail {
        switch route {
        case .listJobs: return listJobsDetail()
        case .startJob: return startJobDetail()
        case .cancelJob: return cancelJobDetail()
        }
    }

    private static var jobSchema: [String: Any] {
        object([
            "item": string, "title": string,
            "phase": enumOf(["waiting", "running", "verifying", "succeeded", "failed", "timed-out", "cancelled", "lost"]),
            "slot": described(enumOf(["long", "short"]), """
                The slot the job runs in, or would: short when its timeout: is at or under the \
                project's shortJobMaxMinutes, long otherwise. A running job keeps the slot it started in.
                """),
            "command": nullable(string), "pid": nullable(integer),
            "startedAt": nullable(["type": "string", "format": "date-time"]),
            "endedAt": nullable(["type": "string", "format": "date-time"]),
            "elapsedSeconds": nullable(integer), "exitCode": nullable(integer), "reason": nullable(string),
            "logTail": array(of: string),
            "waitingFor": described(nullable(string),
                                    "Why a ready job has not started: approval, another job, its needs, the disk.")
        ], required: ["item", "title", "phase", "slot", "logTail"])
    }

    /// The `jobs` field beside `run` in `GET /v1/projects` and
    /// `GET /v1/autopilot`: what a project is running that is not an agent's run.
    static var runningJobsSchema: [String: Any] {
        described(array(of: object([
            "item": string, "title": string,
            "phase": enumOf(["running", "verifying"]),
            "slot": enumOf(["long", "short"]),
            "command": string, "startedAt": ["type": "string", "format": "date-time"],
            "elapsedSeconds": integer
        ], required: ["item", "title", "phase", "slot", "command", "startedAt", "elapsedSeconds"])), """
            The project's flow:job items running or verifying now, oldest first — at most one long \
            and one short. Empty when none is. A job is not an agent's run, so run says nothing of \
            it; this is what does. GET /v1/jobs has each one's log tail.
            """)
    }

    private static func jobBody() -> [String: Any] {
        object(["project": described(string, "Project identifier."), "item": described(string, "The job item's id.")],
               required: ["project", "item"])
    }

    private static func listJobsDetail() -> Detail {
        Detail(
            id: "listJobs",
            summary: "List a project's job items and how each stands",
            description: """
            Every `flow:job` item: the ones running — at most one long and one short — with \
            their elapsed time and log tail; \
            the ready ones waiting to start and what they wait for; and how the last run \
            of each ended.
            """,
            query: [projectQuery(required: true),
                    QueryParameter(name: "lines", required: false, schema: integer,
                                   description: "How many log lines to return per job, 0…200. Defaults to 20.")],
            responses: [
                Status(code: 200, description: "The project's jobs.", schema: object([
                    "project": string,
                    "running": described(array(of: string), "The items whose jobs run or verify now, oldest first."),
                    "shortJobMaxMinutes": described(integer, "The project's short-job limit; 0 is one job at a time."),
                    "jobs": array(of: jobSchema)
                ], required: ["project", "running", "shortJobMaxMinutes", "jobs"])),
                errorStatus(400, "Missing ?project=, or lines outside 0…200."),
                errorStatus(409, "Project not open in Kiteloop.")
            ])
    }

    private static func startJobDetail() -> Detail {
        Detail(
            id: "startJob",
            summary: "Start a ready job item now",
            description: """
            The approval a project below `land` autonomy waits for. The command is read from \
            the detail file as committed on the branch the project root has checked out, and \
            the item moves to active.
            """,
            requestBody: jobBody(),
            responses: [
                Status(code: 202, description: "Started.", schema: jobSchema),
                errorStatus(400, "A missing field."),
                errorStatus(404, "No such item."),
                errorStatus(409, """
                    Project not open, not a ready job item, its slot held by another job, its needs unmet, \
                    the detail not committed, or too little disk.
                    """)
            ])
    }

    private static func cancelJobDetail() -> Detail {
        Detail(
            id: "cancelJob",
            summary: "Stop a running job",
            description: """
            SIGTERM to the job's process group, SIGKILL to whatever is left ten seconds later. \
            The item is blocked, saying who stopped it.
            """,
            requestBody: jobBody(),
            responses: [
                Status(code: 200, description: "Stopped.", schema: jobSchema),
                errorStatus(400, "A missing field."),
                errorStatus(409, "Project not open, or that item has no running job.")
            ])
    }
}
