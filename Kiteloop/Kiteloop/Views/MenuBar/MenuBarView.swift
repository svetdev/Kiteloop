import KiteloopCore
import SwiftUI

/// Bridges the active project's orchestrator (owned by MainWindow) to scenes
/// outside the main window, like the menu bar extra.
@MainActor
@Observable
final class ActiveOrchestratorTracker {
    var orchestrator: Orchestrator?

    /// What every open project has a run in flight on — one entry per project
    /// that is running, across *all* of them rather than the active one alone,
    /// for the same reason `waiting` below is cross-project. Refreshed on the
    /// same cadence the project tabs' spinners are — see
    /// `MainWindow.refreshRunningProjects()`.
    var inFlightItems: [InFlightItem] = [] { didSet { syncSpin() } }

    /// Whether an agent in any open project is mid-turn — a person's chat as
    /// much as a run. Set from `MainWindow.checkForUnreadCompletions()`.
    var agentsWorking = false { didSet { syncSpin() } }

    /// Which of `MenuBarSpin.frameCount` turns the menu bar icon is drawn at.
    /// Advances only while something is working; zero, still, otherwise.
    private(set) var spinFrame = 0
    private var spinTask: Task<Void, Never>?

    /// Anything working, in any open project.
    var isBusy: Bool { MenuBarAttention.isBusy(inFlight: inFlightItems.count, agentsWorking: agentsWorking) }

    /// Starts the icon turning when work begins and stops it — back at rest —
    /// when the last of it ends. No timer runs while nothing is working, and
    /// none at all with Reduce Motion on.
    private func syncSpin() {
        let spins = isBusy && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard spins != (spinTask != nil) else { return }
        guard spins else {
            spinTask?.cancel()
            spinTask = nil
            spinFrame = 0
            return
        }
        spinTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: MenuBarSpin.frameInterval)
                guard let self, !Task.isCancelled else { return }
                spinFrame = MenuBarSpin.next(spinFrame)
            }
        }
    }

    /// What only a person can clear, across *every* open project — not the
    /// active one alone, unlike everything else in this scene. The menu bar is
    /// the one Kiteloop surface still on screen with the window behind
    /// everything else, so a run parked at the approval gate in a project you
    /// are not looking at has to be visible here or not at all. Set from
    /// `MainWindow.refreshWaitingNotices()`, which rides the same tick.
    var waiting: WaitingOnYou = WaitingOnYou(rows: [])

    /// The last open-item request made from a scene that cannot route one
    /// itself. `MainWindow` installs the app-level action into its own
    /// environment, but the menu bar extra is a *separate scene* and that
    /// environment doesn't reach it — so the mention posts here and the window
    /// drains it. One seam, not a second implementation of the navigation.
    var openItemRequest: OpenItemRequest?

    /// The last waiting row clicked in the menu bar, for the same reason as
    /// `openItemRequest`: the popover cannot reach the window's navigation, so
    /// it posts here and `MainWindow` drains it through its own `openGate`.
    var openGateRequest: OpenGateRequest?

    struct InFlightItem: Equatable, Sendable {
        let id: String
        let title: String
        let projectPath: String

        /// Title when it has one, id when it doesn't.
        var headline: String { title.isEmpty ? id : title }

        /// The project's folder name — `KiteloopProject` carries no name of its
        /// own, so this is what every other surface calls it too.
        var projectName: String { URL(fileURLWithPath: projectPath).lastPathComponent }
    }

    /// A request, with a sequence number so that asking for the same item twice
    /// is two requests rather than one no-op — `onChange` needs the value to
    /// actually change.
    struct OpenItemRequest: Equatable, Sendable {
        let sequence: Int
        let itemID: String
        let project: ItemLinkProject
    }

    /// A gate to open, sequenced like `OpenItemRequest` so that clicking the
    /// same row twice is two requests rather than one no-op.
    struct OpenGateRequest: Equatable, Sendable {
        let sequence: Int
        let row: WaitingOnYou.Row
    }

    private var sequence = 0

    func requestOpenItem(_ itemID: String, in project: ItemLinkProject) {
        sequence += 1
        openItemRequest = OpenItemRequest(sequence: sequence, itemID: itemID, project: project)
    }

    func requestOpenGate(_ row: WaitingOnYou.Row) {
        sequence += 1
        openGateRequest = OpenGateRequest(sequence: sequence, row: row)
    }

    /// The pending open-item request, cleared as it is handed over — a request
    /// posted with no window open waits here until one takes it, and is taken
    /// once.
    func takeOpenItemRequest() -> OpenItemRequest? {
        defer { openItemRequest = nil }
        return openItemRequest
    }

    /// The pending gate request, taken the same way as `takeOpenItemRequest`.
    func takeOpenGateRequest() -> OpenGateRequest? {
        defer { openGateRequest = nil }
        return openGateRequest
    }
}

