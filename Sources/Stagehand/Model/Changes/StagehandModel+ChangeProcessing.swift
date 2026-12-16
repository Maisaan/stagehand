import AppKit
import StagehandCore
import StagehandPlatform

extension WorkspaceState {
    var diagnosticSurface: String {
        guard let index = currentSpace.focusedTileIndex else {
            return currentSpace.tiles.isEmpty ? "emptySpace" : "unfocused"
        }
        return currentSpace.tiles[index].windowIDs.count > 1 ? "pane" : "window"
    }
}

extension StagehandModel {
    func enqueue(
        _ change: Change,
        transitionFrom previousState: WorkspaceState? = nil,
        motionStart: [String: CGRect]? = nil,
        gestureID: Int? = nil,
        crossingDisplays: Bool = false
    ) {
        if traceGestures, gestureAxis != nil {
            NSLog("[DEBUG-gesture] layout requested during drag: %@", String(describing: change))
        }
        guard isManaging else { return }
        guard confirmHomeDesktop() else { return }
        if change == .preferences, changes.contains(where: { $0.change == .preferences }) { return }
        let token = change.policy.beginInputTransfer {
            focusGate.isAvailable ? focusGate.beginTransfer() : nil
        }
        lastChangeID += 1
        changes.append(PendingChange(
            id: lastChangeID,
            change: change,
            token: token,
            previousState: previousState,
            motionStart: motionStart,
            trace: ChangeTrace(input: InputArrival.beingDelivered),
            crossesDisplays: crossingDisplays
        ))
        var queuedDetails = [
            "changeID": String(lastChangeID),
            "operation": change.diagnosticName,
            "origin": gestureID == nil ? change.diagnosticOrigin : "gesture",
            "pendingChanges": String(changes.count),
            "transferToken": token.map(String.init) ?? "none"
        ]
        if let gestureID { queuedDetails["gestureID"] = String(gestureID) }
        diagnostics.record("change_queued", details: queuedDetails)
        if change.isWindowNavigation, changes.isProcessing, ribbonMotion.isAnimating {
            ribbonMotion.cancel()
        }
        changes.startIfIdle { [weak self] generation in await self?.processChanges(generation: generation) }
    }

    struct NavigationBatch {
        var motionStart: [String: CGRect]?
    }

    private func processChanges(generation: Int) async {
        var batch = NavigationBatch()
        while isRunning, !isSuspended, !Task.isCancelled, let pendingChange = changes.removeFirst() {
            guard await process(pendingChange, batch: &batch, generation: generation) else { return }
        }
        guard changes.finish(generation: generation) else { return }
        onStateChange?()
        scheduleRefresh()
    }

    private func process(_ pendingChange: PendingChange, batch: inout NavigationBatch,
                         generation: Int) async -> Bool {
        let change = pendingChange.change
        let token = pendingChange.token
        beginChange(pendingChange)
        if change == .contestedWindowsFollowPointer {
            guard moveContestedWindowsToPointer() else {
                endActiveChange(.noEffect, reason: "no_holder_change")
                return true
            }
            return finish(pendingChange, outcome: .completed)
        }
        let previousState = pendingChange.previousState
            ?? workspaceRestoration.transitionStart(
                windowIDs: windows.map(\.id),
                trackedWindowIDs: windowSystem.trackedWindowIDs
            )
            ?? state
        workspaceRestoration.beginTransition(from: state)
        let hadPreview = presentationFrames != nil
        let motionStart = pendingChange.motionStart ?? batch.motionStart ?? navigationFrames()
        ribbonMotion.cancel()
        presentationFrames = nil
        if gestureAxis != nil { input.cancelGestureSequence() }
        resetGestureTracking()
        let stateBeforeChange = state
        let application = applyToState(change, crossingDisplays: pendingChange.crossesDisplays)
        let completesMergedSteps = batch.motionStart != nil
        guard application == .applied || completesMergedSteps else {
            endUnappliedChange(application, token: token)
            return true
        }
        if change.isWindowNavigation, let next = changes.first, next.change.isWindowNavigation,
           let token, focusGate.cancelTransferIfEmpty(token: token) {
            batch = NavigationBatch(motionStart: motionStart)
            endActiveChange(.merged, reason: "navigation_batched", successorID: next.id)
            return true
        }
        batch = NavigationBatch()
        let layoutPrepared = await prepareLayoutState(for: change)
        guard changes.isCurrent(generation), isManaging, !Task.isCancelled else { return false }
        guard layoutPrepared else {
            endSkippedChange(change)
            return true
        }
        let outcome = await layOutChange(pendingChange, previousState: previousState, hadPreview: hadPreview,
                                         motionStart: motionStart)
        guard changes.isCurrent(generation) else { return false }
        if outcome == .completed, case .tiles(let tileChange) = change,
           undoTileChangeThatDidNotFit(tileChange, stateBefore: stateBeforeChange) {
            workspaceRestoration.endTransition()
            endActiveChange(.refused, reason: "tile_did_not_fit")
            return true
        }
        return finish(pendingChange, outcome: outcome)
    }

