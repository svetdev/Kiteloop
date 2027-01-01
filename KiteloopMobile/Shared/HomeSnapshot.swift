import Foundation

/// The Home tab as the Home Screen widget shows it: each project with how
/// many things wait on the person and what its agents are doing. The app
/// writes it each time Home refreshes; the widget only reads it, so it is as
/// fresh as the last time the app was open.
struct HomeSnapshot: Codable, Equatable {
    struct Project: Codable, Equatable, Identifiable {
        var name: String
        var waiting: Int
        var agents: Int
        var working: Int
        /// The routine that falls next across the project's agents.
        var nextName: String?
        var next: Date?

        var id: String { name }
    }

    /// The app group the app and its widget share.
    static let group = "group.ai.kasatkin.kiteloop.mobile"
    private static let key = "home-snapshot"

    var projects: [Project]
    var at: Date

    var waiting: Int { projects.reduce(0) { $0 + $1.waiting } }
    var working: Int { projects.reduce(0) { $0 + $1.working } }

    /// The projects in the order a small space should show them: what waits
    /// first, then where an agent is working, then the Mac's order.
    var ranked: [Project] {
        projects.enumerated().sorted { lhs, rhs in
            let keys = ((lhs.element.waiting > 0 ? 0 : 1, lhs.element.working > 0 ? 0 : 1, lhs.offset),
                        (rhs.element.waiting > 0 ? 0 : 1, rhs.element.working > 0 ? 0 : 1, rhs.offset))
            return keys.0 < keys.1
        }.map(\.element)
    }

    static func load(from defaults: UserDefaults? = UserDefaults(suiteName: group)) -> HomeSnapshot? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(HomeSnapshot.self, from: $0) }
    }

    func save(to defaults: UserDefaults? = UserDefaults(suiteName: group)) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults?.set(data, forKey: Self.key)
    }

    /// Forgets what was read: the Mac it was read from is no longer this phone's.
    static func clear(from defaults: UserDefaults? = UserDefaults(suiteName: group)) {
        defaults?.removeObject(forKey: key)
    }

    /// This reading with `project` in place of the one of its name, as of
    /// `at`; nil when it holds no such project or nothing about it changed.
    func replacing(_ project: Project, at: Date) -> HomeSnapshot? {
        guard let index = projects.firstIndex(where: { $0.name == project.name }), projects[index] != project else {
            return nil
        }
        var next = self
        next.projects[index] = project
        next.at = at
        return next
    }
}
