import Foundation
import os

/// What the main thread spent its time on since somebody last asked.
///
/// The health monitor knows *that* the main thread stalled — its probe came
/// back late — and nothing about *why*: a week of hitch lines in the log named
/// no cause at all. The places known to do real work on the main thread wrap
/// it in `measure`, and the monitor drains the totals each time a probe comes
/// back, so a hitch is logged beside the work that filled it. What no site
/// accounts for is still a number: the hitch's length less the total here.
///
/// Sites are leaves — one does not wrap another — so the shares of one hitch
/// add up to no more than the hitch.
package final class MainThreadWork: Sendable {
    package static let shared = MainThreadWork()

    /// One kind of work over a window: how long it took in all, how many
    /// times it ran, and the largest input it was handed (0 when the site
    /// gave none).
    package struct Share: Equatable, Sendable {
        package let label: String
        package let milliseconds: Double
        package let count: Int
        package let largestSize: Int

        package init(label: String, milliseconds: Double, count: Int, largestSize: Int = 0) {
            self.label = label
            self.milliseconds = milliseconds
            self.count = count
            self.largestSize = largestSize
        }
    }

    private let shares = OSAllocatedUnfairLock(initialState: [String: Share]())
    private let signposter = OSSignposter(subsystem: "ai.kasatkin.kiteloop", category: "MainThreadWork")

    package init() {}

    /// Runs `work`, adding how long it took to `label`'s total. `size` is
    /// what the work was proportional to — a text's length, a list's count.
    /// Each call is also a signpost interval, so Instruments shows the same
    /// sites on its timeline.
    package func measure<T>(_ label: String, size: Int = 0, _ work: () throws -> T) rethrows -> T {
        let interval = signposter.beginInterval("work", "\(label, privacy: .public) size=\(size)")
        let started = DispatchTime.now().uptimeNanoseconds
        defer {
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            signposter.endInterval("work", interval)
            record(label, milliseconds: elapsed, size: size)
        }
        return try work()
    }

    package func record(_ label: String, milliseconds: Double, size: Int = 0) {
        shares.withLock { shares in
            let before = shares[label]
            shares[label] = Share(
                label: label,
                milliseconds: (before?.milliseconds ?? 0) + milliseconds,
                count: (before?.count ?? 0) + 1,
                largestSize: max(before?.largestSize ?? 0, size))
        }
    }

    /// Everything recorded since the last drain, the costliest first, and a
    /// clean slate for the next window.
    package func drain() -> [Share] {
        let drained = shares.withLock { shares in
            defer { shares = [:] }
            return Array(shares.values)
        }
        return drained.sorted { ($0.milliseconds, $1.label) > ($1.milliseconds, $0.label) }
    }

    /// A hitch's log line past its length: `markdown render 520ms ×3 (182 KB),
    /// text layout 180ms ×3; 44ms elsewhere` — the work that filled it, and
    /// what none of the measured sites accounts for. `unattributed` alone when
    /// nothing measured ran, which is the finding: the stall is somewhere no
    /// site covers yet.
    package static func summary(of shares: [Share], hitchMilliseconds: Double) -> String {
        guard !shares.isEmpty else { return "unattributed" }
        let named = shares.map(describe).joined(separator: ", ")
        let elsewhere = hitchMilliseconds - shares.reduce(0) { $0 + $1.milliseconds }
        return elsewhere >= 1 ? "\(named); \(Int(elsewhere))ms elsewhere" : named
    }

    private static func describe(_ share: Share) -> String {
        let timing = "\(share.label) \(Int(share.milliseconds))ms ×\(share.count)"
        guard share.largestSize > 0 else { return timing }
        return "\(timing) (\(sizeLabel(share.largestSize)))"
    }

    /// `812` below a thousand, `182 KB` from there, `3.4 MB` past a million.
    package static func sizeLabel(_ size: Int) -> String {
        if size < 1_000 { return "\(size)" }
        if size < 1_000_000 { return "\(size / 1_000) KB" }
        return String(format: "%.1f MB", Double(size) / 1_000_000)
    }
}
