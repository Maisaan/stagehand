import Foundation

extension GestureCallbackState {
    /// The main thread's drag-pasteboard check this frame asked for, taken once.
    mutating func takeDropCheck() -> (@Sendable () -> Void)? {
        guard dropCheckDue else { return nil }
        dropCheckDue = false
        return requestDropCheck
    }

    /// Record the main thread's answer. Ignored while the button is up: an answer for a
    /// press that already ended must not carry into the next one.
    mutating func setHeldClickCarriesDrop(_ carries: Bool) {
        guard !carries || buttonWasDown else { return }
        heldClickCarriesDrop = carries
    }

    /// The pointer move Stagehand makes for macOS in this frame, in points (CG direction),
    /// or nil. Only while macOS has the touch locked for its own gesture, only the held
    /// finger is down, and macOS has sent no real drag recently: once it moves the pointer
    /// again, Stagehand stops within one frame, so the two never move it together.
    mutating func takeHeldClickPointerMove(now: TimeInterval, buttonDown: Bool) -> HeldClickPointerMove? {
        // Taken once: a frame the validator rejects never reaches excludingHeldClick,
        // and must not post the previous frame's movement again.
        let delta = heldClickFrameDelta
        heldClickFrameDelta = (0, 0)
        if !buttonDown { pointerLockedBesideHeldClick = false }
        if !pointerLockedBesideHeldClick { syntheticAnchorValid = false }
        guard enabled, buttonDown, pointerLockedBesideHeldClick, !heldClickContactIDs.isEmpty,
              previousFilteredCount == 0, now - lastRealPointerDrag > syntheticPointerHoldoff,
              delta.x != 0 || delta.y != 0 else { return nil }
        syntheticPointerEvents &+= 1
        if now - lastSyntheticFrame < 0.5 {
            syntheticStats.longestFrameGapMilliseconds = max(syntheticStats.longestFrameGapMilliseconds,
                                                             (now - lastSyntheticFrame) * 1_000)
        }
        lastSyntheticFrame = now
        let reanchor = !syntheticAnchorValid
        if reanchor { syntheticStats.reanchors &+= 1 }
        syntheticAnchorValid = true
        // MultitouchSupport y grows upward; CG y grows downward. A trackpad is wider than
        // it is tall, so a height is a smaller distance than a width.
        return HeldClickPointerMove(dx: delta.x * heldDragPointsPerPadWidth,
                                    dy: -delta.y * heldDragPointsPerPadWidth * trackpadAspect,
                                    reanchor: reanchor)
    }

    /// Leaves out the finger holding a click. It must have been touching in the frame
    /// before the button went down, and fewer fingers than a swipe were down, with no
    /// swipe under way: a swipe that presses the pad keeps its fingers, and fingers that
    /// land while a mouse button is already held are new in that frame.
    mutating func excludingHeldClick(from contacts: [GestureContact], buttonDown: Bool) -> [GestureContact] {
        let ids = Set(contacts.map(\.id))
        heldClickContactIDs.formIntersection(ids)
        if buttonDown, !buttonWasDown, !recognizer.hasContactSequence {
            if contacts.count < recognizer.configuredFingerCount {
                heldClickContactIDs = ids.intersection(previousContactIDs)
            } else if traceGestures {
                // The swipe fingers were down before the click: nothing is left out, and
                // the extra contact keeps a swipe from beginning, as before.
                NSLog("[DEBUG-gesture] click with %d contacts down; no held click left out", contacts.count)
            }
        }
        buttonWasDown = buttonDown
        previousContactIDs = ids
        heldClickFrameDelta = (0, 0)
        if !buttonDown {
            pointerLockedBesideHeldClick = false
            heldClickCarriesDrop = false
        }
        guard !heldClickContactIDs.isEmpty else {
            heldClickPositions.removeAll()
            pointerLockedBesideHeldClick = false
            return contacts
        }
        for contact in contacts where heldClickContactIDs.contains(contact.id) {
            if let previous = heldClickPositions[contact.id] {
                heldClickTravel += hypot(contact.x - previous.x, contact.y - previous.y)
                heldClickFrameDelta.x += contact.x - previous.x
                heldClickFrameDelta.y += contact.y - previous.y
            }
            heldClickPositions[contact.id] = (contact.x, contact.y)
        }
        heldClickPositions = heldClickPositions.filter { heldClickContactIDs.contains($0.key) }
        let filtered = contacts.filter { !heldClickContactIDs.contains($0.id) }
        previousFilteredCount = filtered.count
        return filtered
    }
}
