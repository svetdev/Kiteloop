import KiteloopCore
import SwiftUI

/// Every worktree git has registered for a project — the ones Kiteloop made
/// for its runs and the ones made by hand — with where each stands, and the
/// removal of the ones nothing would be lost with.
struct WorktreesSheet: View {
    let projectName: String
    /// Reads the worktrees; nil when git could not list them.
    let load: () async -> [WorktreeEntry]?
    /// Removes the worktree at a path; the reason when it was not removed.
    let remove: (String) async -> String?
    /// Removes every removable one; how many went, nil when git could not list them.
    let removeAll: () async -> Int?

    @Environment(\.dismiss) private var dismiss
    @State private var worktrees: [WorktreeEntry]?
    @State private var loaded = false
    @State private var working = false
    @State private var note: String?
    @State private var confirmingRemoveAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.lg) {
            Text("Worktrees of \(projectName)").font(.title3.weight(.semibold))
            Text("Every checkout git has for this project. One can be removed when it is clean and every commit on it is already on the base. Its branch is kept.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            content
            if let note {
                Text(note).font(.callout).foregroundStyle(.orange).accessibilityIdentifier("worktrees-note")
            }
            footer
        }
        .padding(KiteloopTokens.Spacing.xl)
        .frame(width: 640)
        .frame(minHeight: 360)
        .accessibilityIdentifier("worktrees-sheet")
        .task { await reload() }
    }

    @ViewBuilder
    private var content: some View {
        if let worktrees {
            Text(Self.summary(worktrees)).font(.callout).accessibilityIdentifier("worktrees-summary")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: KiteloopTokens.Spacing.md) {
                    ForEach(worktrees) { worktree in
                        WorktreeRow(worktree: worktree, isBusy: working) { await removeOne(worktree) }
                    }
                }
            }
        } else if loaded {
            Text("Git could not list this project's worktrees. Its folder may not be a git repository.")
                .foregroundStyle(.secondary)
        } else {
            ProgressView("Reading the worktrees…").controlSize(.small)
        }
    }

    private var footer: some View {
        HStack {
            Button("Remove All That Can Go…") { confirmingRemoveAll = true }
                .disabled(working || Self.removableCount(worktrees) == 0)
                .accessibilityIdentifier("worktrees-remove-all")
                .confirmationDialog(
                    "Remove \(Self.counted(Self.removableCount(worktrees))) of \(projectName)?",
                    isPresented: $confirmingRemoveAll, titleVisibility: .visible
                ) {
                    Button("Remove", role: .destructive) { Task { await removeEvery() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Each is read again as it is taken. Nothing with commits of its own or uncommitted files is touched, and every branch is kept.")
                }
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("worktrees-done")
        }
    }

    private func reload() async {
        worktrees = await load()
        loaded = true
    }

    private func removeOne(_ worktree: WorktreeEntry) async {
        working = true
        defer { working = false }
        note = await remove(worktree.path).map { "\(worktree.branch ?? worktree.path) was not removed: \($0)" }
        await reload()
    }

    private func removeEvery() async {
        working = true
        defer { working = false }
        note = await removeAll().map { "Removed \(Self.counted($0))." } ?? "Git could not list this project's worktrees."
        await reload()
    }

    // MARK: - Words

    static func removableCount(_ worktrees: [WorktreeEntry]?) -> Int {
        (worktrees ?? []).filter { $0.standing == .removable }.count
    }

    static func counted(_ count: Int) -> String {
        "\(count) worktree\(count == 1 ? "" : "s")"
    }

    /// The line above the list: how many there are and how many can go.
    static func summary(_ worktrees: [WorktreeEntry]) -> String {
        let removable = removableCount(worktrees)
        return "\(counted(worktrees.count)) · " + (removable == 0 ? "none can be removed" : "\(removable) can be removed")
    }
}

/// One worktree: its branch and where it is, where it stands, and Remove
/// when nothing would be lost with it.
struct WorktreeRow: View {
    let worktree: WorktreeEntry
    let isBusy: Bool
    let remove: () async -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: KiteloopTokens.Spacing.lg) {
            VStack(alignment: .leading, spacing: KiteloopTokens.Spacing.xs) {
                Text(worktree.branch ?? "No branch (detached)").font(.callout.weight(.medium)).lineLimit(1)
                Text(worktree.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head).help(worktree.path)
                Text(Self.standingLine(for: worktree)).font(.caption).foregroundStyle(Self.tint(of: worktree.standing))
            }
            Spacer(minLength: KiteloopTokens.Spacing.md)
            if worktree.standing == .removable {
                Button("Remove") { Task { await remove() } }
                    .controlSize(.small)
                    .disabled(isBusy)
                    .accessibilityIdentifier("worktree-remove-\(worktree.branch ?? worktree.path)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("worktree-\(worktree.branch ?? worktree.path)")
    }

    /// Where it stands, and when it was last committed to when git said.
    static func standingLine(for worktree: WorktreeEntry, now: Date = Date()) -> String {
        let standing: String
        switch worktree.standing {
        case .main: standing = "The project's own checkout"
        case .inUse: standing = "In use by a run"
        case .keep(let reason): standing = "Kept — \(reason)"
        case .removable: standing = "Can be removed"
        }
        guard let committed = worktree.lastCommit else { return standing }
        let ago = RelativeDateTimeFormatter().localizedString(for: committed, relativeTo: now)
        return "\(standing) · last commit \(ago)"
    }

    static func tint(of standing: WorktreeEntry.Standing) -> Color {
        switch standing {
        case .main, .inUse: return .secondary
        case .keep: return .orange
        case .removable: return .green
        }
    }
}
