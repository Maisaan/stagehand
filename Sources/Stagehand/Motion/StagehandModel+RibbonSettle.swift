import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func applyMotionFrames(_ frames: [String: CGRect]) {
        guard isManaging, desktopScope.relation == .home else {
            ribbonMotion.cancel()
            if isRunning { nativeDesktopChanged() }
            return
        }
        if gestureBase == nil, pointer.isButtonDown, !pointer.isDragAndDrop {
            // A real pointer interaction takes over from decorative settling. A
            // drag-and-drop moves no window, so a switch made during one keeps sliding.
            if diagnostics.isEnabled {
                // Logged because the slide then ends without ribbon_animation_completed.
                diagnostics.record("ribbon_motion_yielded_to_pointer", details: [
                    "focusedWindowID": state.focusedWindowID ?? "none"
                ].merging(pointerDetails()) { current, _ in current })
            }
            presentationFrames = ribbonMotion.frames
            ribbonMotion.cancel()
            scheduleRefresh()
            return
        }
        writeRibbonPositions(
            frames: movePlaceholders(in: frames),
            writtenPositions: &motionWrittenPositions,
            backingScaleFactor: motionBackingScaleFactor,
            setPosition: { windowSystem.setMotionPosition(windowID: $0, position: $1) }
        )
        // The border is a Stagehand overlay, so it can follow the destination at
        // display cadence without activating that app or disturbing ribbon motion.
        if gestureBase == nil,
           let focused = state.focusedWindowID,
           focusBorder.windowID == focused,
           var frame = frames[focused] {
            frame.origin = motionWrittenPositions[focused]
                ?? RibbonMotion.pixelAligned(frame.origin, backingScaleFactor: motionBackingScaleFactor)
            // Motion is horizontal, so the shape cannot change. An unresolved radius
            // would otherwise query WindowServer on every display tick.
            updateFocusBorder(windowID: focused, frame: frame, refreshShape: false)
        }
    }

    func settleRibbon(from: [String: CGRect], to: [String: CGRect], visibleIDs: Set<String>,
                              operation: String,
                              snappedBeforeMotion: Set<String> = [],
                              changeID: Int? = nil, gestureID: Int? = nil) async -> Bool {
        var trace: [String: String] = [:]
        if let changeID { trace["changeID"] = String(changeID) }
        if let gestureID { trace["gestureID"] = String(gestureID) }
        let arrangement = displayArrangement
        let display = focusedDisplay(in: arrangement)
        let slide = display.map {
            sharedEdgeSafeSlide(from: from, to: to, displayFrame: $0.frame, sharedEdges: arrangement.sharedEdges(of: $0.id))
        } ?? SharedEdgeSlide(from: from, to: to, snappedWindowIDs: [])
        let snapped = slide.snappedWindowIDs.union(snappedBeforeMotion)
        if !snapped.isEmpty {
            diagnostics.record("shared_edge_motion_snapped", details: [
                "operation": operation,
                "windowCount": String(snapped.count)
            ])
        }
        prepareMotionWrites(from: slide.from, on: display)
        var animationConfiguration = ribbonAnimationConfiguration
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { animationConfiguration.duration = 0 }
        // A follow this settle replaces ends inside animate(), after the reset below.
        settleStart = SettleStart(operation: operation, changeID: changeID,
                                  writesBefore: windowSystem.motionWriteSummary(reset: false))
        _ = windowSystem.motionWriteStatistics(reset: true, focusedWindowID: nil)
        diagnostics.record("ribbon_animation_started", details: [
            "curve": animationConfiguration.curve.diagnosticDescription,
            "durationMilliseconds": String(Int((animationConfiguration.duration(from: slide.from, to: slide.to) * 1_000).rounded())),
            "focusedWindowID": state.focusedWindowID ?? "none",
            "operation": operation,
            "windowCount": String(to.count)
        ].merging(trace) { current, _ in current })
        let animationStart = ProcessInfo.processInfo.systemUptime
        stampTrace(changeID) { $0.motionScheduled = $0.motionScheduled ?? animationStart }
        let destinationID = state.focusedWindowID
        let completed = await ribbonMotion.animate(
            on: display?.number,
            from: slide.from,
            to: slide.to,
            configuration: animationConfiguration,
            update: { [weak self] in self?.applyMotionFrames($0) }
        )
        let motionEnded = ChangeTrace.now
        // Let the last motion writes land so the commit reads settled positions.
        if completed { await windowSystem.finishMotionWrites() }
        let writes = windowSystem.motionWriteSummary(reset: false)
        stampTrace(changeID) { trace in
            trace.motionEnded = motionEnded
            trace.motionWrites = writes
            trace.firstAcknowledgedWrite = destinationID.flatMap { writes.firstAcknowledgedUptime[$0] }
        }
        guard completed else { return false }
        guard isManaging, !Task.isCancelled, desktopScope.refresh() == .home else { return false }
        let windowTargets = movePlaceholders(in: to)
        let visibleIDs = windowTargets.count == to.count ? visibleIDs : visibleIDs.filter { windowTargets[$0] != nil || to[$0] == nil }
        switch await commitSettledPositions(windowTargets.filter { visibleIDs.contains($0.key) }) {
        case .interrupted: return false
        case .failed(let failure, let attempts):
            recordWindowGeometry(
                event: "ribbon_position_commit_failed",
                windowID: failure.windowID,
                requestedFrame: failure.requestedFrame,
                actualFrame: failure.actualFrame,
                details: ["attempts": String(attempts), "frameUnreadable": String(failure.actualFrame == nil)]
            )
            // Motion ends here without pausing. Rewrite the ribbon with verified frame
            // writes and parking so no window stays outside its place in the ribbon.
            enqueue(.refresh)
            return false
        case .committed: break
        }
        if diagnostics.isEnabled {
            recordRibbonAnimationCompleted(since: animationStart, operation: operation, windowCount: to.count, trace: trace)
        }
        switch await parkHiddenWindows(keeping: visibleIDs, layoutFrames: to) {
        case .interrupted: return false
        case .failed(let details):
            stop(reason: "ribbon_parking_failed", automatic: true, details: details)
            return false
        case .completed: break
        }
        // The commit verified each position; sizes were written and verified by the layout pass.
        for id in visibleIDs { noteAppliedFrame(to[id], windowID: id) }
        lastTransition = Date()
        return true
    }

    private enum SettleCommit {
        case committed
        case interrupted
        case failed(RibbonPositionWriteFailure, attempts: Int)
    }

    private func commitSettledPositions(_ frames: [String: CGRect]) async -> SettleCommit {
        var visibleFrames = frames
        var commitFailures = commitRibbonPositions(
            frames: visibleFrames,
            backingScaleFactor: motionBackingScaleFactor,
            setPosition: { windowSystem.setPosition(windowID: $0, position: $1) },
            observedFrame: { windowSystem.observedFrame(windowID: $0) }
        )
        var attempts = 1
        // Only a window that answered with the wrong position is tried again. One that
        // cannot be read (closing, or its app not answering) would cost a main-thread
        // round trip per try; parking defers the same case, and the refresh places it.
        var unreadable = commitFailures.filter { $0.actualFrame == nil }
        commitFailures.removeAll { $0.actualFrame == nil }
        for delay in windowWriteRetryDelays where !commitFailures.isEmpty {
            do { try await Task.sleep(for: delay) }
            catch { return .interrupted }
            guard isManaging, !Task.isCancelled,
                  desktopScope.refresh() == .home else { return .interrupted }
            let failedIDs = Set(commitFailures.map(\.windowID))
            visibleFrames = visibleFrames.filter { failedIDs.contains($0.key) }
            commitFailures = commitRibbonPositions(
                frames: visibleFrames,
                backingScaleFactor: motionBackingScaleFactor,
                setPosition: { windowSystem.setPosition(windowID: $0, position: $1) },
                observedFrame: { windowSystem.observedFrame(windowID: $0) }
            )
            attempts += 1
            unreadable += commitFailures.filter { $0.actualFrame == nil }
            commitFailures.removeAll { $0.actualFrame == nil }
        }
        if let failure = commitFailures.first ?? unreadable.first {
            return .failed(failure, attempts: attempts)
        }
        return .committed
    }

    private func recordRibbonAnimationCompleted(since animationStart: TimeInterval, operation: String,
                                                windowCount: Int, trace: [String: String]) {
        let elapsedMilliseconds = Int(((ProcessInfo.processInfo.systemUptime - animationStart) * 1_000).rounded())
        diagnostics.record("ribbon_animation_completed", details: windowSystem.motionWriteStatistics(reset: false, focusedWindowID: state.focusedWindowID).merging([
            "elapsedMilliseconds": String(elapsedMilliseconds),
            "focusedWindowID": state.focusedWindowID ?? "none",
            "observedFocusedWindowID": windowSystem.lastObservedFocusedWindowID ?? "none",
            "operation": operation,
            "windowCount": String(windowCount)
        ].merging(trace) { current, _ in current }) { _, new in new })
    }

    func prepareMotionWrites(from frames: [String: CGRect], on display: Display?) {
        motionBackingScaleFactor = display?.backingScaleFactor ?? 1
        motionWrittenPositions = frames.mapValues {
            RibbonMotion.pixelAligned($0.origin, backingScaleFactor: motionBackingScaleFactor)
        }
    }
}