/// What the menu bar says, and shows, about work that has stopped and been
/// handed back to a person.
///
/// Both decisions are a count reduced to a word: the headline the popover draws
/// above the in-flight row, and the SF Symbol the menu bar extra's label wears
/// so the bar itself reads differently without being clicked. Kept apart from
/// the view — and from `WaitingOnYou`, which counts the kinds and is shared with
/// the sidebar footer — for the same reason `ProjectTabIndicator` is: the rule
/// is the part worth asserting on.
enum MenuBarAttention {

    /// The headline above the summary: how many things are waiting, in words.
    /// Nil when nothing is, which is what draws no section at all — a menu bar
    /// that says "0 waiting on you" is asking to be read every time it is right
    /// about nothing.
    static func headline(waiting count: Int) -> String? {
        guard count > 0 else { return nil }
        return "\(count) \(count == 1 ? "thing" : "things") waiting on you"
    }

    /// How many waiting rows the popover lists before it stops and says how
    /// many more there are — the popover is 200pt wide and sits above the
    /// in-flight rows, so a long queue would push everything else off it.
    static let visibleWaitingLimit = 5

    /// The waiting rows the popover draws, in `WaitingOnYou`'s own order, and
    /// how many it leaves out for the "+N more" line — zero when all fit.
    static func visibleWaitingRows(
        _ rows: [WaitingOnYou.Row]
    ) -> (rows: [WaitingOnYou.Row], overflow: Int) {
        let visible = Array(rows.prefix(visibleWaitingLimit))
        return (visible, rows.count - visible.count)
    }

    /// One row for each open project with a run in flight, in the order the
    /// projects were read.
    ///
    /// Empty in, empty out — that is what draws no in-flight section at all,
    /// no divider and no empty row. A row names its project only when more than
    /// one project is running: with a single run in flight the popover's one row
    /// is unambiguous, and naming the folder there is noise.
    static func runningRows(_ items: [ActiveOrchestratorTracker.InFlightItem]) -> [RunningRow] {
        let namesProject = items.count > 1
        return items.map {
            RunningRow(item: $0, projectName: namesProject ? $0.projectName : nil)
        }
    }

    /// An in-flight row as the popover draws it: the item, and the project's
    /// name when the row has to say which project it is about.
    struct RunningRow: Identifiable, Equatable, Sendable {
        let item: ActiveOrchestratorTracker.InFlightItem
        let projectName: String?

        /// A project runs at most one item at a time, so its path identifies
        /// the row — and survives the item changing under it.
        var id: String { item.projectPath }
    }

    /// Whether the menu bar icon turns: a run or job in flight in any open
    /// project, or an agent mid-turn. Still when nothing is working.
    static func isBusy(inFlight: Int, agentsWorking: Bool) -> Bool {
        inFlight > 0 || agentsWorking
    }

    /// The word an agent row wears for its state — plain English, not the enum
    /// case, so an agent blocked on a question reads "waiting on you" rather
    /// than "waitingForHuman". No default case: a new state is a compile error
    /// here, not a raw string in the menu bar.
    static func stateLabel(_ state: Agent.AgentState) -> String {
        switch state {
        case .idle: return "idle"
        case .working: return "working"
        case .waitingForHuman: return "waiting on you"
        case .crashed: return "stopped"
        }
    }
}

