import Foundation

let momentumSuppressionWindow: TimeInterval = 0.15
let inputSuppressionStaleInterval: TimeInterval = 0.1
let liftTailInterval: TimeInterval = 1.0

enum SuppressibleInputEvent: Equatable, Sendable {
    case scroll(phase: Int64, momentumPhase: Int64)
    case gesture
    case gestureStart
    case dockControl
}

struct GestureInputOwnership: Equatable, Sendable {
    static let momentumInactivityInterval: TimeInterval = 0.5

    private(set) var ownsSequence = false
    private(set) var lastContactFrameTime: TimeInterval = 0
    private(set) var lastLiftTime: TimeInterval = 0
    private(set) var liftTailPending = false
    private(set) var momentumEligible = false
    private(set) var ownsMomentum = false
    private var lastMomentumTime: TimeInterval = 0

    mutating func observe(contactCount: Int, fingerCount: Int, eligible: Bool, now: TimeInterval) {
        if contactCount == 0 {
            if ownsSequence {
                lastLiftTime = now
                liftTailPending = true
                momentumEligible = true
            }
            ownsSequence = false
            return
        }
        lastContactFrameTime = now
        liftTailPending = false
        if !ownsSequence, eligible, contactCount >= fingerCount { ownsSequence = true }
    }

    func inLiftTail(now: TimeInterval) -> Bool {
        liftTailPending && now - lastLiftTime < liftTailInterval
    }

    mutating func suppress(_ event: SuppressibleInputEvent, now: TimeInterval) -> Bool {
        let framesFresh = now - lastContactFrameTime < inputSuppressionStaleInterval
        switch event {
        case .dockControl:
            return false
        case .gesture:
            return (ownsSequence && framesFresh) || inLiftTail(now: now)
        case .gestureStart:
            if ownsSequence, framesFresh { return true }
            liftTailPending = false
            return false
        case .scroll(let phase, let momentumPhase):
            if ownsSequence, framesFresh { return true }
            guard momentumPhase != 0 else {
                if phase == 1 || phase == 128 {
                    if phase == 1 { momentumEligible = false }
                    liftTailPending = false
                    return false
                }
                return phase != 0 && inLiftTail(now: now)
            }
            if momentumPhase == 1 { ownsMomentum = false }
            if ownsMomentum, now - lastMomentumTime > Self.momentumInactivityInterval { ownsMomentum = false }
            if !ownsMomentum, momentumEligible, now - lastLiftTime < momentumSuppressionWindow {
                ownsMomentum = true
            }
            guard ownsMomentum else { return false }
            lastMomentumTime = now
            if momentumPhase == 3 { ownsMomentum = false }
            return true
        }
    }
}
