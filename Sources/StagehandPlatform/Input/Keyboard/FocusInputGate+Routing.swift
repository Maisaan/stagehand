import AppKit
import StagehandCore

extension FocusInputGate {
    /// Test seam: routes like the tap thread but delivers on the spot, without tap
    /// availability or Secure Input; tests of those drive `receiveFromTap`.
    func processKeyboardEvent(type: CGEventType, event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != EventMarker.replayedKeyEvent else { return false }
        let received = ProcessInfo.processInfo.systemUptime
        let (consumed, effects) = core.withLockUnchecked { state in
            Self.route(type: type, event: event, received: received, state: &state, allowProvisional: false)
        }
        deliver(effects)
        return consumed
    }

    /// Runs under the lock on either thread. Must not call back into anything that could
    /// wait on the main actor.
    nonisolated static func route(type: CGEventType, event: CGEvent, received: TimeInterval,
                                          state: inout GateState,
                                          allowProvisional: Bool) -> (consumed: Bool, effects: RoutingEffects) {
        var effects = RoutingEffects()
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if type == .keyUp, state.navigationKeys.remove(key) != nil { return (true, effects) }
        if type == .keyDown, let action = ShortcutBinding.action(for: event, in: state.shortcutBindings) {
            return routeChord(action, key: key, isAutorepeat: isAutorepeat, event: event, received: received,
                              state: &state)
        }
        if state.exemptKeys.contains(key) {
            if type == .keyUp { state.exemptKeys.remove(key) }
            return (false, effects)
        }
        // A fresh press supersedes stale held-key bookkeeping if a key-up was missed while
        // secure input was enabled or the tap was unavailable. Never reroute a new press.
        if type == .keyDown, !isAutorepeat {
            state.keyDestinations.removeValue(forKey: key)
        }
        if let destination = state.keyDestinations[key] {
            if type == .keyUp { state.keyDestinations.removeValue(forKey: key) }
            switch destination {
            case .pending(let token):
                // A held key repeats until the transfer commits, which would fill the buffer
                // in seconds. Hold the first press and its release; the repeats are not lost
                // typing, they are the same key still down.
                if type == .keyDown, isAutorepeat { return (true, effects) }
                capture(event, token: token, state: &state, effects: &effects)
                return (true, effects)
            case .delivered(let pid):
                guard let copy = event.copy() else { return (true, effects) }
                effects.postings.append((copy, pid))
                return (true, effects)
            case .discarded:
                return (true, effects)
            }
        }
        guard type == .keyDown else { return (false, effects) }
        var token = state.buffer.latestToken
        if token == nil, allowProvisional, state.hasPendingGestureCompletion?() == true {
            let reserved = state.reserveTransfer()
            effects.reservedToken = reserved
            token = reserved
        }
        if token == nil, let pid = state.replayDestination {
            // Typed while a verified transfer is still being replayed to this process.
            // Send it the same way so it lands after the replay.
            state.keyDestinations[key] = .delivered(pid)
            if let copy = event.copy() { effects.postings.append((copy, pid)) }
            return (true, effects)
        }
        guard let token else { return (false, effects) }
        state.keyDestinations[key] = .pending(token)
        capture(event, token: token, state: &state, effects: &effects)
        return (true, effects)
    }

    nonisolated private static func routeChord(_ action: NavigationAction, key: Int64, isAutorepeat: Bool,
                                               event: CGEvent, received: TimeInterval,
                                               state: inout GateState) -> (consumed: Bool, effects: RoutingEffects) {
        var effects = RoutingEffects()
        if !action.isStagehandCommand {
            state.navigationKeys.insert(key)
            // The caller only enqueues work. It must not run AX calls on the event tap.
            // Capture starts here, under the lock, so typing that follows the chord while
            // main is busy is held for this navigation rather than passing through or
            // joining an earlier transfer. A held chord repeats focus and size steps;
            // space and move steps run once.
            if !isAutorepeat || action.repeatsWhileHeld {
                effects.navigationAction = action
                effects.navigationArrival = InputArrival(
                    source: .keyboardTap, eventUptime: eventUptime(event.timestamp, now: received),
                    receivedUptime: received)
                effects.reservedToken = state.reserveTransfer()
            }
            return (true, effects)
        }
        state.exemptKeys.insert(key)
        return (false, effects)
    }

    nonisolated private static func capture(_ event: CGEvent, token: UInt64, state: inout GateState,
                                            effects: inout RoutingEffects) {
        guard state.buffer.eventCount < maximumBufferedEvents, let copy = event.copy() else {
            // Abandon the transfer that owns this key. Report its held events plus the
            // event that could not be buffered as one count.
            let held = state.abandon(token).count
            effects.discardedCount += held + 1
            effects.expiredToken = token
            return
        }
        if !state.buffer.append(copy, token: token) { effects.discardedCount += 1 }
    }

    func post(_ event: CGEvent, processIdentifier: Int32) {
        event.setIntegerValueField(.eventSourceUserData, value: EventMarker.replayedKeyEvent)
        postEvent(event, processIdentifier)
    }
}

private extension NavigationAction {
    /// Actions a held chord may repeat. Space switches, window moves within and
    /// across tiles, and tile layouts run once per press. Pane focus up or down
    /// switches space at the tile's edge, so it runs once per press too.
    var repeatsWhileHeld: Bool {
        switch self {
        case .focusPrevious, .focusNext,
             .shrinkWidth, .growWidth, .shrinkHeight, .growHeight: true
        default: false
        }
    }
}