/// The menu bar icon's turn: a full clockwise turn in `frameCount` steps,
/// one every `frameInterval` — 1.2 seconds a turn.
enum MenuBarSpin {
    static let frameCount = 12
    static let frameInterval: Duration = .milliseconds(100)

    /// The frame after `frame`, wrapping to 0 after the last.
    static func next(_ frame: Int) -> Int { (frame + 1) % frameCount }

    /// The angle `frame` is drawn at, in radians — negative, so it turns
    /// clockwise in AppKit's upward-y coordinates.
    static func angle(_ frame: Int) -> CGFloat {
        -2 * .pi * CGFloat(frame % frameCount) / CGFloat(frameCount)
    }
}

/// The menu bar extra's image: a kite, which loops — a kiteloop — while
/// anything is working and hangs still when nothing is. Filled while
/// something waits on you, an outline otherwise.
///
/// A menu bar label does not run SwiftUI animations, so each turn of
/// `MenuBarSpin` is its own image, drawn once and kept. Template images, so
/// the bar tints them for light, dark and a highlighted item.
@MainActor
enum MenuBarIcon {
    private static var frames: [Bool: [NSImage]] = [:]

    /// The icon at `frame` of its loop.
    static func image(filled: Bool, frame: Int) -> Image {
        Image(nsImage: nsImage(filled: filled, frame: frame))
    }

    static func nsImage(filled: Bool, frame: Int) -> NSImage {
        let drawn = frames[filled] ?? (0..<MenuBarSpin.frameCount).map { kite(filled: filled, turn: $0) }
        frames[filled] = drawn
        return drawn[frame % drawn.count]
    }

    /// The canvas, in points — square, and wide enough that the kite turning
    /// about its middle never clips or shifts the bar.
    static let side: CGFloat = 18

    /// A diamond kite with its two spars, turned `turn` steps of its loop.
    private static func kite(filled: Bool, turn: Int) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let loop = NSAffineTransform()
            loop.translateX(by: rect.midX, yBy: rect.midY)
            loop.rotate(byRadians: MenuBarSpin.angle(turn))
            loop.concat()
            // Points about the middle: a short top, a long bottom.
            let top = NSPoint(x: 0, y: 7), bottom = NSPoint(x: 0, y: -8)
            let left = NSPoint(x: -5.5, y: 2), right = NSPoint(x: 5.5, y: 2)
            let sail = NSBezierPath()
            sail.move(to: top); sail.line(to: right); sail.line(to: bottom); sail.line(to: left); sail.close()
            sail.lineJoinStyle = .round
            sail.lineWidth = 1.5
            let spars = NSBezierPath()
            spars.move(to: top); spars.line(to: bottom)
            spars.move(to: left); spars.line(to: right)
            spars.lineWidth = 1.1
            NSColor.black.set()
            sail.stroke()
            if filled {
                sail.fill()
                // The spars cut out of the fill, so a filled kite is still a kite.
                NSGraphicsContext.current?.compositingOperation = .destinationOut
            }
            spars.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Kiteloop"
        return image
    }
}

struct MenuBarView: View {
    let tracker: ActiveOrchestratorTracker

    @Environment(\.openWindow) private var openWindow

