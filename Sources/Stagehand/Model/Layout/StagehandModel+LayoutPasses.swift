import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func runLayoutPasses(_ context: LayoutContext, _ layout: inout LayoutPass) async -> LayoutOutcome? {
        let maximumPass = state.currentSpace.windowIDs.count
        for pass in 0...maximumPass {
            guard await preferenceFocusStillMatches(context.request) else { return .completed }
            guard isManaging, !Task.isCancelled else {
                if let token = context.token { focusGate.cancelTransfer(token: token) }
                return .interrupted
            }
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
        let unparkedToRead = visible.compactMap { placement -> String? in
            var preparedFrame = placement.frame
            if let start = slideStarts?[placement.windowID] { preparedFrame.origin.x = start.minX }
            if pass > 0, layout.acceptedFrames[placement.windowID] == preparedFrame { return nil }
            guard !windowSystem.isParked(windowID: placement.windowID),
                  context.slideFrom?[placement.windowID] == nil else { return nil }
            return placement.windowID
        }
        let currentFrames: [String: CGRect]
        if unparkedToRead.isEmpty {
            currentFrames = [:]
        } else {
            currentFrames = await windowSystem.framesOffMain(unparkedToRead)
            guard confirmHomeDesktop() else { return .ended(.interrupted) }
            guard isManaging, !Task.isCancelled else {
                if let token = context.token { focusGate.cancelTransfer(token: token) }
                return .ended(.interrupted)
            }
        }
        writeFrames(of: visible, slideStarts: slideStarts, currentFrames: currentFrames,
                    pass: pass, context, &layout)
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
                to: placements.framesByWindowID,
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

    private func writeFrames(of visible: [WindowPlacement], slideStarts: [String: CGRect]?,
                             currentFrames: [String: CGRect], pass: Int,
                             _ context: LayoutContext, _ layout: inout LayoutPass) {
        for placement in visible.sorted(by: { !$0.isFocused && $1.isFocused }) {
            var preparedFrame = placement.frame
            if let start = slideStarts?[placement.windowID] { preparedFrame.origin.x = start.minX }
            if pass > 0, layout.acceptedFrames[placement.windowID] == preparedFrame { continue }
            let current = windowSystem.isParked(windowID: placement.windowID)
                ? nil : context.slideFrom?[placement.windowID] ?? currentFrames[placement.windowID]
            if let current, framesMatch(observed: current, target: preparedFrame) {
                layout.acceptedFrames[placement.windowID] = current
                noteAppliedFrame(current, windowID: placement.windowID)
                continue
            }
            let (frameWritten, actualFrame) = writeLayoutFrame(preparedFrame, windowID: placement.windowID)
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
            windowSystem.raiseWithoutActivating(windowID: record.id)
            let shownIDs = Set(layout.placements.filter(\.isVisible).map(\.windowID)).subtracting(layout.heldElsewhere)
            let frames = layout.placements.framesByWindowID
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

    private func readBackFrames(of visible: [WindowPlacement], _ context: LayoutContext,
                                _ layout: LayoutPass) async -> [String: CGRect]? {
        guard context.slideFrom == nil else { return layout.acceptedFrames }
        let actualFrames = await windowSystem.framesOffMain(visible.map(\.windowID))
        guard confirmHomeDesktop() else { return nil }
        guard isManaging, !Task.isCancelled else {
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

    func writeLayoutFrame(_ target: CGRect, windowID: String) -> (written: Bool, actual: CGRect?) {
        let written = MainThreadActivity.during("layout frame write") {
            windowSystem.setFrame(windowID: windowID, frame: target)
        }
        let actual: CGRect? = written ? target : MainThreadActivity.during("layout refused write readback") {
            windowSystem.frame(windowID: windowID)
        }
        return (written, actual)
    }
}
