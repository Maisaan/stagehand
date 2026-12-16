import StagehandCore

struct WorkspaceRestoration {
    private struct PendingMemberships {
        var state: WorkspaceState
        var windowIDs: Set<String>
    }

    private struct Transition {
        let state: WorkspaceState
        let pending: [PendingMemberships]
    }

    private var pending: [PendingMemberships] = []
    private var transition: Transition?

    var isInTransition: Bool { transition != nil }

    mutating func beginTransition(from state: WorkspaceState) {
        if transition == nil { transition = Transition(state: state, pending: pending) }
    }

    mutating func endTransition() {
        transition = nil
    }

    func transitionStart(windowIDs: [String], trackedWindowIDs: Set<String>) -> WorkspaceState? {
        var copy = self
        var state = WorkspaceState()
        return copy.rollBack(state: &state, windowIDs: windowIDs, trackedWindowIDs: trackedWindowIDs)
            ? state : nil
    }

    @discardableResult
    mutating func rollBack(state: inout WorkspaceState, windowIDs: [String],
                           trackedWindowIDs: Set<String>) -> Bool {
        guard let transition else { return false }
        self.transition = nil
        let isPaused = state.isPaused
        state = transition.state
        state.isPaused = isPaused
        pending = transition.pending
        reconcile(state: &state, windowIDs: windowIDs, trackedWindowIDs: trackedWindowIDs)
        return true
    }

    mutating func pause(state: WorkspaceState, windowIDs: [String],
                        trackedWindowIDs: Set<String>) -> WorkspaceState {
        var paused = state
        rollBack(state: &paused, windowIDs: windowIDs, trackedWindowIDs: trackedWindowIDs)
        paused.isPaused = true
        var remembered = paused
        for pending in pending {
            remembered.restoreMemberships(windowIDs: pending.windowIDs, from: pending.state)
        }
        pending = [PendingMemberships(
            state: remembered,
            windowIDs: Set(remembered.spaces.flatMap(\.windowIDs))
        )]
        return paused
    }

    mutating func reconcile(
        state: inout WorkspaceState,
        windowIDs: [String],
        trackedWindowIDs: Set<String>,
        initialWidthFractions: [String: Double] = [:],
        displayOfWindow: ((String) -> DisplayID?)? = nil
    ) {
        let liveWindowIDs = Set(windowIDs)
        let previousActiveSpaceIndex = state.activeSpaceIndex
        let closedIDs = Set(state.spaces.flatMap(\.windowIDs))
            .union(pending.flatMap(\.windowIDs))
            .subtracting(trackedWindowIDs)
        let closingSpaces = state.spaces.indices.filter { index in
            state.spaces[index].windowIDs.contains(where: closedIDs.contains)
                || pending.contains { $0.state.spaces[index].windowIDs.contains(where: closedIDs.contains) }
        }
        for pending in pending {
            state.restoreMemberships(windowIDs: pending.windowIDs.intersection(windowIDs), from: pending.state)
        }
        let alreadyPending = Set(pending.flatMap(\.windowIDs))
        let newlyUnavailable = Set(state.spaces.flatMap(\.windowIDs))
            .intersection(trackedWindowIDs)
            .subtracting(liveWindowIDs)
            .subtracting(alreadyPending)
        if !newlyUnavailable.isEmpty {
            pending.append(PendingMemberships(state: state, windowIDs: newlyUnavailable))
        }
        state.reconcile(windowIDs: windowIDs, initialWidthFractions: initialWidthFractions,
                        displayOfWindow: displayOfWindow)
        for index in pending.indices {
            pending[index].windowIDs.formIntersection(trackedWindowIDs)
            pending[index].windowIDs.subtract(liveWindowIDs)
        }
        pending.removeAll { $0.windowIDs.isEmpty }
        for index in closingSpaces.reversed() {
            if compactEmptySpace(state: &state, at: index), index == previousActiveSpaceIndex,
               let successor = state.spaces[index].focusedWindowID {
                state.focus(windowID: successor, inSpace: index)
            }
        }
    }

    @discardableResult
    mutating func openSpace(state: inout WorkspaceState, at index: Int) -> Bool {
        guard transition == nil else { return false }
        var opened = state
        guard opened.openSpace(at: index) else { return false }
        var openedPending = pending
        for pendingIndex in openedPending.indices {
            guard openedPending[pendingIndex].state.openSpace(at: index) else { return false }
        }
        state = opened
        pending = openedPending
        return true
    }

    @discardableResult
    mutating func compactEmptySpace(state: inout WorkspaceState, at index: Int) -> Bool {
        guard state.spaces.indices.contains(index), state.spaces[index].windowIDs.isEmpty,
              !pending.contains(where: { memberships in
            memberships.windowIDs.contains { memberships.state.spaces[index].windowIDs.contains($0) }
        }) else { return false }
        let hasPendingSuccessor = pending.contains { memberships in
            ((index + 1)..<WorkspaceState.spaceCount).contains { laterIndex in
                memberships.windowIDs.contains {
                    memberships.state.spaces[laterIndex].windowIDs.contains($0)
                }
            }
        }
        if hasPendingSuccessor {
            state.discardSpace(at: index)
        } else if !state.closeEmptySpace(at: index) {
            return false
        }
        for pendingIndex in pending.indices {
            pending[pendingIndex].state.discardSpace(at: index)
        }
        return true
    }
}
