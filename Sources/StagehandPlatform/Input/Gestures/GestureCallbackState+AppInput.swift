import Foundation

extension GestureCallbackState {
    mutating func observeOwnership(contactCount: Int, eligible: Bool, now: TimeInterval) {
        let ownedBefore = ownership.ownsSequence
        if contactCount > 0, ownership.inLiftTail(now: now) { appInputLeaks.recordTailEnd(.contacts) }
        ownership.observe(contactCount: contactCount, fingerCount: recognizer.fingerCount,
                          eligible: eligible, now: now)
        appInputLeaks.observe(contactCount: contactCount, ownedBefore: ownedBefore,
                              ownedAfter: ownership.ownsSequence, now: now)
    }

    /// Decide one app-bound event for the input tap.
    ///
    /// The held click is still a finger on the trackpad to macOS: with three fingers
    /// swiping beside it, macOS sees four and starts its own four-finger swipe between
    /// Spaces, which freezes the pointer and the carried item until it gives up. A held
    /// click known to carry a drop takes two swiping fingers instead; three still apply
    /// beside a window drag, and before the main thread has answered. While a
    /// held click is left out and Stagehand owns the other fingers, the Dock's gesture
    /// events are withheld too. Four fingers with no held click stay macOS's swipe.
    /// Passing them instead ran the Space swipe, and passing the first as cancelled made
    /// the Dock follow the held finger (4e4ce6a, 2026-10-26); neither freed the pointer,
    /// which macOS locks either way.
    mutating func suppress(_ kind: SuppressibleInputEvent, now: TimeInterval,
                           rawType: UInt32 = 0, eventTime: TimeInterval? = nil) -> Bool {
        guard enabled else { return false }
        guard case .dockControl = kind else {
            let tailWasActive = ownership.inLiftTail(now: now)
            let suppressed = ownership.suppress(kind, now: now)
            if tailWasActive, !ownership.liftTailPending {
                switch kind {
                case .scroll(phase: 1, _): appInputLeaks.recordTailEnd(.scrollBegan)
                case .scroll: appInputLeaks.recordTailEnd(.mayBegin)
                default: appInputLeaks.recordTailEnd(.beginGesture)
                }
            }
            if suppressed {
                appInputLeaks.recordWithheld(kind, ownership: ownership, now: now, rawType: rawType)
            } else {
                appInputLeaks.recordPassed(kind, ownership: ownership, now: now, rawType: rawType, eventTime: eventTime)
            }
            return suppressed
        }
        guard !heldClickContactIDs.isEmpty else { return false }
        // A Dock gesture beside a held click means macOS has locked the touch.
        pointerLockedBesideHeldClick = true
        guard ownership.suppress(.gesture, now: now) else { return false }
        withheldDockControlEvents &+= 1
        if traceGestures { NSLog("[DEBUG-gesture] dock gesture withheld beside a held click") }
        return true
    }
}
