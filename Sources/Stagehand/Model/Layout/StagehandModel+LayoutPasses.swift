import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    // Read accepted sizes after focus, then repack and center app-constrained windows.
    // Repacking may reveal another window. Bound this by the number of windows;
    // the input gate's deadline also applies to the whole transition.
    func runLayoutPasses(_ context: LayoutContext, _ layout: inout LayoutPass) async -> LayoutOutcome? {
        let maximumPass = state.currentSpace.windowIDs.count
        for pass in 0...maximumPass {
            guard preferenceFocusStillMatches(context.request) else { return .completed }
            switch await runLayoutPass(pass, maximumPass: maximumPass, context, &layout) {
            case .repeatPass: continue
            case .settled: return nil
            case .ended(let outcome): return outcome
            }
        }
        return nil
    }

    private func runLayoutPass(_ pass: Int, maximumPass: Int, _ context: LayoutContext,
                               _ layout: inout LayoutPass) async -> LayoutPassResult {
        let (visible, slideStarts) = planPass(pass, context, &layout)
        writeFrames(of: visible, slideStarts: slideStarts, pass: pass, context, &layout)
        guard let focusedID = state.focusedWindowID,
              let record = windows.first(where: { $0.id == focusedID }) else {
            guard context.request == .navigation else { return .ended(.completed) }
            let focus = await takeKeyboardForEmptySpace(on: context.availableFrame, token: context.token,
                                                        changeID: context.changeID)
            guard focus == .completed else { return .ended(focus) }
            layout.destinationPID = ProcessInfo.processInfo.processIdentifier
            return .settled
        }
        if let outcome = await revealAndFocus(record, pass: pass, context, &layout) { return .ended(outcome) }
        guard let actualFrames = await readBackFrames(of: visible, context, layout) else {
            return .ended(.interrupted)
        }
        let constrained = learnConstraints(of: visible, actualFrames: actualFrames, pass: pass, context, &layout)
        widenTilesToLearnedMinimums(holding: visible.map(\.windowID), availableWidth: context.availableFrame.width)
        guard constrained else { return .settled }
        guard pass < maximumPass else { return .ended(failUnstableConstraints(pass: pass, context, layout)) }
        return .repeatPass
    }

    private func planPass(_ pass: Int, _ context: LayoutContext,
                          _ layout: inout LayoutPass) -> (visible: [WindowPlacement], slideStarts: [String: CGRect]?) {
        let placements = restingOffSharedEdges(
            WindowLayout.placements(for: state.currentSpace, availableFrame: context.availableFrame,
                                    tileGap: gap, paneGap: paneGap,
                                    observedWidths: layout.observedWidths, preferredHeights: preferredHeights,
                                    observedHeights: layout.observedHeights,
                                    minimumWidths: learnedMinimumWidths,
                                    minimumHeights: learnedMinimumHeights),
            displayFrame: context.display.frame, sharedEdges: context.sharedEdges)
        layout.placements = placements
        var slideStarts = context.slideFrom
        if let slideFrom = context.slideFrom, !context.sharedEdges.isEmpty {
            let slide = sharedEdgeSafeSlide(
                from: slideFrom,
                to: Dictionary(placements.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { first, _ in first }),
                displayFrame: context.display.frame,
                sharedEdges: context.sharedEdges
            )
            slideStarts = slide.from
            if pass == 0 { layout.snappedBeforeMotion = slide.snappedWindowIDs }
        }
        if pass == 0 {
            layout.heldElsewhere = holdContestedWindows(on: context.display, placements: placements,
                                                        slideFrom: context.slideFrom,
                                                        slideStarts: slideStarts, in: context.arrangement)
        }
        let heldElsewhere = layout.heldElsewhere
        let visible = placements.filter {
            !heldElsewhere.contains($0.windowID)
                && ($0.isVisible || context.slideFrom?[$0.windowID]?.intersects(context.availableFrame) == true)
        }
        return (visible, slideStarts)
    }

    private func writeFrames(of visible: [WindowPlacement], slideStarts: [String: CGRect]?, pass: Int,
                             _ context: LayoutContext, _ layout: inout LayoutPass) {
        // Position neighbors first. Raising the focused real window last keeps clamped neighbors behind it.
        for placement in visible.sorted(by: { !$0.isFocused && $1.isFocused }) {
            // A correction pass only writes windows whose geometry actually changed.
            var preparedFrame = placement.frame
            if let start = slideStarts?[placement.windowID] { preparedFrame.origin.x = start.minX }
            if pass > 0, layout.acceptedFrames[placement.windowID] == preparedFrame { continue }
            // A sliding window is where the slide starts: a frame Stagehand wrote and
            // verified or the last scan read. Only a window without one is read now.
            // A parked window is always written; its logical frame is not its position.
            let current = windowSystem.isParked(windowID: placement.windowID)
                ? nil : context.slideFrom?[placement.windowID] ?? MainThreadActivity.during("layout current frame read") {
                    windowSystem.frame(windowID: placement.windowID)
                }
            if let current, framesMatch(observed: current, target: preparedFrame) {
                layout.acceptedFrames[placement.windowID] = current
                noteAppliedFrame(current, windowID: placement.windowID)
                continue
            }
            let frameWritten = MainThreadActivity.during("layout frame write") {
                windowSystem.setFrame(windowID: placement.windowID, frame: preparedFrame)
            }
            // setFrame verified an accepted write to within a point; read back a refusal.
            let actualFrame: CGRect? = frameWritten ? preparedFrame
                : MainThreadActivity.during("layout refused write readback") { windowSystem.frame(windowID: placement.windowID) }
            if let actualFrame { layout.acceptedFrames[placement.windowID] = actualFrame }
            if !frameWritten, placement.isFocused {
                recordWindowGeometry(
                    event: "frame_write_constrained",
                    windowID: placement.windowID,
                    requestedFrame: preparedFrame,
                    actualFrame: actualFrame,
                    details: ["pass": String(pass + 1)]
                )
            }
            noteAppliedFrame(actualFrame, windowID: placement.windowID)
        }
    }

    private func revealAndFocus(_ record: WindowRecord, pass: Int, _ context: LayoutContext,
                                _ layout: inout LayoutPass) async -> LayoutOutcome? {
        lastLayoutMilliseconds = context.layoutStart.duration(to: .now).wholeMilliseconds
        if context.request == .navigation { emptySpace.release() }
        guard context.slideFrom == nil else { return nil }
        if context.request == .navigation, pass == 0 {
            // Show the destination at once: raise it and clear the outgoing
            // windows before the slow part, the app's activation. Waiting
            // for activation kept the old space on screen until it finished.
            windowSystem.raiseWithoutActivating(windowID: record.id)
            let shownIDs = Set(layout.placements.filter(\.isVisible).map(\.windowID)).subtracting(layout.heldElsewhere)
            let frames = Dictionary(layout.placements.map { ($0.windowID, $0.frame) },
                                    uniquingKeysWith: { first, _ in first })
            if let outcome = await parkWindowsOutsideLayout(keeping: shownIDs, layoutFrames: frames) {
                return outcome
            }
        }
        let focus = await focusManagedWindow(record, token: context.token, request: context.request,
                                             operation: context.operation, changeID: context.changeID)
        guard focus == .completed else { return focus }
        layout.destinationPID = record.pid
        return nil
    }

    // A slide's windows were matched or written just above. A space
    // switch reads back after activation, when an app may have resized.
    private func readBackFrames(of visible: [WindowPlacement], _ context: LayoutContext,
                                _ layout: LayoutPass) async -> [String: CGRect]? {
        guard context.slideFrom == nil else { return layout.acceptedFrames }
        let actualFrames = await windowSystem.framesOffMain(visible.map(\.windowID))
        guard desktopScope.refresh() == .home else {
            nativeDesktopChanged()
            return nil
        }
        guard isRunning, !isSuspended, !Task.isCancelled else {
            if let token = context.token { focusGate.cancelTransfer(token: token) }
            return nil
        }
        return actualFrames
    }

    private func learnConstraints(of visible: [WindowPlacement], actualFrames: [String: CGRect], pass: Int,
                                  _ context: LayoutContext, _ layout: inout LayoutPass) -> Bool {
        var constrained = false
        for placement in visible {
            guard let actual = actualFrames[placement.windowID] else { continue }
            layout.acceptedFrames[placement.windowID] = actual
            var constrainedAxes: [String] = []
            if actual.width.isFinite, actual.width > 0,
               abs(actual.width - placement.frame.width) > 1 {
                layout.observedWidths[placement.windowID] = actual.width
                if let tile = state.currentSpace.tileIndex(of: placement.windowID),
                   !state.currentSpace.tiles[tile].isMultiPane {
                    state.setWidthFraction(actual.width / context.availableFrame.width, for: placement.windowID)
                }
                constrained = true
                constrainedAxes.append("width")
            }
            if actual.height.isFinite, actual.height > 0,
               abs(actual.height - placement.frame.height) > 1 {
                layout.observedHeights[placement.windowID] = actual.height
                constrained = true
                constrainedAxes.append("height")
            }
            noteLayoutSize(windowID: placement.windowID, requested: placement.frame.size,
                           actual: actual.size)
            if !constrainedAxes.isEmpty {
                layout.constraintObservations.append(LayoutPass.ConstraintObservation(
                    pass: pass + 1,
                    windowID: placement.windowID,
                    requested: placement.frame,
                    actual: actual,
                    axes: constrainedAxes.joined(separator: ",")
                ))
            }
        }
        return constrained
    }

    private func failUnstableConstraints(pass: Int, _ context: LayoutContext, _ layout: LayoutPass) -> LayoutOutcome {
        if let token = context.token { focusGate.cancelTransfer(token: token) }
        warning = "Window sizes kept changing. Stagehand paused and restored your windows."
        for observation in layout.constraintObservations {
            recordWindowGeometry(
                event: "window_size_constraint_observed",
                windowID: observation.windowID,
                requestedFrame: observation.requested,
                actualFrame: observation.actual,
                details: [
                    "constraintAxes": observation.axes,
                    "pass": String(observation.pass)
                ]
            )
        }
        return failLayout("window_size_constraints_unstable", details: [
            "constraintObservationCount": String(layout.constraintObservations.count),
            "layoutPasses": String(pass + 1)
        ])
    }
}
