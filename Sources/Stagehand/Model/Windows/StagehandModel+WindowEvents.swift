import AppKit
import StagehandCore
import StagehandPlatform

/// Reactions to windows and apps changing outside a layout pass.
extension StagehandModel {
    func windowTitleChanged(windowID: String, title: String) {
        guard isRunning, !isSuspended,
              let index = windows.firstIndex(where: { $0.id == windowID }) else { return }
        windows[index] = windows[index].withTitle(title)
        overlays.updateNavigation(state: state, windows: windows)
    }

    /// Called for every process that ends, including one whose windows already
    /// reported their destruction while it quit.
    func applicationTerminated(pid: Int32) {
        if setAsidePIDs.remove(pid) != nil { updateSetAsideNotice() }
        guard isRunning, !isSuspended else { return }
        if windows.contains(where: { $0.pid == pid }) {
            removeFromRibbon(forgetFocus: true, event: "application_removed", remove: {
                removeTerminatedApplication(
                    pid: pid, windows: &windows, state: &state, restoration: &workspaceRestoration,
                    trackedWindowIDs: windowSystem.trackedWindowIDs
                )
            }, details: { ["pid": String(pid), "windowCount": String($0.count)] })
        }
        if let remembered = relaunchPlaces.applicationTerminated(pid: pid, at: now()) {
            diagnostics.record("relaunch_places_remembered", details: [
                "pid": String(pid),
                "bundleIdentifier": remembered.bundleIdentifier,
                "windowCount": String(remembered.count)
            ])
        }
    }

    @discardableResult
    func windowDestroyed(windowID: String) -> Bool {
        removeFromRibbon(forgetFocus: true, event: "window_removed", remove: {
            removeDestroyedWindow(
                windowID: windowID, windows: &windows, state: &state,
                restoration: &workspaceRestoration, trackedWindowIDs: windowSystem.trackedWindowIDs
            ) ? [windowID] : []
        }, details: { _ in ["windowID": windowID] })
    }

    /// A minimized window keeps its focus history so it can return to its membership.
    @discardableResult
    func windowMiniaturized(windowID: String) -> Bool {
        let removed = removeFromRibbon(forgetFocus: false, event: "window_unavailable", remove: {
            removeUnavailableWindow(
                windowID: windowID, windows: &windows, state: &state,
                restoration: &workspaceRestoration, trackedWindowIDs: windowSystem.trackedWindowIDs
            ) ? [windowID] : []
        }, details: { _ in ["windowID": windowID, "reason": "minimized"] })
        if removed { minimizedWindowIDs.insert(windowID) }
        return removed
    }

    /// Applies a removal immediately and animates the remaining ribbon closed.
    @discardableResult
    func removeFromRibbon(
        forgetFocus: Bool,
        event: String,
        remove: () -> Set<String>,
        details: (Set<String>) -> [String: String]
    ) -> Bool {
        guard isRunning, !isSuspended else { return false }
        refreshTask?.cancel()
        let previousState = state
        let previousWindows = windows
        let motionStart = navigationFrames()
        let focusedWindowID = state.focusedWindowID
        let removedIDs = remove()
        guard !removedIDs.isEmpty else { return false }
        relaunchPlaces.windowsLeft(previousWindows.filter { removedIDs.contains($0.id) }, layout: previousState,
                                   preferredHeights: preferredHeights, at: now())
        if forgetFocus { focusHistory.remove(windowIDs: removedIDs) }
        focusMostRecentWindowAfterLoss(
            previousFocusedWindowID: focusedWindowID,
            history: focusHistory,
            state: &state
        )
        finishRemovingWindows(removedIDs, focusedWindowID: focusedWindowID)
        diagnostics.record(event, details: details(removedIDs))
        enqueue(.windowRemoval, transitionFrom: previousState, motionStart: motionStart)
        onStateChange?()
        return true
    }

    /// Handles a minimize or close that the app never reported, found while
    /// focusing or parking the window.
    @discardableResult
    func dropUnavailableWindow(_ windowID: String, reason: WindowUnavailability,
                                       detectedBy source: String) -> Bool {
        diagnostics.record("window_unavailable_detected", details: [
            "detectedBy": source,
            "reason": reason.rawValue,
            "windowID": windowID
        ])
        switch reason {
        case .minimized: return windowMiniaturized(windowID: windowID)
        case .closed: return windowDestroyed(windowID: windowID)
        case .notResponding:
            guard let pid = windows.first(where: { $0.id == windowID })?.pid else { return false }
            return setApplicationAside(pid: pid, detectedBy: source, evenIfUserIsInIt: source == "focus")
        }
    }

