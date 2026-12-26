import Darwin
import Foundation

/// What a process costs the machine, read from the kernel without starting
/// anything: its memory footprint and the processor time it has used.
///
/// The footprint is `phys_footprint` — the figure Activity Monitor's Memory
/// column shows, and what the kernel holds a process to. Resident size, which
/// the health gauge read before, counts shared and reclaimable pages and
/// leaves compressed ones out, so it moved for reasons that had nothing to do
/// with the app.
///
/// An agent is a `claude` process with children of its own — MCP servers, a
/// shell — so a reading that means anything is of a whole tree. The tree is
/// walked with `proc_listchildpids`, a system call; `ProcessTree` walks the
/// same links with `pgrep`, which costs a process per level and is for
/// teardown, not for a reading taken every second.
package enum ProcessUsage {
    package struct Reading: Equatable, Sendable {
        package let footprintBytes: UInt64
        /// User and system time since the process started, in seconds.
        package let cpuSeconds: Double

        package init(footprintBytes: UInt64, cpuSeconds: Double) {
            self.footprintBytes = footprintBytes
            self.cpuSeconds = cpuSeconds
        }

        package static let zero = Reading(footprintBytes: 0, cpuSeconds: 0)

        package var footprintMB: Double { Double(footprintBytes) / (1024 * 1024) }

        package static func + (left: Reading, right: Reading) -> Reading {
            Reading(footprintBytes: left.footprintBytes + right.footprintBytes,
                    cpuSeconds: left.cpuSeconds + right.cpuSeconds)
        }
    }

    /// `pid`'s footprint and processor time, or nil when the kernel will not
    /// say — no such process, or one this user may not read.
    package static func reading(of pid: pid_t) -> Reading? {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard status == 0 else { return nil }
        let ticks = usage.ri_user_time + usage.ri_system_time
        return Reading(footprintBytes: usage.ri_phys_footprint, cpuSeconds: seconds(fromMachTicks: ticks))
    }

    /// This process's own reading.
    package static func own() -> Reading? { reading(of: getpid()) }

    /// The processes `pid` started, or none when it has none or is gone.
    package static func childPIDs(of pid: pid_t) -> [pid_t] {
        let capacity = 1024
        var pids = [pid_t](repeating: 0, count: capacity)
        let filled = pids.withUnsafeMutableBytes {
            proc_listchildpids(pid, $0.baseAddress, Int32($0.count))
        }
        guard filled > 0 else { return [] }
        return Array(pids.prefix(min(Int(filled), capacity))).filter { $0 > 0 }
    }

    /// `root` and everything descended from it. A pid is visited once, so a
    /// table that changes underfoot cannot send the walk round in a circle.
    package static func tree(of root: pid_t) -> [pid_t] {
        var seen: Set<pid_t> = [root]
        var ordered = [root]
        var frontier = [root]
        while !frontier.isEmpty {
            let next = frontier.flatMap(childPIDs(of:)).filter { seen.insert($0).inserted }
            ordered.append(contentsOf: next)
            frontier = next
        }
        return ordered
    }

    /// Every process in the roots' trees, each once however many roots reach it.
    package static func processes(inTrees roots: [pid_t]) -> [pid_t] {
        var seen: Set<pid_t> = []
        return roots.flatMap(tree(of:)).filter { seen.insert($0).inserted }
    }

    /// The sum over every process in each root's tree. A process that exits
    /// between the walk and the reading counts for nothing rather than
    /// failing the whole sum.
    package static func total(ofTrees roots: [pid_t]) -> Reading {
        processes(inTrees: roots).compactMap(reading(of:)).reduce(.zero, +)
    }

    /// How many processors' worth of work happened between two readings
    /// `wallSeconds` apart: `1.0` is one core kept busy. Zero when the later
    /// reading is the smaller — a process in the tree exited and took its
    /// time with it — or when no time passed.
    package static func coresUsed(from earlier: Reading, to later: Reading, wallSeconds: Double) -> Double {
        guard wallSeconds > 0, later.cpuSeconds > earlier.cpuSeconds else { return 0 }
        return (later.cpuSeconds - earlier.cpuSeconds) / wallSeconds
    }

    /// `rusage_info` counts processor time in Mach ticks, which are
    /// nanoseconds on Intel and 125/3 of one on Apple silicon.
    package static func seconds(fromMachTicks ticks: UInt64, timebase: mach_timebase_info_data_t = machTimebase) -> Double {
        guard timebase.denom != 0 else { return 0 }
        return Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }

    package static let machTimebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()
}