    private func beginChange(_ pendingChange: PendingChange) {
        let change = pendingChange.change
        activeChange = ActiveChange(id: pendingChange.id, operation: change.diagnosticName,
                                    trace: pendingChange.trace)
        stampTrace(pendingChange.id) { $0.started = ChangeTrace.now }
        _ = MainThreadActivity.takeAppCallCount()
        _ = windowSystem.takeParkingStatistics()
        diagnostics.record("change_started", details: [
            "changeID": String(pendingChange.id),
            "operation": change.diagnosticName,
            "pendingChanges": String(changes.count),
            "transferToken": pendingChange.token.map(String.init) ?? "none"
        ])
    }

    private func endUnappliedChange(_ application: StateApplication, token: UInt64?) {
        if let token { focusGate.cancelTransfer(token: token) }
        workspaceRestoration.endTransition()
        if application == .refused {
            endActiveChange(.refused, reason: "tile_refused_before_change")
        } else {
            endActiveChange(.noEffect, reason: "state_unchanged")
        }
    }

    private func endSkippedChange(_ change: Change) {
        workspaceRestoration.endTransition()
        if case .observedFocus = change {
            endActiveChange(.skipped, reason: "focus_changed_before_layout")
        } else {
            endActiveChange(.skipped, reason: "no_managed_window_focused")
        }
    }

    private func layOutChange(_ pendingChange: PendingChange, previousState: WorkspaceState, hadPreview: Bool,
                              motionStart: [String: CGRect]) async -> LayoutOutcome {
        let change = pendingChange.change
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let canSlide = shouldSlideRibbon(
            from: previousState,
            to: state,
            source: change.ribbonTransitionSource,
            hadPreview: hadPreview,
            reduceMotion: reduceMotion
        )
        recordMotionPlan(change: change, changeID: pendingChange.id, previousState: previousState,
                         hadPreview: hadPreview, motionStartCount: motionStart.count,
                         reduceMotion: reduceMotion, canSlide: canSlide)
        windowSystem.beginLayout()
        let outcome = await applyLayout(token: pendingChange.token, request: change.policy,
                                        operation: change.diagnosticName,
                                        slideFrom: canSlide ? motionStart : nil,
                                        focusAlongsideSlide: change.focusesAlongsideRibbon)
        windowSystem.endLayout()
        return outcome
    }

    private enum StateApplication { case applied, unchanged, refused }

