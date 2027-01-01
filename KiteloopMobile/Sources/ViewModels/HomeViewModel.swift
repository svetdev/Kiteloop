import Foundation
import Observation
import WidgetKit

/// Every open project at once, read in one call: what the Home tab draws.
@Observable @MainActor
final class HomeViewModel {
    var projects: [ProjectOverviewInfo] = []
    var freshness = RefreshState(interval: 10)
    /// Whether the Mac speaks the API this phone calls; matched until `/health` says otherwise.
    var compatibility = APICompatibility.matched
    /// What the widget was last handed.
    @ObservationIgnored private var shared: [HomeSnapshot.Project]?

    /// How many things wait on the person across every project.
    var waiting: Int { projects.reduce(0) { $0 + $1.asking.count } }

    func refresh(_ client: ControlClient) async {
        freshness.begin()
        do {
            let health: Health = try await client.get("/health")
            compatibility = .judge(macVersion: health.apiVersion)
            projects = try await Self.overviews(client)
            freshness.succeed(at: Date())
            share(HomeSnapshot(projects: projects, at: Date()))
        } catch { freshness.fail(error, host: ProjectViewModel.host(of: client.baseURL)) }
    }

    /// Hands the Home Screen widget what was just read, and redraws it when
    /// that is not what it already shows.
    private func share(_ snapshot: HomeSnapshot) {
        snapshot.save()
        guard snapshot.projects != shared else { return }
        shared = snapshot.projects
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The overviews in one read; from a Mac older than that read, one
    /// project at a time in the order it lists them.
    private static func overviews(_ client: ControlClient) async throws -> [ProjectOverviewInfo] {
        do {
            return (try await client.get("/v1/overviews", as: OverviewsReply.self).projects) ?? []
        } catch ControlClient.ClientError.http(404, _) {
            let names = ((try await client.get("/v1/projects", as: ProjectsReply.self).projects) ?? []).map(\.name)
            var found: [ProjectOverviewInfo] = []
            for name in names {
                found.append(try await client.get(client.query("/v1/overview", [("project", name)])))
            }
            return found
        }
    }
}

/// Which projects' agents are folded away on Home, kept as one stored line
/// per project so the choice outlasts the app. Nothing folds or unfolds on
/// its own: only the chevron changes it.
enum HomeFolds {
    static let key = "home.foldedProjects"

    static func isFolded(_ project: String, in stored: String) -> Bool {
        stored.split(separator: "\n").contains { $0 == project }
    }

    /// The stored value with `project` folded if it was open, open if folded.
    static func toggling(_ project: String, in stored: String) -> String {
        var names = stored.split(separator: "\n").map(String.init)
        if let at = names.firstIndex(of: project) { names.remove(at: at) } else { names.append(project) }
        return names.joined(separator: "\n")
    }
}
