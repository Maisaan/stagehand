import AppKit
import StagehandCore

extension FocusInputGate {
    func processKeyboardEvent(type: CGEventType, event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != EventMarker.replayedKeyEvent else { return false }
        let received = ProcessInfo.processInfo.systemUptime
        let (consumed, effects) = core.withLockUnchecked { state in
            Self.route(type: type, event: event, received: received, state: &state, allowProvisional: false)
        }
        deliver(effects)
        return consumed
    }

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
        if type == .keyDown, !isAutorepeat {
            state.keyDestinations.removeValue(forKey: key)
        }
        if let destination = state.keyDestinations[key] {
            if type == .keyUp { state.keyDestinations.removeValue(forKey: key) }
            switch destination {
            case .pending(let token):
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
    var repeatsWhileHeld: Bool {
        switch self {
        case .focusPrevious, .focusNext,
             .shrinkWidth, .growWidth, .shrinkHeight, .growHeight: true
        default: false
        }
    }
}