    private func applyToState(_ change: Change, crossingDisplays: Bool) -> StateApplication {
        switch change {
        case .action(let action) where action == .shrinkHeight || action == .growHeight:
            return adjustFocusedWindowHeight(growing: action == .growHeight) ? .applied : .unchanged
        case .action(let action) where action == .focusNext || action == .focusPrevious:
            let visibleTiles: ((Int) -> ClosedRange<Int>?)? = crossingDisplays ? { self.visibleTileRange(ofSpace: $0) } : nil
            return state.stepRibbon(by: action == .focusNext ? 1 : -1, linked: linkedRibbons,
                                    crossingDisplays: visibleTiles) ? .applied : .unchanged
        case .action(let action):
            let sourceSpaceIndex = state.activeSpaceIndex
            guard state.apply(action, widthPresets: widthPresets) else { return .unchanged }
            if action == .moveWindowUpSpace {
                workspaceRestoration.compactEmptySpace(state: &state, at: sourceSpaceIndex)
            }
        case .remove(let id): state.removeFromCurrentSpace(windowID: id)
        case .share(let id, let index): state.share(windowID: id, toSpace: index)
        case .focus(let id): state.focus(windowID: id)
        case .moveMembership(let id, let sourceIndex, let destinationIndex):
            state.move(windowID: id, fromSpace: sourceIndex, toSpace: destinationIndex)
        case .shareMembership(let id, let sourceIndex, let destinationIndex):
            state.share(windowID: id, fromSpace: sourceIndex, toSpace: destinationIndex)
        case .removeMembership(let id, let sourceIndex):
            state.remove(windowID: id, fromSpace: sourceIndex)
        case .reorderWindow(let id, let index, let spaceIndex):
            state.reorderWindow(windowID: id, to: index, inSpace: spaceIndex)
        case .focusInSpace(let id, let spaceIndex):
            state.focus(windowID: id, inSpace: spaceIndex)
        case .tiles(let tileChange):
            switch applyTileChange(tileChange) {
            case .applied: return .applied
            case .refused: return .refused
            case .unchanged:
                guard let action = tileChange.actionPastTileEdge else { return .unchanged }
                let crossing = applyToState(.action(action), crossingDisplays: false)
                if crossing == .applied {
                    diagnostics.record("tile_edge_crossed", details: [
                        "operation": tileChange.diagnosticName,
                        "action": String(describing: action)
                    ])
                }
                return crossing
            }
        case .windowRemoval, .refresh, .preferences, .observedFocus, .contestedWindowsFollowPointer: break
        }
        return .applied
    }

    private func prepareLayoutState(for change: Change) async -> Bool {
        guard change.policy == .preferences else { return true }
        let focusedWindowID = await windowSystem.focusedWindowIDOffMain()
        guard isManaging, !Task.isCancelled else { return false }
        let prepared: WorkspaceState?
        if case .observedFocus(let notificationWindowID) = change {
            prepared = prepareObservedFocus(
                state: state,
                notificationWindowID: notificationWindowID,
                focusedWindowID: focusedWindowID,
                focusedWindowDisplay: focusedWindowID.flatMap(managedDisplay(holdingWindow:))
            )
        } else {
            preferencesNeedLayout = true
            prepared = change.policy.prepare(state: state, focusedWindowID: focusedWindowID,
                                             focusedWindowDisplay: focusedWindowID.flatMap(managedDisplay(holdingWindow:)))
        }
        guard let prepared else {
            if case .observedFocus = change {
                diagnostics.record("change_skipped", details: [
                    "operation": change.diagnosticName,
                    "reason": "focus_changed_before_layout"
                ])
            }
            return false
        }
        preferencesNeedLayout = true
        state = prepared
        return true
    }

    private func recordMotionPlan(change: Change, changeID: Int, previousState: WorkspaceState, hadPreview: Bool,
                                  motionStartCount: Int, reduceMotion: Bool, canSlide: Bool) {
        guard change.policy == .navigation, diagnostics.isEnabled else { return }
        let destinationID = state.focusedWindowID
        let observedFocus = windowSystem.lastObservedFocusedWindowID
        let membershipCount = destinationID.map { state.spaces.membershipCount(of: $0) } ?? 0
        diagnostics.record("navigation_motion_planned", details: [
            "changeID": String(changeID),
            "destinationFocusedWindowID": destinationID ?? "none",
            "destinationMembershipCount": String(membershipCount),
            "destinationParked": String(destinationID.map { windowSystem.isParked(windowID: $0) } ?? false),
            "destinationSpace": String(state.activeSpaceIndex + 1),
            "destinationSurface": state.diagnosticSurface,
            "destinationWasSystemFocused": String(destinationID != nil && destinationID == observedFocus),
            "hadGesturePreview": String(hadPreview),
            "motionStartWindowCount": String(motionStartCount),
            "observedFocusedWindowID": observedFocus ?? "none",
            "operation": change.diagnosticName,
            "previousFocusedWindowID": previousState.focusedWindowID ?? "none",
            "previousSpace": String(previousState.activeSpaceIndex + 1),
            "previousSurface": previousState.diagnosticSurface,
            "reduceMotion": String(reduceMotion),
            "slideEnabled": String(canSlide)
        ].merging(pointerDetails()) { current, _ in current })
    }