    private var orchestrator: Orchestrator? { tracker.orchestrator }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                MenuBarIcon.image(filled: false, frame: 0)
                Text("Kiteloop")
                    .font(.headline)
            }
            .padding(.bottom, 4)

            Divider()

            if let orchestrator, !orchestrator.agents.isEmpty {
                ForEach(orchestrator.agents) { agent in
                    HStack {
                        Circle()
                            .fill(colorForState(agent.state))
                            .frame(width: 8, height: 8)
                        Text(agent.name)
                        Spacer()
                        Text(MenuBarAttention.stateLabel(agent.state))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("No active agents")
                    .foregroundStyle(.secondary)
            }

            waitingSection

            inFlightSection

            Divider()

            Button("Open Kiteloop") {
                showMainWindow()
            }

            Button("Quit Kiteloop") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding(12)
        .frame(width: 200)
        // This scene sits outside the window, so the window's action doesn't
        // reach it. The request is posted to the tracker instead and the window
        // routes it — see `ActiveOrchestratorTracker.openItemRequest`.
        .environment(\.openItem, OpenItemAction { itemID, project in
            tracker.requestOpenItem(itemID, in: project)
            showMainWindow()
        })
    }

    /// Brings the main window forward, opening one when every window is
    /// closed — without it a posted request has no window to drain it. A
    /// `WindowGroup` opened by id makes a new window each time, so one already
    /// on screen (or in the Dock) is raised instead.
    private func showMainWindow() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        let existing = NSApplication.shared.windows.first { window in
            (window.identifier?.rawValue.hasPrefix(MainWindow.windowID) ?? false)
                && (window.isVisible || window.isMiniaturized)
        }
        guard let existing else {
            openWindow(id: MainWindow.windowID)
            return
        }
        existing.deminiaturize(nil)
        existing.makeKeyAndOrderFront(nil)
    }

    /// What the fleet is actually working on. The menu bar said which agents
    /// were busy and never what they were busy *with*, so the one surface
    /// visible with every window closed couldn't name the item — let alone open
    /// it. One row per running project, not the active project's run alone: a
    /// run in a project you are not looking at was invisible here.
    @ViewBuilder
    private var inFlightSection: some View {
        let rows = MenuBarAttention.runningRows(tracker.inFlightItems)
        if !rows.isEmpty {
            Divider()
            ForEach(rows) { row in
                ItemLink(row.item.id, in: .path(row.item.projectPath)) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.circle")
                            .font(.caption)
                            .foregroundStyle(.blue)
                        Text(row.item.headline)
                            .font(.caption)
                            .lineLimit(1)
                        if let name = row.projectName {
                            Text(name)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    /// What has stopped and is waiting on you, across every open project — a
    /// count, `WaitingOnYou.summary` beneath it, and then the gates themselves,
    /// each a row that opens where it is cleared. Nothing at all when nothing
    /// is waiting.
    @ViewBuilder
    private var waitingSection: some View {
        if let headline = MenuBarAttention.headline(waiting: tracker.waiting.rows.count) {
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(headline)
                        .font(.caption)
                    Spacer(minLength: 0)
                }
                Text(tracker.waiting.summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                waitingRows
            }
            .accessibilityIdentifier("menu-bar-waiting")
        }
    }

    /// The gates under the headline, capped by
    /// `MenuBarAttention.visibleWaitingRows`. A click posts the row to the
    /// tracker and the window opens it the way the Waiting on you drawer does.
    @ViewBuilder
    private var waitingRows: some View {
        let visible = MenuBarAttention.visibleWaitingRows(tracker.waiting.rows)
        ForEach(visible.rows) { row in
            Button {
                tracker.requestOpenGate(row)
                showMainWindow()
            } label: {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: waitingIcon(row.gate))
                        .font(.caption)
                        .foregroundStyle(waitingTint(row.gate))
                        .frame(width: 14)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.title)
                            .font(.caption)
                            .lineLimit(1)
                        Text(row.subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("menu-bar-waiting-row-\(row.id)")
        }
        if visible.overflow > 0 {
            Text("+\(visible.overflow) more")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// The Waiting on you drawer's glyph for each kind of gate, so a gate looks
    /// the same wherever it is read.
    private func waitingIcon(_ gate: WaitingOnYou.Row.Gate) -> String {
        switch gate {
        case .approval: "hand.raised"
        case .question: "questionmark.circle"
        case .stale: "clock.badge.exclamationmark"
        case .configChange: "gearshape.2"
        case .alarm: "bell.badge.fill"
        case .todo: "circle"
        }
    }

    private func waitingTint(_ gate: WaitingOnYou.Row.Gate) -> Color {
        switch gate {
        case .approval: .orange
        case .question: .blue
        case .stale: .yellow
        case .configChange: .orange
        case .alarm: .red
        case .todo: .teal
        }
    }

    private func colorForState(_ state: Agent.AgentState) -> Color {
        switch state {
        case .idle: return .green
        case .working: return .orange
        case .waitingForHuman: return .yellow
        case .crashed: return .red
        }
    }
}