    func windowDeminiaturized(windowID: String) {
        guard isRunning, !isSuspended,
              let window = windowSystem.record(windowID: windowID) else { return }
        refreshTask?.cancel()
        guard restoreAvailableWindow(
            window,
            windows: &windows,
            state: &state,
            restoration: &workspaceRestoration,
            trackedWindowIDs: windowSystem.trackedWindowIDs,
            initialWidthFractions: initialWidthFractions(for: [window])
        ) else { return }
        if !placeRestoredWindows() {
            // Minimized while paused: it returns to its saved place.
            if state.currentSpace.windowIDs.contains(windowID) {
                state.focus(windowID: windowID)
            } else if let spaceIndex = state.spaces.firstIndex(where: { $0.windowIDs.contains(windowID) }) {
                state.focus(windowID: windowID, inSpace: spaceIndex)
            }
        }
        diagnostics.record("window_available", details: ["windowID": windowID, "reason": "restored"])
        enqueue(.refresh)
        onStateChange?()
    }

    /// Puts windows that returned from the Dock directly after the focused window
    /// of their space and focuses them. Returns whether any window was placed.
    @discardableResult
    func placeRestoredWindows() -> Bool {
        minimizedWindowIDs.formIntersection(windowSystem.trackedWindowIDs)
        var placed = false
        for windowID in minimizedWindowIDs where windows.contains(where: { $0.id == windowID }) {
            minimizedWindowIDs.remove(windowID)
            let spaceIndex = state.currentSpace.windowIDs.contains(windowID)
                ? state.activeSpaceIndex
                : state.spaces.firstIndex { $0.windowIDs.contains(windowID) }
            guard let spaceIndex, state.placeAfterFocused(windowID: windowID, inSpace: spaceIndex) else { continue }
            placed = true
            diagnostics.record("restored_window_placed", details: [
                "windowID": windowID,
                "space": String(spaceIndex + 1),
                "index": String(state.spaces[spaceIndex].windowIDs.firstIndex(of: windowID) ?? -1)
            ])
        }
        return placed
    }

    func finishRemovingWindows(_ removedIDs: Set<String>, focusedWindowID: String?) {
        if ribbonMotion.isRunning {
            presentationFrames = ribbonMotion.frames.filter { !removedIDs.contains($0.key) }
            ribbonMotion.cancel()
        }
        if focusedWindowID.map(removedIDs.contains) == true {
            focusGate.cancelAll()
        }
        preferredHeights = preferredHeights.filter { !removedIDs.contains($0.key) }
        learnedMinimumWidths = learnedMinimumWidths.filter { !removedIDs.contains($0.key) }
        learnedMinimumHeights = learnedMinimumHeights.filter { !removedIDs.contains($0.key) }
        lastAppliedFrames = lastAppliedFrames.filter { !removedIDs.contains($0.key) }
        knownFrames = knownFrames.filter { !removedIDs.contains($0.key) }
        motionWrittenPositions = motionWrittenPositions.filter { !removedIDs.contains($0.key) }
        presentationFrames = presentationFrames?.filter { !removedIDs.contains($0.key) }
        gestureBase = gestureBase?.filter { !removedIDs.contains($0.key) }
        gesturePrepared.subtract(removedIDs)
        if focusBorder.windowID.map(removedIDs.contains) == true { focusBorder.hide() }
    }

    func observedFocusChanged(windowID: String) {
        guard isRunning, !isSuspended, !changes.isProcessing, gestureBase == nil,
              windows.contains(where: { $0.id == windowID }), desktopScope.refresh() == .home else { return }
        if windowID == state.focusedWindowID {
            // Activating the already-selected app can raise its window above the
            // still-visible border without changing logical focus.
            if let frame = windowSystem.frame(windowID: windowID) {
                updateFocusBorder(
                    windowID: windowID,
                    frame: frame,
                    refreshShape: false,
                    raiseBorder: true
                )
            }
            return
        }
        observedFocusTask?.cancel()
        if ribbonMotion.isRunning { presentationFrames = ribbonMotion.frames }
        ribbonMotion.cancel()
        let original = windowSystem.frame(windowID: windowID)
        observedFocusTask = Task { [weak self] in
            // Let the click finish before moving its target. During a title-bar drag,
            // leave geometry to the existing drop/reorder path instead.
            while NSEvent.pressedMouseButtons & 1 != 0 {
                do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
            }
            guard !Task.isCancelled, let self, self.isRunning, !self.isSuspended, !self.changes.isProcessing,
                  self.desktopScope.refresh() == .home,
                  self.windowSystem.focusedWindowID() == windowID else { return }
            if self.windowSystem.frame(windowID: windowID) != original {
                self.refreshWindows()
                return
            }
            self.refreshTask?.cancel()
            // macOS already owns the click/focus handoff. Do not activate again or
            // intercept typing to follow an observed, verified focus change.
            self.enqueue(.observedFocus(windowID))
        }
    }

}
