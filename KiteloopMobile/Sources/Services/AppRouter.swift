import Observation
import SwiftUI

/// A page of the app, as a whole address: what a tapped notification, a row
/// on Waiting or an agent on Home asks to see. Going to one puts exactly that
/// page up — Home, its project, the page — whatever was showing before.
enum Destination: Equatable {
    case project(String)
    case chat(project: String, agent: String)
    /// An item's review at its gate.
    case gate(project: String, item: String)
    /// One run of a routine: what it said, over its project's page.
    case run(PushRoute)
    /// A notice in the inbox.
    case notice(String)

    /// Where a route leads; nil for one that names no project and no notice.
    init?(_ route: PushRoute) {
        if route.opensNotice, let notice = route.notice { self = .notice(notice); return }
        guard !route.project.isEmpty else { return nil }
        if route.opensRun { self = .run(route) } else if route.opensChat, let agent = route.agent {
            self = .chat(project: route.project, agent: agent)
        } else if route.opensGate, let item = route.item {
            self = .gate(project: route.project, item: item)
        } else {
            self = .project(route.project)
        }
    }

    var project: String? {
        switch self {
        case .project(let project), .chat(let project, _), .gate(let project, _): project
        case .run(let route): route.project
        case .notice: nil
        }
    }
}

/// The chat's place on Home's stack, over its project's page.
struct ChatRoute: Hashable {
    let project: String
    let agent: String
}

/// The one place that says which page is up. Every tap that leads somewhere
/// — a notification, a row on Waiting, an agent on Home or on its project's
/// page — asks here, and the screens draw what this holds: the tab, Home's
/// stack, and what is open over the project's page.
///
/// * **A tap replaces.** The stack is rebuilt as Home, the project, the
///   page: a chat never lands on a chat, and Back leads to the project.
/// * **Sheets close first.** Every sheet watches `generation` and closes
///   when it moves.
/// * **A form with changes asks.** While one says it has changes, the
///   destination is held, and the form asks whether to drop them.
/// * **The same page moves nothing.**
@Observable @MainActor
final class AppRouter {
    static let shared = AppRouter()

    enum Tab: Hashable { case home, waiting, inbox, settings }

    /// What is open over the project's page, other than the chat, which is
    /// on the stack: an item's review, or a routine's run.
    enum Over: Equatable {
        case gate(String)
        case run(PushRoute)
    }

    var tab = Tab.home
    /// Home's stack: the project's page, and a chat or whatever the person
    /// opened from there over it.
    var path = NavigationPath() {
        didSet { trimmed() }
    }
    /// The project whose page is on the stack.
    private(set) var project: String?
    /// The agent whose chat is on the stack, over that page.
    private(set) var chat: String?
    var over: Over?
    /// The notice the inbox has open.
    var notice: String?
    /// Moves each time a destination is gone to: open sheets close on it.
    private(set) var generation = 0
    /// What was typed and not sent in each chat, kept while its page is away.
    @ObservationIgnored var drafts: [ChatRoute: String] = [:]
    /// True while a form holds changes nobody saved.
    var hasUnsavedChanges = false
    /// The destination a tap asked for while a form held changes; the form
    /// asks, and `discardAndGo` or `stay` settles it.
    private(set) var held: Destination?

    /// Goes to `destination`, unless it is the page already showing, or a
    /// form has changes to lose — then the form asks first.
    func go(_ destination: Destination) {
        guard !shows(destination) else { return }
        guard !hasUnsavedChanges else { held = destination; return }
        held = nil
        generation += 1
        switch destination {
        case .notice(let id):
            notice = id
            tab = .inbox
        case .project(let name): land(on: name)
        case .chat(let name, let agent): land(on: name, chat: agent)
        case .gate(let name, let item): land(on: name, over: .gate(item))
        case .run(let route): land(on: route.project, over: .run(route))
        }
    }

    func go(_ route: PushRoute?) {
        guard let route, let destination = Destination(route) else { return }
        go(destination)
    }

    /// The person chose to drop the form's changes: the held tap is followed.
    func discardAndGo() {
        hasUnsavedChanges = false
        if let held { go(held) }
    }

    /// The person chose to keep editing: the held tap is forgotten.
    func stay() { held = nil }

    /// Another Mac: nothing of the last one's stays up.
    func reset() {
        generation += 1
        hasUnsavedChanges = false
        held = nil
        notice = nil
        over = nil
        path = NavigationPath()
        tab = .home
    }

    /// Whether `destination` is exactly what is up, with nothing over it.
    func shows(_ destination: Destination) -> Bool { current == destination }

    /// The page that is up, as an address; nil when it is one no address
    /// names — a tab's own list, or a page the person opened over another.
    var current: Destination? {
        if tab == .inbox { return notice.map(Destination.notice) }
        guard tab == .home, let project else { return nil }
        if let chat { return path.count == 2 ? .chat(project: project, agent: chat) : nil }
        return path.count == 1 ? page(over: project) : nil
    }

    /// The project's page, or what is open over it.
    private func page(over project: String) -> Destination {
        switch over {
        case .gate(let item): .gate(project: project, item: item)
        case .run(let route): .run(route)
        case nil: .project(project)
        }
    }

    private func land(on name: String, chat agent: String? = nil, over page: Over? = nil) {
        notice = nil
        tab = .home
        project = name
        chat = agent
        over = page
        var stack = NavigationPath([ProjectRoute(project: name)])
        if let agent { stack.append(ChatRoute(project: name, agent: agent)) }
        path = stack
    }

    /// The stack got shorter — Back, or a swipe: what is no longer on it is
    /// no longer open.
    private func trimmed() {
        if path.count < 2 { chat = nil }
        if path.isEmpty {
            project = nil
            over = nil
        }
    }

    /// The person opened a project's page from Home's list.
    func opened(project name: String) {
        if project != name { project = name }
    }
}

#if DEBUG
extension AppRouter {
    /// A page to start on, for a look at a landing in the simulator:
    /// `KITELOOP_OPEN=chat|<project>|<agent>`, `gate|<project>|<item>`,
    /// `project|<project>` or `notice|<id>`.
    static func launchDestination(_ text: String?) -> Destination? {
        let parts = (text ?? "").split(separator: "|").map(String.init)
        switch (parts.first, parts.count) {
        case ("chat", 3): return .chat(project: parts[1], agent: parts[2])
        case ("gate", 3): return .gate(project: parts[1], item: parts[2])
        case ("project", 2): return .project(parts[1])
        case ("notice", 2): return .notice(parts[1])
        default: return nil
        }
    }
}
#endif

extension View {
    /// Closes this sheet when the router goes somewhere: nothing is left
    /// floating over the page a tap asked for.
    func closesOnRoute(_ isPresented: Binding<Bool>) -> some View {
        onChange(of: AppRouter.shared.generation) { isPresented.wrappedValue = false }
    }

    /// As `closesOnRoute`, for a sheet that is up while it has an item.
    func closesOnRoute<Item>(_ item: Binding<Item?>) -> some View {
        onChange(of: AppRouter.shared.generation) { item.wrappedValue = nil }
    }
}
