import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    /// Delay before retrying a refresh. Waits for a busy worker stay short; a
    /// stale background scan backs off exponentially from 100 ms to 2 s.
    static func refreshRetryDelay(staleScans: Int) -> Duration {
        guard staleScans > 0 else { return .milliseconds(100) }
        return .milliseconds(min(2_000, 100 << min(staleScans, 10)))
    }

    func scheduleRefresh(immediately: Bool = false) {
        guard isManaging else { return }
        // A change during a read: keep that read and scan once more after it.
        // Cancelling it threw the read away and waited out the debounce again
        // (a launch on 2026-10-26 15:25:15 local lost ~110 ms and a full scan).
        if let scanning = refreshScanningGeneration, scanning == refreshGeneration,
           refreshTask?.isCancelled == false {
            refreshRescanRequested = true
            return
        }
        // A scan due at once already covers a later change; restarting the debounce
        // delayed a new window's scan 100 ms (observer registration, 2026-11-21 09:45:20 local).
        if !immediately, refreshImmediateGeneration == refreshGeneration, refreshTask?.isCancelled == false {
            return
        }
        refreshTask?.cancel()
        refreshGeneration &+= 1
        let generation = refreshGeneration
        refreshRescanRequested = false
        refreshImmediateGeneration = immediately ? generation : nil
        refreshTask = Task { [weak self] in
            defer { self?.endImmediateRefreshWait(generation) }
            var attempts = 0
            var staleScans = 0
            var delay: Duration = immediately ? .zero : .milliseconds(100)
            while !Task.isCancelled {
                do {
                    if delay == .zero { await Task.yield() }
                    else { try await Task.sleep(for: delay) }
                }
                catch { return }
                guard !Task.isCancelled, let self, self.isRunning, !self.isSuspended else { return }
                attempts += 1
                guard attempts <= self.refreshRetryLimit else {
                    // Something has kept the ribbon busy or unreadable for the whole
                    // budget. Stop polling; the next window change schedules again.
                    self.diagnostics.record("refresh_starved", details: [
                        "attempts": String(attempts - 1),
                        "staleScans": String(staleScans),
                        "workerActive": String(self.changes.isProcessing),
                        "motionRunning": String(self.ribbonMotion.isRunning),
                        "gestureActive": String(self.gestureBase != nil)
                    ])
                    return
                }
                delay = Self.refreshRetryDelay(staleScans: staleScans)
                guard !self.changes.isProcessing, !self.ribbonMotion.isRunning,
                      self.gestureBase == nil, !self.isLayingOutWindows else { continue }
                // Scanning on another Desktop could admit its windows.
                guard self.desktopScope.refresh() == .home else {
                    self.nativeDesktopChanged()
                    return
                }
                let current: [WindowRecord]
                self.endImmediateRefreshWait(generation)
                self.refreshScanningGeneration = generation
                defer { if self.refreshScanningGeneration == generation { self.refreshScanningGeneration = nil } }
                if staleScans >= self.refreshStaleScanFallback {
                    // Windows keep changing under the background reader. One
                    // synchronous scan cannot be invalidated the same way.
                    self.diagnostics.record("refresh_scan_fallback", details: ["staleScans": String(staleScans)])
                    current = self.windowSystem.scanWindows()
                } else {
                    // Read windows off the main thread. Windows changed during the read
                    // (closed, minimized, another scan) make it stale; try again.
                    guard let scanned = await self.windowSystem.scanWindowsOffMain() else {
                        staleScans += 1
                        delay = Self.refreshRetryDelay(staleScans: staleScans)
                        continue
                    }
                    current = scanned
                }
                // Focus, like the scan, is read off the main thread.
                let observedFocus = await self.windowSystem.focusedWindowIDOffMain()
                guard !Task.isCancelled, self.isRunning, !self.isSuspended else { return }
                guard !self.changes.isProcessing, !self.ribbonMotion.isRunning,
                      self.gestureBase == nil, !self.isLayingOutWindows else { continue }
                guard self.desktopScope.refresh() == .home else {
                    self.nativeDesktopChanged()
                    return
                }
                self.applyRefresh(current, observedFocusedWindowID: .some(observedFocus))
                guard self.refreshRescanRequested, !Task.isCancelled else { return }
                self.refreshRescanRequested = false
                attempts = 0
                staleScans = 0
                delay = .zero
            }
        }
    }

    private func endImmediateRefreshWait(_ generation: Int) {
        if refreshImmediateGeneration == generation { refreshImmediateGeneration = nil }
    }

    func refreshWindows(forceLayout: Bool = false) {
        guard confirmHomeDesktop() else { return }
        applyRefresh(windowSystem.scanWindows(), forceLayout: forceLayout)
    }

    /// Reconciles the workspace with a completed scan.
    /// `forceLayout` lays the ribbon out even when nothing changed, as after
    /// returning to the Desktop, instead of only redrawing the border.
    /// `observedFocusedWindowID` is the focus read with the scan; nil reads it now, on
    /// the main thread, for the synchronous callers (resume, launch, fallbacks).
    func applyRefresh(_ scanned: [WindowRecord], forceLayout: Bool = false,
                      observedFocusedWindowID observed: String?? = nil) {
        let current = scanned.filter { !setAsidePIDs.contains($0.pid) }
        let motionStart = navigationFrames()
        let oldState = state
        let unchangedActiveSpaceIndex = adoptRefreshedWindows(current, previousState: oldState)
        let observedFocusedWindowID = observed ?? windowSystem.focusedWindowID()
        // A window restored from the Dock takes focus even if macOS has not reported it yet.
        let placedRestoredWindow = placeRestoredWindows()
        if !placedRestoredWindow, unchangedActiveSpaceIndex == state.activeSpaceIndex {
            followObservedFocus(observedFocusedWindowID, among: current)
        }
        // Do not fight a title-bar drag or resize. Observe the window while the
        // mouse is held, then apply its drop to the ribbon after mouse-up. A
        // drag-and-drop moves no window, so the ribbon follows it as usual.
        let dragAndDrop = pointer.isButtonDown && pointer.isDragAndDrop
        if pointer.isButtonDown, !dragAndDrop {
            deferLayoutDuringPointerHold(previousState: oldState)
            return
        }
        // A deferral begun earlier in this press, before its drag session started,
        // keeps its pending layout but has no window drop to apply.
        let interaction = dragAndDrop ? nil : pointerInteraction
        var needsLayout = pointerInteraction?.needsLayout ?? false
        pointerInteraction = nil
        if let reappeared = offSpaceWindowOnScreen(among: current) {
            needsLayout = true
            diagnostics.record("off_space_window_reappeared", details: [
                "windowID": reappeared.id,
                "activeSpace": String(state.activeSpaceIndex + 1)
            ])
        }
        if applyFocusedWindowGeometryChange(interaction: interaction, previousState: oldState) { needsLayout = true }
        requestLayoutAfterRefresh(previousState: oldState, current: current, motionStart: motionStart,
                                  needsLayout: needsLayout, forceLayout: forceLayout,
                                  placedRestoredWindow: placedRestoredWindow,
                                  observedFocusedWindowID: observedFocusedWindowID)
        onStateChange?()
    }

    /// A window outside the space a display shows, back on that display, as when an app moves a parked window.
    private func adoptRefreshedWindows(_ current: [WindowRecord], previousState: WorkspaceState) -> Int {
        let currentIDs = Set(current.map(\.id))
        relaunchPlaces.windowsLeft(windows.filter { !currentIDs.contains($0.id) }, layout: previousState,
                                   preferredHeights: preferredHeights, at: now())
        windows = current
        // The scan read every frame off the main thread; the next slide starts from them.
        for window in current { frameMemory.known[window.id] = window.frame }
        // The active space before this scan, renumbered for spaces a relaunch reopened.
        var unchangedActiveSpaceIndex = previousState.activeSpaceIndex
        if state.currentSpace.windowIDs.isEmpty {
            let forgotten = relaunchPlaces.forgetPlaces(ofAppsOpening: current, in: state)
            if !forgotten.isEmpty {
                diagnostics.record("relaunch_places_forgotten", details: [
                    "reason": "opened_on_empty_space",
                    "bundleIdentifiers": forgotten.joined(separator: ",")
                ])
            }
        }
        for placement in relaunchPlaces.place(current, state: &state, restoration: &workspaceRestoration,
                                              at: now()) {
            for opened in placement.openedSpaceIndices where opened <= unchangedActiveSpaceIndex {
                unchangedActiveSpaceIndex += 1
            }
            if let height = placement.preferredHeight { preferredHeights[placement.windowID] = height }
            diagnostics.record("relaunched_window_placed", details: [
                "windowID": placement.windowID,
                "departedWindowID": placement.departedWindowID,
                "spaces": placement.spaceIndices.map { String($0 + 1) }.joined(separator: ","),
                "openedSpaces": placement.openedSpaceIndices.map { String($0 + 1) }.joined(separator: ",")
            ])
        }
        workspaceRestoration.reconcile(state: &state, windowIDs: current.map(\.id),
                                       trackedWindowIDs: windowSystem.trackedWindowIDs,
                                       initialWidthFractions: initialWidthFractions(for: current),
                                       displayOfWindow: displayOfNewWindows(current))
        return unchangedActiveSpaceIndex
    }

    // External app activation follows an existing membership; shared windows stay in this space.
    private func followObservedFocus(_ observedFocusedWindowID: String?, among current: [WindowRecord]) {
        guard let focused = observedFocusedWindowID, current.contains(where: { $0.id == focused }) else { return }
        if let space = state.spaceIndex(followingFocusTo: focused,
                                        onDisplay: managedDisplay(holdingWindow: focused)),
           space != state.activeSpaceIndex {
            state.apply(.goToSpace(index: space))
        }
        state.focus(windowID: focused)
    }

    private func deferLayoutDuringPointerHold(previousState: WorkspaceState) {
        if pointerInteraction == nil, let focused = focusedWindow, let frame = availableFrame {
            pointerInteraction = PointerInteraction(
                windowID: focused.id,
                placements: WindowLayout.placements(for: previousState.currentSpace, availableFrame: frame,
                                                    tileGap: gap, paneGap: paneGap,
                                                    minimumWidths: learnedMinimumWidths,
                                                    minimumHeights: learnedMinimumHeights),
                needsLayout: previousState != state
            )
        } else if previousState != state {
            pointerInteraction?.needsLayout = true
        }
        if let focused = focusedWindow {
            updateFocusBorder(windowID: focused.id, frame: focused.frame, refreshShape: false)
        }
        scheduleRefresh()
    }

    private func applyFocusedWindowGeometryChange(interaction: PointerInteraction?,
                                                  previousState: WorkspaceState) -> Bool {
        guard let focused = focusedWindow,
              let previous = frameMemory.lastApplied[focused.id],
              let frame = availableFrame else { return false }
        let resized = abs(focused.frame.width - previous.width) > 3 ||
            abs(focused.frame.height - previous.height) > 3
        let moved = abs(focused.frame.minX - previous.minX) > 3 ||
            abs(focused.frame.minY - previous.minY) > 3
        if (resized || moved) && (interaction != nil || Date().timeIntervalSince(lastTransition) > 0.4) {
            if resized {
                applyPaneResize(windowID: focused.id, previous: previous, observed: focused.frame,
                                available: frame)
            }
            if moved && !resized, !applyDropOnOtherDisplay(windowID: focused.id, frame: focused.frame) {
                let placements: [WindowPlacement]
                if let interaction, interaction.windowID == focused.id {
                    placements = interaction.placements
                } else {
                    placements = WindowLayout.placements(for: previousState.currentSpace, availableFrame: frame,
                                                         tileGap: gap, paneGap: paneGap,
                                                         minimumWidths: learnedMinimumWidths,
                                                         minimumHeights: learnedMinimumHeights)
                }
                applyWindowDrop(windowID: focused.id, frame: focused.frame, placements: placements)
            }
            return true
        } else if resized || moved {
            refreshTask?.cancel()
            refreshTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, let self else { return }
                // The refresh worker waits out a swipe, motion or layout before it scans.
                self.scheduleRefresh(immediately: true)
            }
        }
        return false
    }

    private func requestLayoutAfterRefresh(previousState: WorkspaceState, current: [WindowRecord],
                                           motionStart: [String: CGRect], needsLayout: Bool, forceLayout: Bool,
                                           placedRestoredWindow: Bool, observedFocusedWindowID: String?) {
        if previousState != state || needsLayout || (forceLayout && !changes.isProcessing) {
            let removedFromCurrentSpace = Set(previousState.currentSpace.windowIDs)
                .subtracting(current.map(\.id))
            if !removedFromCurrentSpace.isEmpty {
                enqueue(.windowRemoval, transitionFrom: previousState, motionStart: motionStart)
            } else {
                // Preferences layouts follow the old system focus; a restored window must win.
                enqueue(preferencesNeedLayout && !placedRestoredWindow ? .preferences : .refresh)
            }
        } else if preferencesNeedLayout,
                  LayoutRequestPolicy.preferences.prepare(state: state, focusedWindowID: observedFocusedWindowID) != nil {
            enqueue(.preferences)
        } else if let id = state.focusedWindowID, let frame = knownFrame(windowID: id) {
            updateFocusBorder(windowID: id, frame: frame,
                              raiseBorder: observedFocusedWindowID == id)
        }
    }

    func offSpaceWindowOnScreen(among current: [WindowRecord]) -> WindowRecord? {
        let arrangement = displayArrangement
        guard let focused = focusedDisplay(in: arrangement) else { return nil }
        let shownSpaces = [(frame: focused.visibleFrame, members: Set(state.currentSpace.windowIDs))]
            + otherDisplayLayouts(in: arrangement).map {
                (frame: $0.display.visibleFrame, members: Set(state.spaces[$0.spaceIndex].windowIDs))
            }
        return current.first { window in
            let away = shownSpaces.filter { !$0.members.contains(window.id) }
            guard !away.isEmpty, let frame = windowSystem.observedFrame(windowID: window.id) else { return false }
            return away.contains { frame.intersection($0.frame).width > 64 }
        }
    }

    func initialWidthFractions(for windows: [WindowRecord]) -> [String: Double] {
        guard let availableFrame, availableFrame.width.isFinite, availableFrame.width > 0 else { return [:] }
        return Dictionary(windows.compactMap { window in
            guard window.frame.width.isFinite, window.frame.width > 0 else { return nil }
            return (window.id, Double(window.frame.width / availableFrame.width))
        }, uniquingKeysWith: { first, _ in first })
    }
}
