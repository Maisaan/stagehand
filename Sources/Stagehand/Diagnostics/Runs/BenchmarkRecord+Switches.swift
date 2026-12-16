import Foundation
import StagehandCore
import StagehandPlatform

extension BenchmarkRecord {
    struct SwitchPhase: Encodable {
        var switches: [Switch] = []
        var mainThreadWaitsMs: [Double] = []
        var stalls: [Stall] = []
        var finalFocusMatches: Bool?
        var finalFocusMismatch: String?
        var resourceCost: ResourceCost?
    }

    struct Switch: Encodable {
        var motionScheduledMs: Double?
        var focusMs: Double?
        var focusRejected = false
        var settledMs = 0.0
        var timedOut = false
        var frameWorkMs: [Double] = []
        var droppedFrames = 0
        var focusedGapMs: Double?
        var largestGapMs: Double?
        var frontmostMs: Double?
        var reordersAfterFrontmost: Int?
        /// From the change's trace, measured from when it was queued; logged or not.
        var changeOutcome: String?
        var queueWaitMs: Double?
        var firstAcknowledgedWriteMs: Double?
        var motionEndedMs: Double?
        var motionWritesAcknowledged: Int?
        var motionWritesUnacknowledged: Int?
        var motionWritesFailed: Int?

        var slid: Bool { motionScheduledMs != nil }
        var focusAttempted: Bool { focusMs != nil || focusRejected }

        private enum CodingKeys: String, CodingKey {
            case slid, motionScheduledMs, focusMs, focusRejected, settledMs, timedOut, frameWorkMs,
                 droppedFrames, focusedGapMs, largestGapMs, frontmostMs, reordersAfterFrontmost,
                 changeOutcome, queueWaitMs, firstAcknowledgedWriteMs, motionEndedMs,
                 motionWritesAcknowledged, motionWritesUnacknowledged, motionWritesFailed
        }

        // Nil is written as null so a switch without motion or focus stays visible as one.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(slid, forKey: .slid)
            try container.encode(motionScheduledMs, forKey: .motionScheduledMs)
            try container.encode(focusMs, forKey: .focusMs)
            try container.encode(focusRejected, forKey: .focusRejected)
            try container.encode(settledMs, forKey: .settledMs)
            try container.encode(timedOut, forKey: .timedOut)
            try container.encode(frameWorkMs, forKey: .frameWorkMs)
            try container.encode(droppedFrames, forKey: .droppedFrames)
            try container.encode(focusedGapMs, forKey: .focusedGapMs)
            try container.encode(largestGapMs, forKey: .largestGapMs)
            try container.encodeIfPresent(frontmostMs, forKey: .frontmostMs)
            try container.encodeIfPresent(reordersAfterFrontmost, forKey: .reordersAfterFrontmost)
            try container.encode(changeOutcome, forKey: .changeOutcome)
            try container.encode(queueWaitMs, forKey: .queueWaitMs)
            try container.encode(firstAcknowledgedWriteMs, forKey: .firstAcknowledgedWriteMs)
            try container.encode(motionEndedMs, forKey: .motionEndedMs)
            try container.encode(motionWritesAcknowledged, forKey: .motionWritesAcknowledged)
            try container.encode(motionWritesUnacknowledged, forKey: .motionWritesUnacknowledged)
            try container.encode(motionWritesFailed, forKey: .motionWritesFailed)
        }

        mutating func note(_ ended: EndedChangeTrace) {
            let trace = ended.trace
            func sinceQueued(_ uptime: TimeInterval?) -> Double? { uptime.map { ($0 - trace.queued) * 1_000 } }
            changeOutcome = ended.outcome
            queueWaitMs = sinceQueued(trace.started)
            firstAcknowledgedWriteMs = sinceQueued(trace.firstAcknowledgedWrite)
            motionEndedMs = sinceQueued(trace.motionEnded)
            motionWritesAcknowledged = trace.motionWrites?.acknowledged
            motionWritesUnacknowledged = trace.motionWrites?.unacknowledged
            motionWritesFailed = trace.motionWrites?.failed
        }
    }

    struct Stall: Encodable {
        var waitedMs: Double
        var label: String
        /// The last diagnostic event before the stall; events recorded only with logging on are missing without it.
        var phase: String
        /// The last step of the change running then, from its trace, logged or not; nil outside any change.
        var changeStep: String?
        /// The main thread's own CPU during the wait; nil when the kernel did not answer.
        var mainThreadCPUMs: Double?
        var loadAverage: Double?
        /// Nil without the main thread's CPU.
        var kind: StallKind?

        private enum CodingKeys: String, CodingKey {
            case waitedMs, label, phase, changeStep, mainThreadCPUMs, loadAverage, kind
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(waitedMs, forKey: .waitedMs)
            try container.encode(label, forKey: .label)
            try container.encode(phase, forKey: .phase)
            try container.encode(changeStep, forKey: .changeStep)
            try container.encode(mainThreadCPUMs, forKey: .mainThreadCPUMs)
            try container.encode(loadAverage, forKey: .loadAverage)
            try container.encode(kind, forKey: .kind)
        }
    }

    /// What the main thread did during a stall, by its own CPU time, as analyze-log.py splits logged stalls.
    enum StallKind: String, Encodable {
        /// CPU for at least half the wait: Stagehand's own work.
        case computing
        /// Less: most likely an Accessibility reply from another app.
        case waiting
        /// CPU under a tenth of the wait at a 1-minute load of at least the CPU count: waiting for a CPU.
        case starved

        struct Thresholds: Encodable {
            var computingCPUFraction = 0.5
            var starvedCPUFraction = 0.1
            var starvedAtLoad = Double(ProcessInfo.processInfo.activeProcessorCount)
        }

        static func classify(waitedMs: Double, mainThreadCPUMs: Double?, loadAverage: Double?,
                             thresholds: Thresholds = Thresholds()) -> StallKind? {
            guard let cpu = mainThreadCPUMs else { return nil }
            if cpu >= waitedMs * thresholds.computingCPUFraction { return .computing }
            if cpu < waitedMs * thresholds.starvedCPUFraction, let loadAverage,
               loadAverage >= thresholds.starvedAtLoad { return .starved }
            return .waiting
        }
    }

    struct Rapid: Encodable {
        var settledMs: Double
        var timedOut: Bool
        var mainThreadWaitsMs: [Double]
        var stalls: [Stall] = []
        var finalFocusMatches: Bool
        var resourceCost: ResourceCost?
    }

    /// Failures for switches that timed out, had focus rejected, or never attempted focus.
    static func switchFailures(_ phase: SwitchPhase, name: String) -> [String] {
        var failures: [String] = []
        for (index, timing) in phase.switches.enumerated() {
            if timing.timedOut { failures.append("\(name): idle wait timed out after switch \(index + 1)") }
            if timing.focusRejected { failures.append("\(name): focus rejected on switch \(index + 1)") }
            if !timing.focusAttempted { failures.append("\(name): no focus attempt on switch \(index + 1)") }
        }
        if phase.finalFocusMatches == false {
            failures.append("\(name): final focus does not match the ribbon"
                + (phase.finalFocusMismatch.map { ": \($0)" } ?? ""))
        }
        return failures
    }
}
