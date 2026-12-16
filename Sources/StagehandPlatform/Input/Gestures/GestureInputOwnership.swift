import Foundation

/// Momentum scroll events that follow a lift within this window belong to the gesture.
let momentumSuppressionWindow: TimeInterval = 0.15
/// Events are withheld only while contact frames are still arriving. If the framework
/// stops reporting frames mid-sequence, scrolling recovers after this long.
let inputSuppressionStaleInterval: TimeInterval = 0.1
/// After an owned lift, the sequence's own scroll and touch events are withheld until new
/// contacts land or a new stream begins, for at most this long. WindowServer delivered
/// them up to 475 ms after Stagehand's zero-contact frame (diagnostic log, 2026-11-03).
let liftTailInterval: TimeInterval = 1.0

/// Which app-bound events a three-finger sequence withholds from the app under the pointer.
enum SuppressibleInputEvent: Equatable, Sendable {
    /// Raw `CGScrollPhase` and `CGMomentumScrollPhase` values of a scroll wheel event.
    case scroll(phase: Int64, momentumPhase: Int64)
    /// Touch, swipe, and begin/end gesture events derived from the same contacts.
    case gesture
    /// A begin-gesture event: a new sequence, which ends a lift tail.
    case gestureStart
    /// The Dock's own gestures, among them its swipe between Spaces and full-screen apps.
    case dockControl
}

/// Decides which app-bound input a trackpad contact sequence owns.
///
/// WindowServer derives two event families from the same fingers: scroll wheel events and
/// gesture events carrying the touches. Apps build their own swipes on either (a browser's
/// back/forward arms on the first scroll deltas, then follows the touches), so Stagehand must
/// withhold both, and must do so for the whole sequence. Owning a sequence from its first
/// frame with enough fingers, until every finger lifts, means an app never sees a scroll
/// stream that starts mid-sequence or a swipe whose beginning was withheld. After the lift,
/// the sequence's terminal scroll and touch events and its momentum are still withheld: the
/// terminal touch event carries the final finger positions an app's swipe would commit on
/// (Chromium navigates back or forward on touchesEnded), and momentum would scroll content
/// under a ribbon that already moved. The terminal events trail the zero-contact frame by
/// up to about half a second, so the tail lasts until a new sequence shows itself: new
/// contacts, a new scroll stream's first phase, or a begin-gesture event. Touch phases
/// cannot tell a landing finger: an NSEvent made from the tap's gesture event carries no
/// touches (input recording, 2026-11-03).
///
/// Fingers rarely land together. Frames before the third finger lands belong to the app,
/// so a browser may already have armed its swipe on two fingers; withholding the rest of
/// the sequence, its end included, keeps it from committing.
///
/// The cost is that any third contact during a two-finger scroll, a resting thumb or a palm
/// the hardware accepted, holds that scroll until all fingers lift.
struct GestureInputOwnership: Equatable, Sendable {
    /// Momentum from an owned lift stays withheld until its end phase, or until the
    /// stream has been silent this long and must belong to something else.
    static let momentumInactivityInterval: TimeInterval = 0.5

    private(set) var ownsSequence = false
    private(set) var lastContactFrameTime: TimeInterval = 0
    private(set) var lastLiftTime: TimeInterval = 0
    /// True from an owned lift until a new sequence starts. The lifted sequence's last
    /// scroll and gesture events may arrive after the zero-contact frame and belong to it.
    private(set) var liftTailPending = false
    /// True from an owned lift until the app starts its own live scroll (phase began).
    /// Momentum may only be claimed while this holds; a later two-finger flick's momentum is
    /// the app's even when it begins within the window after the owned lift. A may-begin
    /// does not count: macOS sends one the moment fingers touch, also just before the
    /// swipe's own momentum begins, and a may-begin alone never has momentum of its own.
    private(set) var momentumEligible = false
    private(set) var ownsMomentum = false
    private var lastMomentumTime: TimeInterval = 0

    /// Record one accepted contact frame. `eligible` is false when the sequence was
    /// handed to the app on landing (a shortcut swipe without its modifiers, for one).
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

    /// The lifted sequence's trailing events are still arriving.
    func inLiftTail(now: TimeInterval) -> Bool {
        liftTailPending && now - lastLiftTime < liftTailInterval
    }

    /// Decide one app-bound event. Mutating: momentum ownership follows the stream's phases.
    mutating func suppress(_ event: SuppressibleInputEvent, now: TimeInterval) -> Bool {
        let framesFresh = now - lastContactFrameTime < inputSuppressionStaleInterval
        switch event {
        case .dockControl:
            // Withheld only beside a held click, by GestureCallbackState.suppress.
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
                // A new live scroll ends the lift tail, and the momentum that follows it
                // belongs to the app even if it begins soon after the owned lift. A momentum
                // stream already claimed stays claimed until it ends: macOS keeps sending the
                // swipe's momentum after the next fingers touch (recording, 2026-11-03: 33 of
                // 39 claimed streams leaked partway after a may-begin, and T3 Code navigated).
                if phase == 1 || phase == 128 {
                    if phase == 1 { momentumEligible = false }
                    liftTailPending = false
                    return false
                }
                // Phase 0 is a mouse wheel, never part of a trackpad sequence.
                return phase != 0 && inLiftTail(now: now)
            }
            // A momentum begin is a new stream: decide it afresh.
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
