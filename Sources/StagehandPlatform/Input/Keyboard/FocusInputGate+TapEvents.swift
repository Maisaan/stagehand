import AppKit
import StagehandCore

extension FocusInputGate {
    /// Runs on the tap thread. Returns true when the event is consumed. Internal so tests
    /// can drive the off-main path with synthetic events.
    nonisolated func receiveFromTap(type: CGEventType, event: CGEvent) -> Bool {
        if type.disablesTap {
            // Events may have bypassed the tap already. Drop held input, stop protecting,
            // and let the main actor re-enable the tap with backoff.
            let discarded = core.withLockUnchecked { state -> Int in
                state.tapIsAvailable = false
                return state.reset()
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.tapWasDisabled(discardedCount: discarded)
                }
            }
            return false
        }
        guard event.getIntegerValueField(.eventSourceUserData) != EventMarker.replayedKeyEvent else { return false }
        let received = ProcessInfo.processInfo.systemUptime
        let secureInput = secureInputEnabled()
        let (consumed, effects) = core.withLockUnchecked { state -> (Bool, RoutingEffects) in
            guard state.tapIsAvailable, !secureInput else {
                var effects = RoutingEffects()
                effects.cancelledTokens = state.buffer.tokens
                effects.discardedCount = state.reset()
                return (false, effects)
            }
            return Self.route(type: type, event: event, received: received, state: &state, allowProvisional: true)
        }
        if !effects.isEmpty {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.deliver(effects) }
            }
        }
        return consumed
    }

    private func tapWasDisabled(discardedCount: Int) {
        cancelAllDeadlines()
        stopAvailabilityWatchIfIdle()
        if discardedCount > 0 { onInputDiscarded?(discardedCount) }
        onAvailabilityChanged?()
        scheduleTapReenable(attempt: 0, generation: tapGeneration)
    }

    private func scheduleTapReenable(attempt: Int, generation: UInt64) {
        let delay = Self.tapReenableDelays[min(attempt, Self.tapReenableDelays.count - 1)]
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.tapGeneration == generation, let tapThread = self.tapThread else { return }
                tapThread.reenable()
                // Protection resumes only once macOS confirms the tap is enabled again.
                guard tapThread.isEnabled else {
                    self.scheduleTapReenable(attempt: attempt + 1, generation: generation)
                    return
                }
                self.setTapAvailable(true)
            }
        }
    }

    /// Main-actor half of a tap-thread routing decision.
    func deliver(_ effects: RoutingEffects) {
        for token in effects.cancelledTokens { cancelDeadline(for: token) }
        if let token = effects.expiredToken { cancelDeadline(for: token) }
        if let token = effects.reservedToken {
            scheduleDeadline(token)
            startAvailabilityWatch()
            // The handoff runs synchronously and adopts the reservation through beginTransfer.
            if let action = effects.navigationAction {
                deliverNavigation(action, arrival: effects.navigationArrival)
            } else {
                onBeforeKeyboardEvent?()
            }
            releaseReservedTransferIfUnadopted(token)
        } else if let action = effects.navigationAction {
            deliverNavigation(action, arrival: effects.navigationArrival)
        }
        for posting in effects.postings { post(posting.event, processIdentifier: posting.pid) }
        if effects.discardedCount > 0 { onInputDiscarded?(effects.discardedCount) }
        if let token = effects.expiredToken { onTransferExpired?(token) }
        stopAvailabilityWatchIfIdle()
    }

    private func deliverNavigation(_ action: NavigationAction, arrival: InputArrival?) {
        InputArrival.delivering(arrival) { onNavigationAction?(action) }
    }

    /// No navigation claimed the typing, so it belongs to the window that had focus when it
    /// was typed. Replay it there in order, as passing it through would have done.
    private func releaseReservedTransferIfUnadopted(_ token: UInt64) {
        let reserved = core.withLockUnchecked { state -> Bool in
            guard state.reservedTokens.contains(token) else { return false }
            state.unreserve(token)
            return true
        }
        guard reserved else { return }
        guard let pid = frontmostProcessIdentifier(), pid > 0 else {
            cancelTransfer(token: token)
            return
        }
        commitTransfer(token: token, processIdentifier: pid)
    }
}