    private func finish(_ pendingChange: PendingChange, outcome: LayoutOutcome) -> Bool {
        let change = pendingChange.change
        let failureReason: String
        switch outcome {
        case .completed:
            if let focusedWindowID = state.focusedWindowID { focusHistory.record(windowID: focusedWindowID) }
            let cost = [
                "appCallsOnMain": String(MainThreadActivity.takeAppCallCount())
            ].merging(windowSystem.takeParkingStatistics()) { current, _ in current }
            if let successorID = activeChange?.supersededBy {
                endActiveChange(.superseded, reason: "slide_cut_short", successorID: successorID, details: cost)
            } else {
                let trace = closeTrace(activeChange?.trace ?? pendingChange.trace, changeID: pendingChange.id,
                                       operation: change.diagnosticName, outcome: "completed")
                activeChange = nil
                diagnostics.record("change_completed", details: [
                    "changeID": String(pendingChange.id),
                    "operation": change.diagnosticName
                ].merging(cost) { current, _ in current }.merging(trace) { current, _ in current })
            }
            if recoveryInProgress && change == .refresh {
                recoveryInProgress = false
                automaticResumeAttempted = false
                diagnostics.record("automatic_resume_succeeded")
            }
            workspaceRestoration.endTransition()
            setAsideApplicationsLeftBehind()
            return true
        case .targetUnavailable(let windowID, let reason):
            endActiveChange(.failed, reason: "focus_target_unavailable")
            if dropUnavailableWindow(windowID, reason: reason, detectedBy: "focus")
                || !windows.contains(where: { $0.id == windowID }) { return true }
            failureReason = "focus_target_unavailable"
        case .failed(let reason):
            endActiveChange(.failed, reason: reason)
            failureReason = reason
        case .interrupted:
            failureReason = "layout_stopped_unexpectedly"
            endActiveChange(.interrupted, reason: failureReason)
        }
        workspaceRestoration.rollBack(state: &state, windowIDs: windows.map(\.id),
                                      trackedWindowIDs: windowSystem.trackedWindowIDs)
        stop(reason: failureReason, automatic: true, details: ["operation": change.diagnosticName])
        return false
    }

    func endActiveChange(_ outcome: ChangeEnd, reason: String, successorID: Int? = nil,
                         details: [String: String] = [:]) {
        guard let ended = activeChange else { return }
        activeChange = nil
        recordChangeEnded(id: ended.id, operation: ended.operation, outcome: outcome, reason: reason,
                          trace: ended.trace, successorID: successorID, details: details)
    }

    func cancelChanges(reason: String) {
        let dropped = changes.cancel()
        endActiveChange(.interrupted, reason: reason)
        for pending in dropped {
            recordChangeEnded(id: pending.id, operation: pending.change.diagnosticName, outcome: .cancelled,
                              reason: reason, trace: pending.trace)
        }
    }

    private func recordChangeEnded(id: Int, operation: String, outcome: ChangeEnd, reason: String,
                                   trace: ChangeTrace, successorID: Int? = nil, details: [String: String] = [:]) {
        var context = details
        context["changeID"] = String(id)
        context["operation"] = operation
        context["outcome"] = outcome.rawValue
        context["reason"] = reason
        if let successorID { context["successorChangeID"] = String(successorID) }
        context.merge(closeTrace(trace, changeID: id, operation: operation, outcome: outcome.rawValue)) { current, _ in
            current
        }
        diagnostics.record("change_ended", details: context)
    }

    func stampTrace(_ changeID: Int?, _ stamp: (inout ChangeTrace) -> Void) {
        guard let changeID, var active = activeChange, active.id == changeID else { return }
        stamp(&active.trace)
        activeChange = active
    }

    private func closeTrace(_ trace: ChangeTrace, changeID: Int, operation: String,
                            outcome: String) -> [String: String] {
        var trace = trace
        trace.ended = ChangeTrace.now
        changeTraceSink?(EndedChangeTrace(changeID: changeID, operation: operation, outcome: outcome, trace: trace))
        return trace.details
    }
}
