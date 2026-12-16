import Foundation
import StagehandPlatform

struct ChangeTrace: Equatable {
    var input: InputArrival?
    var queued: TimeInterval
    var started: TimeInterval?
    var motionScheduled: TimeInterval?
    var firstAcknowledgedWrite: TimeInterval?
    var motionEnded: TimeInterval?
    var motionWrites: MotionWriteSummary?
    var focusRequested: TimeInterval?
    var focusConfirmed: TimeInterval?
    var heldInput: HeldInputRelease?
    var ended: TimeInterval?

    init(input: InputArrival?, queued: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.input = input
        self.queued = queued
    }

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var details: [String: String] {
        var details: [String: String] = [:]
        func stamp(_ key: String, _ uptime: TimeInterval?) {
            if let uptime { details[key] = Self.milliseconds(uptime) }
        }
        if let input {
            details["inputSource"] = input.source.rawValue
            stamp("inputEventUptimeMs", input.eventUptime)
            stamp("inputReceivedUptimeMs", input.receivedUptime)
            stamp("inputDeliveredUptimeMs", input.deliveredUptime)
            stamp("touchesLandedUptimeMs", input.touchesLandedUptime)
        }
        stamp("queuedUptimeMs", queued)
        stamp("startedUptimeMs", started)
        stamp("motionScheduledUptimeMs", motionScheduled)
        stamp("firstAcknowledgedWriteUptimeMs", firstAcknowledgedWrite)
        stamp("motionEndedUptimeMs", motionEnded)
        if let motionWrites {
            details["motionWritesAcknowledged"] = String(motionWrites.acknowledged)
            details["motionWritesUnacknowledged"] = String(motionWrites.unacknowledged)
            details["motionWritesFailed"] = String(motionWrites.failed)
        }
        stamp("focusRequestedUptimeMs", focusRequested)
        stamp("focusConfirmedUptimeMs", focusConfirmed)
        if let heldInput {
            details["heldInputEvents"] = String(heldInput.heldEvents)
            details["heldInputTransferAgeMs"] = Self.milliseconds(heldInput.transferAge)
            if let age = heldInput.oldestHeldEventAge { details["oldestHeldInputAgeMs"] = Self.milliseconds(age) }
            stamp("heldInputPostedUptimeMs", heldInput.postedUptime)
        }
        return details
    }

    func step(at uptime: TimeInterval) -> String {
        let steps: [(name: String, uptime: TimeInterval?)] = [
            ("queued", queued), ("started", started), ("motionScheduled", motionScheduled),
            ("motionEnded", motionEnded), ("focusRequested", focusRequested), ("focusConfirmed", focusConfirmed),
            ("heldInputPosted", heldInput?.postedUptime)
        ]
        return steps.compactMap { step in step.uptime.map { (step.name, $0) } }
            .filter { $0.1 <= uptime }
            .max { $0.1 < $1.1 }?.0 ?? "queued"
    }

    static func milliseconds(_ seconds: TimeInterval) -> String {
        String((seconds * 1_000_000).rounded() / 1_000)
    }
}

struct EndedChangeTrace {
    let changeID: Int
    let operation: String
    let outcome: String
    let trace: ChangeTrace
}
