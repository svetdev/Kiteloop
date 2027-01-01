import Foundation
import Observation

/// One project — the one its page was opened for — read as a person on a
/// phone wants it: what waits on me, my to-dos, who is on duty, and for a
/// project that runs its backlog unattended, the one lever that changes that.
/// Everything refreshes together every few seconds while the screen is up.
@Observable @MainActor
final class ProjectViewModel {
    var projects: [Project] = []
    /// The project the page shows. It does not move to another when the Mac
    /// closes this one: the page says so instead.
    let selected: String
    /// The project as the Mac's Overview page has it; nil from a Mac older
    /// than that read.
    var overview: ProjectOverviewInfo?
    var autopilot: AutopilotReply?
    var agents: [AgentInfo] = []
    /// Whether the last refresh worked, how old it is, and what failed if not.
    var freshness = RefreshState(interval: 10)
    /// A lever or a drag that failed — separate from the refresh, which is
    /// about reading; this is about a move that did not take.
    var error: String?
    var acting = false
    /// Whether the Mac speaks the API this phone calls; matched until `/health` says otherwise.
    var compatibility = APICompatibility.matched

    init(project: String) { selected = project }

    var project: Project? { projects.first { $0.name == selected } }
    /// Whether the Mac still has the project open, once it has answered.
    var isOpen: Bool { freshness.lastSuccess == nil || project != nil }
    /// Where the phone keeps "Show autopilot controls", Settings' switch.
    static let autopilotControlsKey = "showsAutopilotControls"

    /// Whether the page shows the autopilot's card and the queue: only for a
    /// project that runs its backlog unattended, or one mid-merge — or when
    /// the person asked for the controls in Settings. Items in the backlog
    /// do not bring them up on their own.
    func usesAutopilot(controlsShown: Bool) -> Bool {
        Self.usesAutopilot(tone: state.tone, atMergeGate: project?.gate?.item != nil, controlsShown: controlsShown)
    }

    nonisolated static func usesAutopilot(tone: ProjectState.Tone, atMergeGate: Bool, controlsShown: Bool) -> Bool {
        controlsShown || tone != .off || atMergeGate
    }
    var state: ProjectState { ProjectState(autopilot: autopilot, project: project) }

    func refresh(_ client: ControlClient) async {
        freshness.begin()
        do {
            let health: Health = try await client.get("/health")
            compatibility = .judge(macVersion: health.apiVersion)
            projects = (try await client.get("/v1/projects", as: ProjectsReply.self).projects) ?? []
            if project != nil {
                autopilot = try await client.get(client.query("/v1/autopilot", [("project", selected)]))
                agents = (try await client.get(client.query("/v1/agents", [("project", selected)]), as: AgentsReply.self).agents) ?? []
                // One read that fails leaves the page as it was, not empty.
                let read: ProjectOverviewInfo? = try? await client.get(client.query("/v1/overview", [("project", selected)]))
                if let read {
                    overview = read
                    HomeSnapshot.note(read)
                }
            }
            freshness.succeed(at: Date())
        } catch { freshness.fail(error, host: Self.host(of: client.baseURL)) }
    }

    /// The host a problem names — the address without its scheme.
    static func host(of baseURL: String) -> String {
        baseURL.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }

    /// Adds one of the person's own to-dos to the project's list.
    func addTodo(_ client: ControlClient, title: String) async -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        return await change(client) { _ = try await client.post("/v1/todos", ["project": self.selected, "title": title]) }
    }

    /// Marks a to-do done.
    func finish(_ client: ControlClient, todo: TodoInfo) async {
        _ = await change(client) { _ = try await client.post("/v1/todos/\(todo.id)/done", ["project": self.selected]) }
    }

    private func change(_ client: ControlClient, _ move: () async throws -> Void) async -> Bool {
        do {
            try await move()
            error = nil
            await refresh(client)
            return true
        } catch {
            self.error = NowViewModel.refusalText(error)
            return false
        }
    }

    /// The one lever: pause after the item in flight, or resume. Which one is
    /// the state's to say (`ProjectState.action`), never both at once.
    func toggle(_ client: ControlClient) async {
        guard let action = state.action else { return }
        acting = true
        defer { acting = false }
        do {
            _ = try await client.post(action.resumes ? "/v1/autopilot/resume" : "/v1/autopilot/pause", ["project": selected])
            await refresh(client)
        } catch { self.error = error.localizedDescription }
    }
}

/// What the status card says and the one thing it offers, from the autopilot's
/// answer. Pure, so the phone's tests can pin every row of the table.
struct ProjectState: Equatable {
    struct Action: Equatable {
        let title: String
        let resumes: Bool
    }
    /// The colour family of the state — the view maps it to a tint.
    enum Tone: Equatable { case running, paused, recovering, idle, off }

    let label: String
    let detail: String?
    let running: Bool
    let action: Action?
    let tone: Tone

    init(autopilot: AutopilotReply?, project: Project?) {
        let run = autopilot?.run
        let held = run?.state == "held" || project?.paused == true
        let enabled = autopilot?.autonomousWorkEnabled ?? false
        switch run?.state {
        case "running":
            label = "Running"
            detail = [run?.itemTitle ?? run?.item ?? "", run?.step.map { "— \($0)" } ?? ""]
                .filter { !$0.isEmpty }.joined(separator: " ")
            running = true
            action = Action(title: "Pause after this item", resumes: false)
            tone = .running
        case "held":
            label = "Paused"
            detail = run?.detail ?? "Nothing starts until resumed."
            running = false
            action = Action(title: "Resume", resumes: true)
            tone = .paused
        case "inconsistent":
            label = "Recovering"
            detail = run?.detail
            running = false
            action = Action(title: "Resume", resumes: true)
            tone = .recovering
        default:
            if held {
                label = "Paused"; detail = "Nothing starts until resumed."; running = false
                action = Action(title: "Resume", resumes: true); tone = .paused
            } else if enabled {
                label = "Idle"; detail = "Picks up the next ready item on its own."; running = false
                action = Action(title: "Pause", resumes: false); tone = .idle
            } else {
                label = "Off"; detail = "Autonomous work is off for this project."; running = false
                action = nil; tone = .off
            }
        }
    }
}
