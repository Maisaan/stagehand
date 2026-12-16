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
        pointerLockedBesideHeldClick = true
        guard ownership.suppress(.gesture, now: now) else { return false }
        withheldDockControlEvents &+= 1
        if traceGestures { NSLog("[DEBUG-gesture] dock gesture withheld beside a held click") }
        return true
    }
}
