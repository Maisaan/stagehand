import AppKit
import StagehandCore
import StagehandPlatform

/// Live trackpad preview and its handoff to navigation.
extension StagehandModel {
    /// Forgets the live gesture. Callers decide separately whether to cancel ribbon
    /// motion, clear presentation frames, or cancel the recognizer's sequence.
    func resetGestureTracking() {
        gestureBase = nil
        gestureAxis = nil
        gesturePrepared.removeAll()
        gestureUnwritable.removeAll()
    }

    /// Whether the left button is held and, if so, whether it carries a drag-and-drop.
    func pointerDetails() -> [String: String] {
        let held = pointer.isButtonDown
        return ["pointerHeld": String(held), "dragAndDrop": String(held && pointer.isDragAndDrop),
                "dockControlEventsWithheld": String(InputController.withheldDockControlEventCount()),
                "appInputPassed": InputController.appInputLeakSummary()]
    }

    func handleGesture(_ event: GestureNavigationEvent) {
        if traceGestures {
            switch event {
            case .changed: break
            default:
                NSLog("[DEBUG-gesture] delivered %@ running=%d suspended=%d worker=%d axis=%@", String(describing: event),
                      isRunning, isSuspended, changes.isProcessing, String(describing: gestureAxis))
            }
        }
        guard isManaging else { return }
        switch event {
        case .began(let axis, let displacement, let mode):
            guard desktopScope.refresh() == .home else { return }
            lastGestureID += 1
            if pointerHoldsAWindow() {
                // The release then finds no axis and does nothing; log the swipe here.
                recordGestureIgnoredForPointer(displacement: displacement, recognizerAction: nil)
                return
            }
            gestureAxis = axis
            if mode == .plain, !changes.isProcessing, axis == .horizontal,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let frames = navigationFrames()
                ribbonMotion.cancel()
                let arrangement = displayArrangement
                let display = focusedDisplay(in: arrangement)
                let sharedEdges = display.map { arrangement.sharedEdges(of: $0.id) } ?? []
                gestureBase = frames
                // A window resting across a shared edge is parked; it is not on screen to move.
                presentationFrames = frames.filter { id, frame in
                    frame.intersects(display?.visibleFrame ?? .zero) && (id == state.focusedWindowID
                        || !isBeyondSharedEdge(frame, displayFrame: display?.frame ?? .zero, sharedEdges: sharedEdges))
                }
                gesturePrepared = Set(presentationFrames?.keys.map { $0 } ?? [])
                gestureUnwritable = windowsOnlyOnOtherDisplays(in: arrangement)
                gestureSharedEdgeSnaps.removeAll()
                prepareMotionWrites(from: presentationFrames ?? [:], on: display)
                if diagnostics.isEnabled {
                    // The last observed focus, not a new read: a focus read is an
                    // Accessibility call to the app the gesture is leaving.
                    diagnostics.record("gesture_motion_started", details: [
                        "focusedWindowID": state.focusedWindowID ?? "none",
                        "gestureID": String(lastGestureID),
                        "observedFocusedWindowID": windowSystem.lastObservedFocusedWindowID ?? "none",
                        "preparedWindowCount": String(gesturePrepared.count),
                        "trackedWindowCount": String(frames.count)
                    ].merging(pointerDetails()) { current, _ in current })
                }
                overlays.updateBorder(frame: .zero, visible: false)
                previewGesture(displacement: displacement)
            }
        case .changed(let displacement, _):
            previewGesture(displacement: displacement)
        case .ended(let displacement, let velocity, let action, let mode):
            guard let gestureAxis else { return }
            finishGesture(axis: gestureAxis, displacement: displacement,
                          velocity: velocity, recognizerAction: action, mode: mode)
        case .cancelled:
            gestureAxis = nil
            restoreGesturePreview()
        }
    }

    /// A held button that is not carrying a drag-and-drop is moving or resizing a window,
    /// or selecting. A swipe then would slide windows under that drag, so it is ignored.
    /// Before this, such a swipe switched windows and the slide stopped on its first frame.
    func pointerHoldsAWindow() -> Bool {
        pointer.isButtonDown && !pointer.isDragAndDrop
    }

    private func recordGestureIgnoredForPointer(displacement: Double, recognizerAction: NavigationAction?) {
        guard diagnostics.isEnabled else { return }
        diagnostics.record("gesture_ignored_for_pointer", details: [
            "displacement": String(displacement),
            "focusedWindowID": state.focusedWindowID ?? "none",
            "gestureID": String(lastGestureID),
            "recognizerAction": recognizerAction.map { String(describing: $0) } ?? "none"
        ].merging(pointerDetails()) { current, _ in current }
            .merging(pointer.dropDetectionDetails) { current, _ in current })
    }

    func finishGesture(axis: GestureAxis, displacement: Double, velocity: Double,
                               recognizerAction: NavigationAction?, mode: GestureMode) {
        if pointerHoldsAWindow() {
            // Also a swipe whose fingers pressed the pad before release: before, it switched.
            gestureAxis = nil
            recordGestureIgnoredForPointer(displacement: displacement, recognizerAction: recognizerAction)
            restoreGesturePreview()
            return
        }
        let resolvedAction: NavigationAction?
        if mode == .plain, axis == .horizontal, let gestureBase, let availableFrame {
            resolvedAction = RibbonMotion.horizontalCompletionAction(
                state: state,
                from: gestureBase,
                availableFrame: availableFrame,
                gap: gap,
                paneGap: paneGap,
                displacement: displacement,
                velocity: velocity,
                linkedRibbons: linkedRibbons,
                configuration: ribbonAnimationConfiguration
            )
        } else {
            resolvedAction = recognizerAction
        }
        let gestureID = lastGestureID
        let blocked = mode == .plain && resolvedAction.map { !wouldChangeState($0) } == true
        if diagnostics.isEnabled {
            // Recorded after the action this release resolves to has been queued, so
            // the log analyzer pairs the swipe with its own action.
            let logicalFocus = state.focusedWindowID ?? "none"
            let surface = state.diagnosticSurface
            let pointerAtRelease = pointerDetails()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.diagnostics.record("gesture_motion_resolved", details: [
                    "axis": String(describing: axis),
                    "displacement": String(displacement),
                    "focusedWindowID": logicalFocus,
                    "gestureID": String(gestureID),
                    "mode": String(describing: mode),
                    "originSurface": surface,
                    "observedFocusedWindowID": self.windowSystem.lastObservedFocusedWindowID ?? "none",
                    "resolvedAction": resolvedAction.map { String(describing: $0) } ?? "none",
                    "resolution": resolvedAction == nil ? "noAction" : (blocked ? "unchanged" : "navigate"),
                    "velocity": String(velocity)
                ].merging(pointerAtRelease) { current, _ in current })
            }
        }
        gestureAxis = nil
        if mode == .shortcut {
            if let resolvedAction { navigate(resolvedAction, gestureID: gestureID) }
            return
        }
        if let resolvedAction {
            guard !blocked else {
                restoreGesturePreview()
                return
            }
            gestureBase = nil
            gesturePrepared.removeAll()
            navigate(resolvedAction, gestureID: gestureID)
        } else {
            restoreGesturePreview()
        }
    }

    func previewGesture(displacement: Double) {
        let arrangement = displayArrangement
        guard let base = gestureBase, let display = focusedDisplay(in: arrangement), gestureAxis == .horizontal,
              !changes.isProcessing, displacement.isFinite else { return }
        let sharedEdges = arrangement.sharedEdges(of: display.id)
        ribbonMotion.follow(on: display.number, frames: { [weak self] in
            guard let self, self.gestureBase != nil, self.desktopScope.relation == .home else { return [:] }
            return self.gesturePreviewFrames(
                from: base,
                on: display,
                sharedEdges: sharedEdges,
                displacement: displacement
            )
        }, update: { [weak self] in self?.applyMotionFrames($0) })
    }

    func gesturePreviewFrames(from base: [String: CGRect], on display: Display, sharedEdges: Set<WindowParkingSide>,
                                      displacement: Double) -> [String: CGRect] {
        if let cache = gesturePreviewCache, cache.displacement == displacement {
            presentationFrames = cache.frames
            return cache.frames
        }
        var complete = true
        let availableFrame = display.visibleFrame
        var preview = RibbonMotion.dragFrames(state: state, from: base, availableFrame: availableFrame,
                                              gap: gap, paneGap: paneGap, displacement: displacement,
                                              configuration: ribbonAnimationConfiguration)
        if !sharedEdges.isEmpty {
            let slide = sharedEdgeSafeSlide(from: base, to: preview, displayFrame: display.frame, sharedEdges: sharedEdges)
            preview = slide.to
            if !slide.snappedWindowIDs.isSubset(of: gestureSharedEdgeSnaps) {
                gestureSharedEdgeSnaps.formUnion(slide.snappedWindowIDs)
                diagnostics.record("shared_edge_motion_snapped", details: [
                    "operation": "gesture.preview",
                    "windowCount": String(gestureSharedEdgeSnaps.count)
                ])
            }
        }
        var frames: [String: CGRect] = [:]
        for (id, shifted) in preview {
            let prepared = gesturePrepared.contains(id)
            guard prepared || (shifted.intersects(availableFrame)
                               && !isBeyondSharedEdge(shifted, displayFrame: display.frame, sharedEdges: sharedEdges)),
                  !gestureUnwritable.contains(id) else { continue }
            if !prepared {
                switch prepareGestureWindow(id, at: shifted, base: base, displacement: displacement) {
                case .prepared: break
                case .retryNextTick:
                    complete = false
                    continue
                case .unwritable:
                    continue
                }
            }
            frames[id] = shifted
        }
        presentationFrames = frames
        gesturePreviewCache = complete ? (displacement, frames) : nil
        return frames
    }

    private enum GestureWindowPreparation {
        case prepared
        case retryNextTick
        case unwritable
    }

    private func prepareGestureWindow(_ id: String, at shifted: CGRect, base: [String: CGRect],
                                      displacement: Double) -> GestureWindowPreparation {
        let parkedBefore = diagnostics.isEnabled ? windowSystem.isParked(windowID: id) : false
        let frameWritten = windowSystem.setFrame(windowID: id, frame: shifted)
        let refusedFrame = frameWritten ? nil : windowSystem.observedFrame(windowID: id)
        if diagnostics.isEnabled {
            // The frame the gesture started from, and the written frame, which
            // setFrame verified to within a point. Only a refused write is read back.
            recordWindowGeometry(
                event: "gesture_window_frame_applied",
                windowID: id,
                requestedFrame: shifted,
                beforeFrame: base[id],
                actualFrame: frameWritten ? shifted : refusedFrame,
                details: [
                    "displacement": String(displacement),
                    "frameWriteAccepted": String(frameWritten),
                    "gestureID": String(lastGestureID),
                    "isLogicalFocused": String(state.focusedWindowID == id),
                    "membershipCount": String(state.spaces.membershipCount(of: id)),
                    "parkedAfter": String(windowSystem.isParked(windowID: id)),
                    "parkedBefore": String(parkedBefore)
                ]
            )
        }
        guard frameWritten else {
            // Retry this window's first move on the next tick, unless it cannot be
            // read: it is closing or its app is not answering, and each try would be
            // another main-thread round trip to that app.
            if refusedFrame == nil {
                gestureUnwritable.insert(id)
                return .unwritable
            }
            return .retryNextTick
        }
        gesturePrepared.insert(id)
        // setFrame verified the position to within a point; no readback.
        motionWrittenPositions[id] = RibbonMotion.pixelAligned(
            shifted.origin,
            backingScaleFactor: motionBackingScaleFactor
        )
        return .prepared
    }

    func restoreGesturePreview() {
        guard let base = gestureBase, let availableFrame else { return }
        let starts = presentationFrames ?? [:]
        let targets = base.filter { gesturePrepared.contains($0.key) }
        gestureBase = nil
        presentationFrames = nil
        gesturePrepared.removeAll()
        let visibleIDs = Set(base.filter { $0.value.intersects(availableFrame) }.keys)
        let gestureID = lastGestureID
        Task { [weak self] in
            guard let self else { return }
            let completed = await self.settleRibbon(
                from: starts,
                to: targets,
                visibleIDs: visibleIDs,
                operation: "gesture.preview.restore",
                gestureID: gestureID
            )
            guard completed else { return }
            if let focused = self.state.focusedWindowID,
               let frame = targets[focused] ?? self.windowSystem.frame(windowID: focused) {
                self.updateFocusBorder(windowID: focused, frame: frame)
            }
            self.scheduleRefresh()
        }
    }
}
