import SwiftUI
import WidgetKit

/// The Home tab on the Home Screen: how many things wait on you, and each
/// project with what its agents are doing — as the app last read it.
struct HomeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "KiteloopHome", provider: HomeProvider()) { entry in
            HomeWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Kiteloop")
        .description("What waits on you, and what each project's agents are doing.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct HomeEntry: TimelineEntry {
    let date: Date
    let snapshot: HomeSnapshot?
}

struct HomeProvider: TimelineProvider {
    func placeholder(in context: Context) -> HomeEntry {
        HomeEntry(date: Date(), snapshot: HomeSnapshot(projects: [
            .init(name: "vault", waiting: 1, agents: 3, working: 1),
            .init(name: "house", waiting: 0, agents: 1, working: 0),
        ], at: Date()))
    }

    func getSnapshot(in context: Context, completion: @escaping (HomeEntry) -> Void) {
        completion(HomeEntry(date: Date(), snapshot: HomeSnapshot.load()))
    }

    /// The app reloads the widget when what it read changes; this only reads again now and then.
    func getTimeline(in context: Context, completion: @escaping (Timeline<HomeEntry>) -> Void) {
        let entry = HomeEntry(date: Date(), snapshot: HomeSnapshot.load())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(15 * 60))))
    }
}

struct HomeWidgetView: View {
    let entry: HomeEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let snapshot = entry.snapshot, snapshot.projects.isEmpty {
            Text("No projects are open in Kiteloop on the Mac.").font(.caption).foregroundStyle(.secondary)
        } else if let snapshot = entry.snapshot {
            VStack(alignment: .leading, spacing: 6) {
                headline(snapshot)
                ForEach(snapshot.ranked.prefix(family == .systemSmall ? 2 : 3)) { row($0) }
                Spacer(minLength: 0)
                Text("As of \(snapshot.at.formatted(Self.stamp(for: snapshot.at)))")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            Text("Open Kiteloop to fill this in.").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The time alone for today's reading; the day too for an older one, so
    /// last week's count is not read as this morning's.
    static func stamp(for date: Date, calendar: Calendar = .current) -> Date.FormatStyle {
        calendar.isDateInToday(date) ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute()
    }

    private func headline(_ snapshot: HomeSnapshot) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(snapshot.waiting)").font(.title.weight(.semibold).monospacedDigit())
                .foregroundStyle(snapshot.waiting > 0 ? .orange : .secondary)
            Text(snapshot.waiting == 1 ? "thing waiting" : "waiting").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if snapshot.working > 0, family != .systemSmall {
                Label("\(snapshot.working) working", systemImage: "circle.hexagongrid.fill")
                    .font(.caption2).foregroundStyle(.green)
            }
        }
    }

    private func row(_ project: HomeSnapshot.Project) -> some View {
        HStack(spacing: 6) {
            Circle().fill(project.waiting > 0 ? Color.orange : (project.working > 0 ? .green : .secondary.opacity(0.4)))
                .frame(width: 7, height: 7)
            Text(project.name).font(.caption.weight(.medium)).lineLimit(1)
            Spacer(minLength: 0)
            if family != .systemSmall { detail(project) }
        }
    }

    @ViewBuilder
    private func detail(_ project: HomeSnapshot.Project) -> some View {
        if project.waiting > 0 {
            Text("\(project.waiting) waiting").font(.caption2).foregroundStyle(.orange)
        } else if project.working > 0 {
            Text("\(project.working) working").font(.caption2).foregroundStyle(.green)
        } else if let next = project.next, next > entry.date {
            (Text("next ") + Text(next, style: .time)).font(.caption2).foregroundStyle(.secondary)
        }
    }
}
