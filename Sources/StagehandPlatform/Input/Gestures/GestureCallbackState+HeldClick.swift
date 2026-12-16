import Foundation

extension GestureCallbackState {
    mutating func takeDropCheck() -> (@Sendable () -> Void)? {
        guard dropCheckDue else { return nil }
        dropCheckDue = false
        return requestDropCheck
    }

    mutating func setHeldClickCarriesDrop(_ carries: Bool) {
        guard !carries || buttonWasDown else { return }
        heldClickCarriesDrop = carries
    }

    mutating func takeHeldClickPointerMove(now: TimeInterval, buttonDown: Bool) -> HeldClickPointerMove? {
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
        return HeldClickPointerMove(dx: delta.x * heldDragPointsPerPadWidth,
                                    dy: -delta.y * heldDragPointsPerPadWidth * trackpadAspect,
                                    reanchor: reanchor)
    }

    mutating func excludingHeldClick(from contacts: [GestureContact], buttonDown: Bool) -> [GestureContact] {
        let ids = Set(contacts.map(\.id))
        heldClickContactIDs.formIntersection(ids)
        if buttonDown, !buttonWasDown, !recognizer.hasContactSequence {
            if contacts.count < recognizer.configuredFingerCount {
                heldClickContactIDs = ids.intersection(previousContactIDs)
            } else if traceGestures {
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
