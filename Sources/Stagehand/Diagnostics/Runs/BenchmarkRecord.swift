import Foundation
import StagehandPlatform

/// The raw samples of one `--benchmark` run, written as JSON with `--raw-output`.
/// A phase that did not run stays nil and is left out of the JSON.
struct BenchmarkRecord: Encodable {
    static let schema = 1

    var failures: [String] = []
    var ownerInput: String?
    var build: BuildIdentity?
    var environment: Environment?
    var settings: Settings?
    var stallKindThresholds: StallKind.Thresholds?
    var phases = Phases()

    var passed: Bool { failures.isEmpty }

    mutating func noteOwnerInput(_ reading: OwnerInputReading) {
        ownerInput = reading.summary
        if reading.touched { failures.append("owner input during run: \(reading.summary)") }
    }

    struct Environment: Encodable {
        var displayWidthPoints: Double
        var displayHeightPoints: Double
        var backingScale: Double
        var maximumFramesPerSecond: Int
        var ribbonFramesPerSecond: Double
        var reduceMotion: Bool
    }

    struct Settings: Encodable {
        var gap: Double
        var widthPresets: [Double]
        var loggingEnabled: Bool
        var busyProbes: Bool
        var measuresStacking: Bool
        var tiles: Bool
        var switches: Int
        var gestures: Bool
        /// Windows per probe process, in launch order.
        var probeWindows: [Int]
    }

    struct Phases: Encodable {
        var start: Start?
        var sequential: SwitchPhase?
        var rapid: Rapid?
        var gestures: GesturePhase?
        var panes: SwitchPhase?
        var spaces: SwitchPhase?
        var interface: Interface?
        var idle: Idle?
        var pause: Pause?
    }

    /// The whole process's CPU time and wakeups over one phase, read from the kernel at its
    /// start and end, logged or not. Nil counts mean a read failed: unavailable, not zero.
    struct ResourceCost: Encodable, Equatable {
        var durationMs: Double
        var cpuMs: Double?
        var idleWakeups: Int?
        var interruptWakeups: Int?

        init(from start: ResourceMark, to end: ResourceMark) {
            durationMs = (end.uptime - start.uptime) * 1_000
            guard let before = start.usage, let after = end.usage else { return }
            cpuMs = Double(after.cpuNanoseconds &- before.cpuNanoseconds) / 1e6
            idleWakeups = Int(after.idleWakeups &- before.idleWakeups)
            interruptWakeups = Int(after.interruptWakeups &- before.interruptWakeups)
        }

        var available: Bool { cpuMs != nil }
        var cpuPercent: Double? { cpuMs.flatMap { durationMs > 0 ? $0 / durationMs * 100 : nil } }
        var idleWakeupsPerSecond: Double? { idleWakeups.flatMap(perSecond) }
        var interruptWakeupsPerSecond: Double? { interruptWakeups.flatMap(perSecond) }

        private func perSecond(_ count: Int) -> Double? {
            durationMs > 0 ? Double(count) / durationMs * 1_000 : nil
        }

        private enum CodingKeys: String, CodingKey {
            case available, durationMs, cpuMs, cpuPercent, idleWakeups, idleWakeupsPerSecond,
                 interruptWakeups, interruptWakeupsPerSecond
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(available, forKey: .available)
            try container.encode(durationMs, forKey: .durationMs)
            try container.encode(cpuMs, forKey: .cpuMs)
            try container.encode(cpuPercent, forKey: .cpuPercent)
            try container.encode(idleWakeups, forKey: .idleWakeups)
            try container.encode(idleWakeupsPerSecond, forKey: .idleWakeupsPerSecond)
            try container.encode(interruptWakeups, forKey: .interruptWakeups)
            try container.encode(interruptWakeupsPerSecond, forKey: .interruptWakeupsPerSecond)
        }
    }

    /// A point to measure a phase's resource cost from: when, and the process's usage then.
    struct ResourceMark {
        let uptime: TimeInterval
        let usage: ResourceSampler.Usage?

        static func now(read: () -> ResourceSampler.Usage? = ResourceSampler.currentUsage) -> ResourceMark {
            ResourceMark(uptime: ProcessInfo.processInfo.systemUptime, usage: read())
        }
    }

    /// Stagehand left alone: no switches and the benchmark's own latency monitor stopped,
    /// so its cost is Stagehand's idle cost (with logging on, the watchdog's and sampler's too).
    struct Idle: Encodable {
        var seconds: Double
        let latencyMonitorStopped = true
        var resourceCost: ResourceCost

        private enum CodingKeys: String, CodingKey { case seconds, latencyMonitorStopped, resourceCost }
    }

    struct Start: Encodable {
        var callMs: Double
        var settledMs: Double
        var timedOut: Bool
        var mainThreadWaitsMs: [Double]
        var stalls: [Stall] = []
        var resourceCost: ResourceCost?
    }

    struct Interface: Encodable {
        var appBarShowMs: [Double]
        var settingsOpenMs: [Double]
        var quickControlsOpenMs: [Double]
        var resourceCost: ResourceCost?
    }

    struct Pause: Encodable {
        var callMs: Double
        var resourceCost: ResourceCost?
    }

    private enum CodingKeys: String, CodingKey {
        case schema, result, failures, ownerInput, build, environment, settings, stallKindThresholds, phases
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.schema, forKey: .schema)
        try container.encode(passed ? "pass" : "fail", forKey: .result)
        try container.encode(failures, forKey: .failures)
        try container.encodeIfPresent(ownerInput, forKey: .ownerInput)
        try container.encodeIfPresent(build, forKey: .build)
        try container.encodeIfPresent(environment, forKey: .environment)
        try container.encodeIfPresent(settings, forKey: .settings)
        try container.encodeIfPresent(stallKindThresholds, forKey: .stallKindThresholds)
        try container.encode(phases, forKey: .phases)
    }

    var resultLine: String {
        passed ? "Result: PASS" : "Result: FAIL: " + failures.joined(separator: "; ")
    }

    func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}
