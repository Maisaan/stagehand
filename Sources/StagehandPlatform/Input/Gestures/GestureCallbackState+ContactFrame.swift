import AppKit
import StagehandCore

extension GestureCallbackState {
    mutating func process(contacts touching: [GestureContact], touches frameTouches: [GestureFrameValidator.Touch],
                          rawCount count: Int32, flags: CGEventFlags, timestamp: Double,
                          now: TimeInterval, buttonDown: Bool = false) -> (@Sendable () -> Void)? {
        guard enabled else { return nil }
        guard frameValidator.accept(timestamp: timestamp, touches: frameTouches) else {
            return rejectFrame(timestamp: timestamp, rawCount: count)
        }
        let snapshot = excludingHeldClick(from: touching, buttonDown: buttonDown)
        touchesLandedUptime = snapshot.isEmpty ? nil : touchesLandedUptime ?? now
        if snapshot.isEmpty {
            dropCheckRequested = false
        } else if buttonDown, !heldClickContactIDs.isEmpty, !heldClickCarriesDrop, !dropCheckRequested {
            dropCheckRequested = true
            dropCheckDue = true
        }
        if ignoredUntilLift {
            if snapshot.isEmpty { ignoredUntilLift = false }
            observeOwnership(contactCount: snapshot.count, eligible: false, now: now)
            return nil
        }
        let carriesDrop = buttonDown && heldClickCarriesDrop && !heldClickContactIDs.isEmpty
        recognizer.useFingerCount(carriesDrop ? NavigationGestureRecognizer.heldDropFingerCount
                                              : recognizer.configuredFingerCount)
        let modifiers = ShortcutBinding.carbonModifiers(for: flags)
        if !recognizer.hasContactSequence && snapshot.count >= recognizer.fingerCount {
            shortcutModifiers = shortcutEnabled
                ? shortcutGestureModifiers(for: flags, bindings: shortcutBindings) : nil
            if shortcutModifiers == nil && !unmodifiedEnabled {
                ignoredUntilLift = true
                observeOwnership(contactCount: snapshot.count, eligible: false, now: now)
                return nil
            }
        }
        observeOwnership(contactCount: snapshot.count, eligible: true, now: now)
        let modifiersChanged = shortcutModifiers.map { $0 != modifiers } ?? false
        let modifierCancelled = recognizer.isDragging && modifiersChanged
        if recognizer.hasContactSequence && modifiersChanged {
            recognizer.cancelUntilLift()
            if modifierCancelled { pendingEvents.append(.cancelled) }
        }
        var event = recognizer.update(contacts: snapshot, timestamp: timestamp)
        if let shortcutModifiers { event = shortcutSwipeEvent(event, modifiers: shortcutModifiers) }
        if event?.endsSequence == true {
            shortcutModifiers = nil
            shortcutAxis = nil
        }
        if traceGestures, let event {
            traceContactFrame(event, timestamp: timestamp, rawCount: count, activeCount: snapshot.count)
        }
        if let event {
            pendingEvents.append(event, arrival: InputArrival(
                source: .trackpad, eventUptime: touchFrameUptime(timestamp, now: now), receivedUptime: now,
                touchesLandedUptime: touchesLandedUptime))
        }
        guard event != nil || modifierCancelled else { return nil }
        return scheduleDeliveryOnce()
    }

    private mutating func rejectFrame(timestamp: Double, rawCount count: Int32) -> (@Sendable () -> Void)? {
        let wasDragging = recognizer.isDragging
        if ownership.ownsSequence { appInputLeaks.rejectedFrames &+= 1 }
        recognizer.cancelUntilLift()
        if wasDragging { pendingEvents.append(.cancelled) }
        if frameValidator.isExhausted {
            enabled = false
            failure = "Trackpad data from this version of macOS looks invalid, so gestures are off until Stagehand relaunches. Keyboard shortcuts still work."
        }
        if traceGestures {
            NSLog("[DEBUG-gesture] rejected frame t=%.3f raw=%d bad=%d", timestamp, count, frameValidator.badFrames)
        }
        guard wasDragging || failure != nil else { return nil }
        return scheduleDeliveryOnce()
    }

    private mutating func shortcutSwipeEvent(_ event: GestureNavigationEvent?,
                                             modifiers: UInt32) -> GestureNavigationEvent? {
        switch event {
        case .began(let axis, let displacement, _):
            shortcutAxis = axis
            return .began(axis: axis, displacement: displacement, mode: .shortcut)
        case .ended(let displacement, let velocity, let action, _):
            let shortcutAction = action.flatMap { _ in
                shortcutAxis.flatMap {
                    gestureShortcutAction(axis: $0, displacement: displacement,
                                          modifiers: modifiers, bindings: shortcutBindings,
                                          reverseDirection: reverseShortcutDirection)
                }
            }
            return .ended(displacement: displacement, velocity: velocity, action: shortcutAction, mode: .shortcut)
        default:
            return event
        }
    }

    private func traceContactFrame(_ event: GestureNavigationEvent, timestamp: Double, rawCount count: Int32,
                                   activeCount: Int) {
        if !heldClickContactIDs.isEmpty { NSLog("[DEBUG-gesture] held click excluded: %d", heldClickContactIDs.count) }
        switch event {
        case .changed: break
        default:
            NSLog("[DEBUG-gesture] contact t=%.3f raw=%d active=%d event=%@ reason=%@", timestamp, count,
                  activeCount, String(describing: event), recognizer.cancellationReason ?? "none")
        }
    }

    private mutating func scheduleDeliveryOnce() -> (@Sendable () -> Void)? {
        guard !deliveryScheduled else { return nil }
        deliveryScheduled = true
        return scheduleDelivery
    }
}
