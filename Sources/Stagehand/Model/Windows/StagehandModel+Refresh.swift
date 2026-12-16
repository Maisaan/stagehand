import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    static func refreshRetryDelay(staleScans: Int) -> Duration {
        guard staleScans > 0 else { return .milliseconds(100) }
        return .milliseconds(min(2_000, 100 << min(staleScans, 10)))
    }

    func scheduleRefresh(immediately: Bool = false, forceLayout: Bool = false,
                         resumeBegan: TimeInterval? = nil) {
        guard isManaging else { return }
        if forceLayout { refreshForceLayout = true }
        if let resumeBegan, resumeRefreshBegan == nil { resumeRefreshBegan = resumeBegan }
        if refreshAlreadyCovers(immediately: immediately) { return }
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
                    self.recordRefreshStarved(attempts: attempts, staleScans: staleScans)
                    return
                }
                delay = Self.refreshRetryDelay(staleScans: staleScans)
                guard !self.refreshMustWait else { continue }
                guard self.confirmHomeDesktop() else { return }
                let current: [WindowRecord]
                self.endImmediateRefreshWait(generation)
                self.refreshScanningGeneration = generation
                defer { if self.refreshScanningGeneration == generation { self.refreshScanningGeneration = nil } }
                guard let scanned = await self.readWindowsForRefresh(staleScans: staleScans) else {
                    staleScans += 1
                    delay = Self.refreshRetryDelay(staleScans: staleScans)
                    continue
                }
                current = scanned
                let observedFocus = await self.windowSystem.focusedWindowIDOffMain()
                guard !Task.isCancelled, self.isRunning, !self.isSuspended else { return }
                guard !self.refreshMustWait else { continue }
                guard self.confirmHomeDesktop() else { return }
                let forceLayout = self.refreshForceLayout
                self.refreshForceLayout = false
                self.applyRefresh(current, forceLayout: forceLayout, observedFocusedWindowID: .some(observedFocus))
                if let resumeBegan = self.resumeRefreshBegan {
                    self.resumeRefreshBegan = nil
                    self.diagnostics.record("desktop_resume_refreshed", details: [
                        "milliseconds": String(Int((ProcessInfo.processInfo.systemUptime - resumeBegan) * 1_000))
                    ])
                }
                guard self.refreshRescanRequested, !Task.isCancelled else { return }
                self.refreshRescanRequested = false
                attempts = 0
                staleScans = 0
                delay = .zero
            }
        }
    }

    private func refreshAlreadyCovers(immediately: Bool) -> Bool {
        if let scanning = refreshScanningGeneration, scanning == refreshGeneration,
           refreshTask?.isCancelled == false {
            refreshRescanRequested = true
            return true
        }
        if !immediately, refreshImmediateGeneration == refreshGeneration, refreshTask?.isCancelled == false {
            return true
        }
        return false
    }

    private var refreshMustWait: Bool {
        changes.isProcessing || ribbonMotion.isRunning || gestureBase != nil || isLayingOutWindows
    }

    private func recordRefreshStarved(attempts: Int, staleScans: Int) {
        diagnostics.record("refresh_starved", details: [
            "attempts": String(attempts - 1),
            "staleScans": String(staleScans),
            "workerActive": String(changes.isProcessing),
            "motionRunning": String(ribbonMotion.isRunning),
            "gestureActive": String(gestureBase != nil)
        ])
    }

    private func readWindowsForRefresh(staleScans: Int) async -> [WindowRecord]? {
        guard staleScans >= refreshStaleScanFallback else { return await windowSystem.scanWindowsOffMain() }
        diagnostics.record("refresh_scan_fallback", details: ["staleScans": String(staleScans)])
        return windowSystem.scanWindows()
    }

    private func endImmediateRefreshWait(_ generation: Int) {
        if refreshImmediateGeneration == generation { refreshImmediateGeneration = nil }
    }

    func refreshWindows(forceLayout: Bool = false) {
        guard confirmHomeDesktop() else { return }
        applyRefresh(windowSystem.scanWindows(), forceLayout: forceLayout)
    }

    func applyRefresh(_ scanned: [WindowRecord], forceLayout: Bool = false,
                      observedFocusedWindowID observed: String?? = nil) {
        let current = scanned.filter { !setAsidePIDs.contains($0.pid) }
        let motionStart = navigationFrames()
        let oldState = state
        let unchangedActiveSpaceIndex = adoptRefreshedWindows(current, previousState: oldState)
        let observedFocusedWindowID = observed ?? windowSystem.focusedWindowID()
        let placedRestoredWindow = placeRestoredWindows()
        if !placedRestoredWindow, unchangedActiveSpaceIndex == state.activeSpaceIndex {
            followObservedFocus(observedFocusedWindowID, among: current)
        }
        let dragAndDrop = pointer.isButtonDown && pointer.isDragAndDrop
        if pointer.isButtonDown, !dragAndDrop {
            deferLayoutDuringPointerHold(previousState: oldState)
            return
        }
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

    private func adoptRefreshedWindows(_ current: [WindowRecord], previousState: WorkspaceState) -> Int {
        let currentIDs = Set(current.map(\.id))
        relaunchPlaces.windowsLeft(windows.filter { !currentIDs.contains($0.id) }, layout: previousState,
                                   preferredHeights: preferredHeights, at: now())
        windows = current
        for window in current { frameMemory.known[window.id] = window.frame }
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
