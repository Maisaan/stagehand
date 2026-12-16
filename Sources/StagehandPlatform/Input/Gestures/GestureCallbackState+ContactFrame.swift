import AppKit
import StagehandCore

extension GestureCallbackState {
    /// Handle one contact frame. Returns the delivery closure to run outside the lock when
    /// main-actor delivery needs scheduling. `now` is the uptime the input tap compares against.
    mutating func process(contacts touching: [GestureContact], touches frameTouches: [GestureFrameValidator.Touch],
                          rawCount count: Int32, flags: CGEventFlags, timestamp: Double,
                          now: TimeInterval, buttonDown: Bool = false) -> (@Sendable () -> Void)? {
        guard enabled else { return nil }
        guard frameValidator.accept(timestamp: timestamp, touches: frameTouches) else {
            return rejectFrame(timestamp: timestamp, rawCount: count)
        }
        // After validation: a corrupt frame's contact IDs must not drop the held click.
        let snapshot = excludingHeldClick(from: touching, buttonDown: buttonDown)
        touchesLandedUptime = snapshot.isEmpty ? nil : touchesLandedUptime ?? now
        if snapshot.isEmpty {
            dropCheckRequested = false
        } else if buttonDown, !heldClickContactIDs.isEmpty, !heldClickCarriesDrop, !dropCheckRequested {
            // Only the main thread can read the drag pasteboard. Until it answers, these
            // fingers count as an ordinary swipe; the recognizer has no origin yet with
            // fewer fingers than that, so the answer can still change the count.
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
        // Own the app-bound input from the first frame with enough fingers, before the
        // recognizer has an origin or an axis. Deciding later lets an app arm its own swipe
        // on the first scroll deltas and touches. Ownership lasts until every finger lifts
        // even if the recognizer cancels, so the app never receives the tail of a sequence
        // whose beginning it did not see.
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
        // Drop the frame and any gesture it was part of. Enough corrupt frames in a
        // row mean the private data layout no longer matches; stop trusting it.
        // Ownership is left alone: the fingers are still down, and a stream of rejected
        // frames stops refreshing it, so the stale check releases the app's input.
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
            // A shortcut swipe acts on release like its arrow key. The plain gesture's
            // live ribbon preview follows a different direction and must not run here.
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
