import Foundation
import QuartzCore
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    /// Stall time by kind and by the call most often running.
    static func stallAttributionLines(_ stalls: [BenchmarkRecord.Stall]) -> [String] {
        guard !stalls.isEmpty else { return ["  stalls by kind: none", "  stalls by call: none"] }
        func total(_ group: [BenchmarkRecord.Stall]) -> Int { Int(group.reduce(0) { $0 + $1.waitedMs }) }
        let kinds = Dictionary(grouping: stalls) { $0.kind?.rawValue ?? "unknown" }
            .sorted { total($0.value) > total($1.value) }
            .map { "\($0.key) \(total($0.value)) ms (\($0.value.count))" }
        let loads = stalls.compactMap(\.loadAverage).sorted()
        let load = loads.isEmpty ? "" : String(format: "; load %.1f-%.1f", loads.first!, loads.last!)
        let calls = Dictionary(grouping: stalls, by: \.label).sorted { total($0.value) > total($1.value) }
            .prefix(4).map { "\($0.key) \(total($0.value))" }
        return ["  stalls by kind: " + kinds.joined(separator: ", ") + load,
                "  stalls by call: " + calls.joined(separator: ", ")]
    }

    static func switchPhaseLines(_ phase: BenchmarkRecord.SwitchPhase, measuresStacking: Bool,
                                         attributesStalls: Bool) -> [String] {
        let switches = phase.switches
        var lines = [
            "  slid on \(switches.count(where: \.slid)) of \(switches.count) switches",
            "  to motion scheduled: " + percentiles(switches.compactMap(\.motionScheduledMs)),
            "  to focus confirmed: " + percentiles(switches.compactMap(\.focusMs))
                + ", rejected \(switches.count(where: \.focusRejected))"
                + ", no attempt \(switches.count { !$0.focusAttempted })",
            "  to settled: " + percentiles(switches.map(\.settledMs))
                + ", timed out \(switches.count(where: \.timedOut))",
            "  from queued: wait " + percentiles(switches.compactMap(\.queueWaitMs))
                + "; first acknowledged write of the destination " + percentiles(switches.compactMap(\.firstAcknowledgedWriteMs))
                + "; motion ended " + percentiles(switches.compactMap(\.motionEndedMs)),
            "  motion writes: acknowledged \(switches.compactMap(\.motionWritesAcknowledged).reduce(0, +))"
                + ", unacknowledged \(switches.compactMap(\.motionWritesUnacknowledged).reduce(0, +))"
                + ", failed \(switches.compactMap(\.motionWritesFailed).reduce(0, +))"
        ]
        if measuresStacking {
            let front = switches.map(\.frontmostMs)
            let reorders = switches.compactMap(\.reordersAfterFrontmost)
            lines.append("  destination frontmost on screen: " + percentiles(front.compactMap { $0 })
                + ", never within 1 s: \(front.count { $0 == nil })")
            lines.append("  stacking reorders after the destination was in front: \(reorders.reduce(0, +)) in "
                + "\(reorders.count { $0 > 0 }) of \(reorders.count) switches")
        }
        let work = switches.flatMap(\.frameWorkMs)
        if !work.isEmpty {
            let dropped = switches.map(\.droppedFrames).reduce(0, +)
            lines.append("  frame work per tick: " + percentiles(work, digits: 2)
                + ", dropped frames \(dropped) of \(work.count + dropped)")
            lines.append("  longest freeze of the destination window mid-motion: "
                + percentiles(switches.compactMap(\.focusedGapMs)))
            lines.append("  longest freeze of any moving window: " + percentiles(switches.compactMap(\.largestGapMs)))
        }
        lines.append("  main thread: " + stallSummary(phase.mainThreadWaitsMs))
        if let cost = phase.resourceCost { lines.append("  cost: " + costSummary(cost)) }
        if attributesStalls {
            func totals(_ key: (BenchmarkRecord.Stall) -> String) -> [(String, Double)] {
                Dictionary(grouping: phase.stalls, by: key).mapValues { $0.reduce(0) { $0 + $1.waitedMs } }
                    .sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
            }
            lines.append("  stalls by phase: " + totals(\.phase).map { "\($0.0) \(Int($0.1))" }.joined(separator: ", "))
            lines.append("  stalls by change step: " + totals { $0.changeStep ?? "between changes" }
                .map { "\($0.0) \(Int($0.1))" }.joined(separator: ", "))
            lines += stallAttributionLines(phase.stalls)
        }
        if let finalFocusMatches = phase.finalFocusMatches {
            lines.append("Final focus matches the ribbon: \(finalFocusMatches)"
                + (phase.finalFocusMismatch.map { " (\($0))" } ?? ""))
        }
        return lines
    }

    static func percentiles(_ values: [Double], digits: Int = 0) -> String {
        guard !values.isEmpty else { return "n=0" }
        let sorted = values.sorted()
        let at = { (p: Double) in sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        let format = "%.\(digits)f"
        return "n=\(sorted.count) p50=" + String(format: format, at(0.5)) + " p90=" + String(format: format, at(0.9))
            + " max=" + String(format: format, sorted.last!) + " ms"
    }

    /// The whole process's CPU and wakeups over a phase, the latency monitor's own included unless stopped.
    static func costSummary(_ cost: BenchmarkRecord.ResourceCost) -> String {
        guard let cpu = cost.cpuMs, let percent = cost.cpuPercent, let idle = cost.idleWakeupsPerSecond,
              let interrupt = cost.interruptWakeupsPerSecond else {
            return String(format: "unavailable (resource usage could not be read) over %.1f s", cost.durationMs / 1_000)
        }
        return String(format: "CPU %.0f ms (%.1f%% of %.1f s), wakeups %.0f/s idle, %.0f/s interrupt",
                      cpu, percent, cost.durationMs / 1_000, idle, interrupt)
    }

    /// Main-thread wait for a posted block: the worst cases and total time beyond one frame.
    static func stallSummary(_ samples: [Double]) -> String {
        guard !samples.isEmpty else { return "no samples" }
        let sorted = samples.sorted()
        let beyondFrame = samples.reduce(0) { $0 + max(0, $1 - 16.7) }
        return String(format: "p99 %.1f ms, max %.0f ms, %d waits over 33 ms, %.0f ms blocked beyond one frame",
                      sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))], sorted.last!,
                      samples.count { $0 > 33 }, beyondFrame)
    }
}
