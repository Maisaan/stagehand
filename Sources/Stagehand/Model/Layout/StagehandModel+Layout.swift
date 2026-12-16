import AppKit
import StagehandCore
import StagehandPlatform

/// The change queue and the layout, focus, parking, and ribbon motion of each change.
extension StagehandModel {
    func failLayout(_ reason: String, details: [String: String] = [:]) -> LayoutOutcome {
        var context = workspaceDetails()
        context["reason"] = reason
        context.merge(details) { _, new in new }
        diagnostics.record("layout_failed", details: context)
        return .failed(reason: reason)
    }

    func applyLayout(token: UInt64?, request: LayoutRequestPolicy, operation: String,
                             slideFrom: [String: CGRect]? = nil,
                             focusAlongsideSlide: Bool = false) async -> LayoutOutcome {
        let layoutStart = ContinuousClock.now
        // Read before any await: work that outlives the change keeps its own ID.
        let changeID = activeChange?.id
        guard desktopScope.refresh() == .home else {
            nativeDesktopChanged()
            return .interrupted
        }
        let arrangement = displayArrangement
        guard let display = focusedDisplay(in: arrangement) else {
            if let token { focusGate.cancelTransfer(token: token) }
            return failLayout("display_frame_unavailable")
        }
        let availableFrame = display.visibleFrame
        let sharedEdges = arrangement.sharedEdges(of: display.id)
        var snappedBeforeMotion: Set<String> = []
        var heldElsewhere: Set<String> = []
        // Native frame setters and focus confirmation are separate operations. Never
        // leave the old outline on screen or follow their intermediate notifications.
        isLayingOutWindows = true
        overlays.updateBorder(frame: .zero, visible: false)
        defer { isLayingOutWindows = false }
        var placements: [WindowPlacement] = []
        // Capture a new window's preferred height before the first managed size write.
        // Accepted constraints belong to this layout pass, not the saved preference.
        let knownIDs = Set(windows.map(\.id))
        preferredHeights = preferredHeights.filter { knownIDs.contains($0.key) }
        for window in windows where preferredHeights[window.id] == nil {
            preferredHeights[window.id] = MainThreadActivity.during("layout preferred height read") {
                windowSystem.frame(windowID: window.id)?.height
            } ?? window.frame.height
        }
        if !learnedMinimumWidths.isEmpty {
            learnedMinimumWidths = learnedMinimumWidths.filter { knownIDs.contains($0.key) }
        }
        if !learnedMinimumHeights.isEmpty {
            learnedMinimumHeights = learnedMinimumHeights.filter { knownIDs.contains($0.key) }
        }
        var observedWidths: [String: CGFloat] = [:]
        var observedHeights: [String: CGFloat] = [:]
        var acceptedFrames: [String: CGRect] = [:]
        var constraintObservations: [(pass: Int, windowID: String, requested: CGRect,
                                      actual: CGRect, axes: String)] = []
        var destinationPID: Int32?
        // Read accepted sizes after focus, then repack and center app-constrained windows.
        // Repacking may reveal another window. Bound this by the number of windows;
        // the input gate's deadline also applies to the whole transition.
        let maximumPass = state.currentSpace.windowIDs.count
        for pass in 0...maximumPass {
            guard preferenceFocusStillMatches(request) else { return .completed }
            placements = restingOffSharedEdges(
                WindowLayout.placements(for: state.currentSpace, availableFrame: availableFrame,
                                        tileGap: gap, paneGap: paneGap,
                                        observedWidths: observedWidths, preferredHeights: preferredHeights,
                                        observedHeights: observedHeights,
                                        minimumWidths: learnedMinimumWidths,
                                        minimumHeights: learnedMinimumHeights),
                displayFrame: display.frame, sharedEdges: sharedEdges)
            var slideStarts = slideFrom
            if let slideFrom, !sharedEdges.isEmpty {
                let slide = sharedEdgeSafeSlide(
                    from: slideFrom,
                    to: Dictionary(placements.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { first, _ in first }),
                    displayFrame: display.frame,
                    sharedEdges: sharedEdges
                )
                slideStarts = slide.from
                if pass == 0 { snappedBeforeMotion = slide.snappedWindowIDs }
            }
            if pass == 0 {
                heldElsewhere = holdContestedWindows(on: display, placements: placements, slideFrom: slideFrom,
                                                     slideStarts: slideStarts, in: arrangement)
            }
            let visible = placements.filter {
                !heldElsewhere.contains($0.windowID)
                    && ($0.isVisible || slideFrom?[$0.windowID]?.intersects(availableFrame) == true)
            }
            // Position neighbors first. Raising the focused real window last keeps clamped neighbors behind it.
            for placement in visible.sorted(by: { !$0.isFocused && $1.isFocused }) {
                // A correction pass only writes windows whose geometry actually changed.
                var preparedFrame = placement.frame
                if let start = slideStarts?[placement.windowID] { preparedFrame.origin.x = start.minX }
                if pass > 0, acceptedFrames[placement.windowID] == preparedFrame { continue }
                // A sliding window is where the slide starts: a frame Stagehand wrote and
                // verified or the last scan read. Only a window without one is read now.
                // A parked window is always written; its logical frame is not its position.
                let current = windowSystem.isParked(windowID: placement.windowID)
                    ? nil : slideFrom?[placement.windowID] ?? MainThreadActivity.during("layout current frame read") {
                        windowSystem.frame(windowID: placement.windowID)
                    }
                if let current, framesMatch(observed: current, target: preparedFrame) {
                    acceptedFrames[placement.windowID] = current
                    noteAppliedFrame(current, windowID: placement.windowID)
                    continue
                }
                let frameWritten = MainThreadActivity.during("layout frame write") {
                    windowSystem.setFrame(windowID: placement.windowID, frame: preparedFrame)
                }
                // setFrame verified an accepted write to within a point; read back a refusal.
                let actualFrame: CGRect? = frameWritten ? preparedFrame
                    : MainThreadActivity.during("layout refused write readback") { windowSystem.frame(windowID: placement.windowID) }
                if let actualFrame { acceptedFrames[placement.windowID] = actualFrame }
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
            if let focusedID = state.focusedWindowID,
               let record = windows.first(where: { $0.id == focusedID }) {
                lastLayoutMilliseconds = layoutStart.duration(to: .now).wholeMilliseconds
                if request == .navigation { emptySpace.release() }
                if slideFrom == nil {
                    if request == .navigation, pass == 0 {
                        // Show the destination at once: raise it and clear the outgoing
                        // windows before the slow part, the app's activation. Waiting
                        // for activation kept the old space on screen until it finished.
                        windowSystem.raiseWithoutActivating(windowID: record.id)
                        let shownIDs = Set(placements.filter(\.isVisible).map(\.windowID)).subtracting(heldElsewhere)
                        let frames = Dictionary(placements.map { ($0.windowID, $0.frame) },
                                                uniquingKeysWith: { first, _ in first })
                        switch await parkHiddenWindows(keeping: shownIDs, layoutFrames: frames) {
                        case .interrupted: return .interrupted
                        case .failed(let details): return failLayout("window_parking_failed", details: details)
                        case .completed: break
                        }
                    }
                    let focus = await focusManagedWindow(record, token: token, request: request, operation: operation,
                                                         changeID: changeID)
                    guard focus == .completed else { return focus }
                    destinationPID = record.pid
                }
                var constrained = false
                // A slide's windows were matched or written just above. A space
                // switch reads back after activation, when an app may have resized.
                let actualFrames: [String: CGRect]
                if slideFrom != nil {
                    actualFrames = acceptedFrames
                } else {
                    actualFrames = await windowSystem.framesOffMain(visible.map(\.windowID))
                    guard desktopScope.refresh() == .home else {
                        nativeDesktopChanged()
                        return .interrupted
                    }
                    guard isRunning, !isSuspended, !Task.isCancelled else {
                        if let token { focusGate.cancelTransfer(token: token) }
                        return .interrupted
                    }
                }
                for placement in visible {
                    guard let actual = actualFrames[placement.windowID] else { continue }
                    acceptedFrames[placement.windowID] = actual
                    var constrainedAxes: [String] = []
                    if actual.width.isFinite, actual.width > 0,
                       abs(actual.width - placement.frame.width) > 1 {
                        observedWidths[placement.windowID] = actual.width
                        if let tile = state.currentSpace.tileIndex(of: placement.windowID),
                           !state.currentSpace.tiles[tile].isMultiPane {
                            state.setWidthFraction(actual.width / availableFrame.width, for: placement.windowID)
                        }
                        constrained = true
                        constrainedAxes.append("width")
                    }
                    if actual.height.isFinite, actual.height > 0,
                       abs(actual.height - placement.frame.height) > 1 {
                        observedHeights[placement.windowID] = actual.height
                        constrained = true
                        constrainedAxes.append("height")
                    }
                    noteLayoutSize(windowID: placement.windowID, requested: placement.frame.size,
                                   actual: actual.size)
                    if !constrainedAxes.isEmpty {
                        constraintObservations.append((
                            pass: pass + 1,
                            windowID: placement.windowID,
                            requested: placement.frame,
                            actual: actual,
                            axes: constrainedAxes.joined(separator: ",")
                        ))
                    }
                }
                widenTilesToLearnedMinimums(holding: visible.map(\.windowID), availableWidth: availableFrame.width)
                if constrained {
                    guard pass < maximumPass else {
                        if let token { focusGate.cancelTransfer(token: token) }
                        warning = "Window sizes kept changing. Stagehand paused and restored your windows."
                        for observation in constraintObservations {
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
                            "constraintObservationCount": String(constraintObservations.count),
                            "layoutPasses": String(pass + 1)
                        ])
                    }
                    continue
                }
            } else {
                guard request == .navigation else { return .completed }
                let focus = await takeKeyboardForEmptySpace(on: availableFrame, token: token, changeID: changeID)
                guard focus == .completed else { return focus }
                destinationPID = ProcessInfo.processInfo.processIdentifier
            }
            break
        }
        let visibleIDs = Set(placements.filter(\.isVisible).map(\.windowID)).subtracting(heldElsewhere)
        let sliding = placements.filter {
            $0.isVisible || slideFrom?[$0.windowID]?.intersects(availableFrame) == true
        }
        let animatedWindowIDs = slideFrom == nil ? Set<String>() : Set(sliding.map(\.windowID))
        guard preferenceFocusStillMatches(request) else { return .completed }
        guard desktopScope.refresh() == .home else {
            nativeDesktopChanged()
            return .interrupted
        }
        let placementFrames = Dictionary(placements.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { first, _ in first })
        switch await parkHiddenWindows(keeping: visibleIDs.union(animatedWindowIDs), layoutFrames: placementFrames) {
        case .interrupted: return .interrupted
        case .failed(let details): return failLayout("window_parking_failed", details: details)
        case .completed: break
        }
        guard preferenceFocusStillMatches(request) else { return .completed }
        preferencesNeedLayout = false
        // The destination is known now; focus is confirmed only after the slide.
        if request == .navigation { overlays.showNavigation(state: state, windows: windows) }
        if slideFrom != nil {
            // Pass 0 left every sliding window at its accepted frame, and each placeholder at its start.
            let placeholderStarts = focusedDisplayPlaceholderFrames
            let starts = Dictionary(sliding.compactMap { placement in
                (heldElsewhere.contains(placement.windowID)
                    ? placeholderStarts[placement.windowID]
                    : acceptedFrames[placement.windowID] ?? MainThreadActivity.during("layout slide start read") {
                        windowSystem.frame(windowID: placement.windowID)
                    })
                    .map { (placement.windowID, $0) }
            }, uniquingKeysWith: { first, _ in first })
            let targets = Dictionary(sliding.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { first, _ in first })
            var slideFinished = false
            let translate = {
                let completed = await self.settleRibbon(
                    from: starts,
                    to: targets,
                    visibleIDs: visibleIDs,
                    operation: operation,
                    snappedBeforeMotion: snappedBeforeMotion,
                    changeID: changeID
                )
                if completed {
                    slideFinished = true
                    self.overlays.settleDesktopCards(state: self.state)
                    return RibbonTranslationOutcome.readyForFocus
                }
                guard self.isRunning, !self.isSuspended, !Task.isCancelled else {
                    return RibbonTranslationOutcome.failed
                }
                guard self.changes.count > 0 else { return RibbonTranslationOutcome.readyForFocus }
                guard let token else { return RibbonTranslationOutcome.superseded }
                return self.focusGate.cancelTransferIfEmpty(token: token)
                    ? RibbonTranslationOutcome.superseded : RibbonTranslationOutcome.readyForFocus
            }
            var focusOutcome = LayoutOutcome.completed
            let focus = {
                guard let focusedID = self.state.focusedWindowID,
                      let record = self.windows.first(where: { $0.id == focusedID }) else {
                    focusOutcome = self.failLayout("focus_target_missing")
                    return false
                }
                focusOutcome = await self.focusManagedWindow(
                    record, token: token, request: request, operation: operation, changeID: changeID
                )
                guard focusOutcome == .completed else { return false }
                destinationPID = record.pid
                return true
            }
            let focusConfirmed = {
                if request == .navigation {
                    self.overlays.showNavigation(state: self.state, windows: self.windows)
                }
            }
            let commitInput = {
                if let token, let destinationPID {
                    let release = self.focusGate.commitTransfer(token: token, processIdentifier: destinationPID)
                    self.stampTrace(changeID) { $0.heldInput = release }
                }
            }
            let revealBorder = {
                // The border follows the frames the slide was given: the start before
                // the motion, the target once it has settled.
                if let focused = self.state.focusedWindowID,
                   let frame = (slideFinished ? targets : starts)[focused] ?? self.windowSystem.frame(windowID: focused) {
                    self.updateFocusBorder(windowID: focused, frame: frame)
                } else {
                    self.focusBorder.hide()
                }
            }
            // Motion-first navigation activates the destination only as the slide
            // ends. Raise it now so it slides in on top instead of popping forward.
            if !focusAlongsideSlide, let focusedID = state.focusedWindowID {
                windowSystem.raiseWithoutActivating(windowID: focusedID)
            }
            let outcome = if focusAlongsideSlide {
                await runConcurrentNavigation(
                    revealBorderFirst: false,
                    translate: translate,
                    cancelTranslation: { self.ribbonMotion.cancel() },
                    focus: focus,
                    focusConfirmed: focusConfirmed,
                    commitInput: commitInput,
                    revealBorder: revealBorder
                )
            } else {
                await runMotionFirstNavigation(
                    translate: translate,
                    focus: focus,
                    focusConfirmed: focusConfirmed,
                    commitInput: commitInput,
                    revealBorder: revealBorder
                )
            }
            switch outcome {
            case .superseded:
                if let changeID, activeChange?.id == changeID { activeChange?.supersededBy = changes.first?.id }
                return .completed
            case .failed: return focusOutcome == .completed ? .interrupted : focusOutcome
            case .completed: break
            }
            if !focusAlongsideSlide, let focusedID = state.focusedWindowID {
                // An app can resize its window while activating. Correct it now that
                // the motion has ended: read once, and again only after a write.
                var frame = await windowSystem.framesOffMain([focusedID])[focusedID]
                guard desktopScope.refresh() == .home else {
                    nativeDesktopChanged()
                    return .interrupted
                }
                guard isRunning, !isSuspended, !Task.isCancelled else { return .interrupted }
                if let target = placements.first(where: { $0.windowID == focusedID })?.frame,
                   let actual = frame, !framesMatch(observed: actual, target: target) {
                    let written = MainThreadActivity.during("layout frame write") {
                        windowSystem.setFrame(windowID: focusedID, frame: target)
                    }
                    frame = written ? target : MainThreadActivity.during("layout refused write readback") {
                        windowSystem.frame(windowID: focusedID)
                    }
                }
                if let frame {
                    noteAppliedFrame(frame, windowID: focusedID)
                    updateFocusBorder(windowID: focusedID, frame: frame, raiseBorder: true)
                }
            }
            if token != nil, destinationPID != nil {
                try? await Task.sleep(for: .milliseconds(12))
                guard isRunning, !isSuspended, !Task.isCancelled else { return .interrupted }
            }
        } else {
            lastTransition = Date()
            if let token, let destinationPID {
                let release = focusGate.commitTransfer(token: token, processIdentifier: destinationPID)
                stampTrace(changeID) { $0.heldInput = release }
                // Posting to a process is asynchronous, not an OS delivery acknowledgement.
                try? await Task.sleep(for: .milliseconds(12))
                guard isRunning, !isSuspended, !Task.isCancelled else { return .interrupted }
            }
            if let focused = state.focusedWindowID {
                let frame = await windowSystem.framesOffMain([focused])[focused]
                guard desktopScope.refresh() == .home else {
                    nativeDesktopChanged()
                    return .interrupted
                }
                guard isRunning, !isSuspended, !Task.isCancelled else { return .interrupted }
                if let frame {
                    updateFocusBorder(windowID: focused, frame: frame, raiseBorder: true)
                } else {
                    focusBorder.hide()
                }
            } else {
                focusBorder.hide()
            }
        }
        let otherLayouts = otherDisplayLayouts(in: arrangement)
        layoutOtherDisplays(otherLayouts, besides: visibleIDs)
        settleContestedPlaceholders(on: display, placements: placements, heldElsewhere: heldElsewhere,
                                    otherLayouts: otherLayouts)
        overlays.setBorderColor(focusBorderColor)
        if request == .navigation { overlays.showNavigation(state: state, windows: windows) }
        else { overlays.updateNavigation(state: state, windows: windows) }
        overlays.settleDesktopCards(state: state)
        return .completed
    }

    /// Records a frame a layout wrote and verified, or accepted as matching.
    func noteAppliedFrame(_ frame: CGRect?, windowID: String) {
        lastAppliedFrames[windowID] = frame
        if let frame { knownFrames[windowID] = frame }
    }

    /// The frame Stagehand last wrote or scanned; a parked window's logical frame.
    /// Reads from the app only for a window it has never placed or scanned.
    func knownFrame(windowID: String) -> CGRect? {
        if windowSystem.isParked(windowID: windowID) { return windowSystem.frame(windowID: windowID) }
        return knownFrames[windowID] ?? windowSystem.frame(windowID: windowID)
    }

    func navigationFrames() -> [String: CGRect] {
        let arrangement = displayArrangement
        guard let display = focusedDisplay(in: arrangement) else { return [:] }
        let members = Set(state.currentSpace.windowIDs)
        let actual = Dictionary(windows.filter { members.contains($0.id) }.compactMap { window in
            knownFrame(windowID: window.id).map { (window.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let placements = restingOffSharedEdges(
            WindowLayout.placements(for: state.currentSpace, availableFrame: display.visibleFrame,
                                    tileGap: gap, paneGap: paneGap,
                                    observedWidths: actual.mapValues(\.width),
                                    observedHeights: actual.mapValues(\.height)),
            displayFrame: display.frame, sharedEdges: arrangement.sharedEdges(of: display.id))
        let shownAsPlaceholders = focusedDisplayPlaceholderFrames
        var frames = Dictionary(placements.map {
            ($0.windowID, $0.isVisible ? shownAsPlaceholders[$0.windowID] ?? actual[$0.windowID] ?? $0.frame : $0.frame)
        }, uniquingKeysWith: { first, _ in first })
        if ribbonMotion.isRunning { frames.merge(ribbonMotion.frames) { _, moving in moving } }
        if let presentationFrames { frames.merge(presentationFrames) { _, moving in moving } }
        return frames
    }

}
