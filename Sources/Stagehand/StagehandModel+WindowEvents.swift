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

    /// Delay before retrying a refresh. Waits for a busy worker stay short; a
    /// stale background scan backs off exponentially from 100 ms to 2 s.
    static func refreshRetryDelay(staleScans: Int) -> Duration {
        guard staleScans > 0 else { return .milliseconds(100) }
        return .milliseconds(min(2_000, 100 << min(staleScans, 10)))
    }

    func scheduleRefresh(immediately: Bool = false) {
        guard isRunning, !isSuspended else { return }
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

    func applicationResponsivenessChanged(pid: pid_t, change: ApplicationResponsiveness.Change, after duration: Duration) {
        diagnostics.record(change.rawValue, details: [
            "pid": String(pid),
            "bundleIdentifier": NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "",
            "milliseconds": String(duration.wholeMilliseconds),
            "running": String(isRunning)
        ])
        switch change {
        case .notAnswering:
            // The app the user is in keeps its windows until navigation leaves it,
            // so focus does not jump and keys typed during the hang stay with it.
            guard isRunning, !isSuspended, windows.contains(where: { $0.pid == pid }) else { return }
            setApplicationAside(pid: pid, detectedBy: "responsiveness")
        case .answeringAgain:
            if isRunning {
                rejoinApplication(pid: pid)
                // Also lays out the windows of an app the user stayed in, whose writes were not sent.
                scheduleRefresh(immediately: true)
            } else if windowSystem.hasPendingRecovery {
                retryRecovery(trigger: "application_answering")
            }
        }
    }

    /// The app whose window macOS last reported focused: the one the user is in, even
    /// while a navigation has already moved the ribbon's focus elsewhere.
    var pidOfWindowUserIsIn: pid_t? {
        let id = windowSystem.lastObservedFocusedWindowID ?? state.focusedWindowID
        return windows.first { $0.id == id }?.pid
    }

    /// Takes every window of an app that stopped answering out of the layout, keeping
    /// its memberships. The app the user is in keeps its windows until they navigate
    /// away, so focus does not jump; navigating to one of its windows is leaving it.
    @discardableResult
    func setApplicationAside(pid: pid_t, detectedBy source: String, evenIfUserIsInIt: Bool = false) -> Bool {
        guard evenIfUserIsInIt || pidOfWindowUserIsIn != pid else { return false }
        let removed = removeFromRibbon(forgetFocus: false, event: "application_set_aside", remove: {
            removeApplicationWindows(
                pid: pid, windows: &windows, state: &state,
                restoration: &workspaceRestoration, trackedWindowIDs: windowSystem.trackedWindowIDs
            )
        }, details: { ["pid": String(pid), "detectedBy": source, "windowCount": String($0.count)] })
        guard removed else { return false }
        setAsidePIDs.insert(pid)
        updateSetAsideNotice()
        return true
    }

    func updateSetAsideNotice() {
        let names = Self.applicationNames(setAsidePIDs)
        let notice = names.isEmpty ? nil : names.count == 1
            ? "\(names[0]) isn't responding. Stagehand set its windows aside and will bring them back when it responds."
            : "\(names.joined(separator: ", ")) aren't responding. Stagehand set their windows aside and will bring them back when they respond."
        if notice != nil || (warning != nil && warning == setAsideNotice) { warning = notice }
        setAsideNotice = notice
    }

    /// An app that stopped answering while the user was in it, once focus has moved on.
    func setAsideApplicationsLeftBehind() {
        let focusedPID = focusedWindow?.pid
        let left = Set(windows.map(\.pid)).filter { $0 != focusedPID && windowSystem.isApplicationNotAnswering(pid: $0) }
        for pid in left.sorted() { setApplicationAside(pid: pid, detectedBy: "navigation", evenIfUserIsInIt: true) }
    }

    /// The next scan admits the app's windows again and restores their memberships,
    /// without focusing them.
    func rejoinApplication(pid: pid_t) {
        guard setAsidePIDs.remove(pid) != nil else { return }
        diagnostics.record("application_rejoined", details: ["pid": String(pid)])
        updateSetAsideNotice()
        scheduleRefresh(immediately: true)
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

    func refreshWindows(forceLayout: Bool = false) {
        guard desktopScope.refresh() == .home else {
            nativeDesktopChanged()
            return
        }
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
        let currentIDs = Set(current.map(\.id))
        relaunchPlaces.windowsLeft(windows.filter { !currentIDs.contains($0.id) }, layout: oldState,
                                   preferredHeights: preferredHeights, at: now())
        windows = current
        // The scan read every frame off the main thread; the next slide starts from them.
        for window in current { knownFrames[window.id] = window.frame }
        // The active space before this scan, renumbered for spaces a relaunch reopened.
        var unchangedActiveSpaceIndex = oldState.activeSpaceIndex
        if state.currentSpace.windowIDs.isEmpty || state.focusedEdge != nil {
            let forgotten = relaunchPlaces.forgetPlaces(ofAppsOpening: current, in: state)
            if !forgotten.isEmpty {
                diagnostics.record("relaunch_places_forgotten", details: [
                    "reason": state.focusedEdge == nil ? "opened_on_empty_space" : "opened_on_desktop_panel",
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
        let observedFocusedWindowID = observed ?? windowSystem.focusedWindowID()
        // A window restored from the Dock takes focus even if macOS has not reported it yet.
        let placedRestoredWindow = placeRestoredWindows()
        if !placedRestoredWindow, unchangedActiveSpaceIndex == state.activeSpaceIndex,
           let focused = observedFocusedWindowID,
           current.contains(where: { $0.id == focused }) {
            // External app activation follows an existing membership; shared windows stay in this space.
            if let space = state.spaceIndex(followingFocusTo: focused,
                                            onDisplay: managedDisplay(holdingWindow: focused)),
               space != state.activeSpaceIndex {
                state.apply(.goToSpace(index: space))
            }
            state.focus(windowID: focused)
        }
        // Do not fight a title-bar drag or resize. Observe the window while the
        // mouse is held, then apply its drop to the ribbon after mouse-up. A
        // drag-and-drop moves no window, so the ribbon follows it as usual.
        let dragAndDrop = pointer.isButtonDown && pointer.isDragAndDrop
        if pointer.isButtonDown, !dragAndDrop {
            if pointerInteraction == nil, let focused = focusedWindow, let frame = availableFrame {
                pointerInteraction = PointerInteraction(
                    windowID: focused.id,
                    placements: WindowLayout.placements(for: oldState.currentSpace, availableFrame: frame,
                                                        tileGap: gap, paneGap: paneGap,
                                                        minimumWidths: learnedMinimumWidths,
                                                        minimumHeights: learnedMinimumHeights),
                    needsLayout: oldState != state
                )
            } else if oldState != state {
                pointerInteraction?.needsLayout = true
            }
            if let focused = focusedWindow {
                updateFocusBorder(windowID: focused.id, frame: focused.frame, refreshShape: false)
            }
            scheduleRefresh()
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
        if let focused = focusedWindow,
           let previous = lastAppliedFrames[focused.id],
           let frame = availableFrame {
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
                        placements = WindowLayout.placements(for: oldState.currentSpace, availableFrame: frame,
                                                             tileGap: gap, paneGap: paneGap,
                                                             minimumWidths: learnedMinimumWidths,
                                                             minimumHeights: learnedMinimumHeights)
                    }
                    applyWindowDrop(windowID: focused.id, frame: focused.frame, placements: placements)
                }
                needsLayout = true
            } else if resized || moved {
                refreshTask?.cancel()
                refreshTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled, let self else { return }
                    // The refresh worker waits out a swipe, motion or layout before it scans.
                    self.scheduleRefresh(immediately: true)
                }
            }
        }
        if oldState != state || needsLayout || (forceLayout && !changes.isProcessing) {
            let removedFromCurrentSpace = Set(oldState.currentSpace.windowIDs)
                .subtracting(current.map(\.id))
            if !removedFromCurrentSpace.isEmpty {
                enqueue(.windowRemoval, transitionFrom: oldState, motionStart: motionStart)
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
        onStateChange?()
    }

    /// A window outside the space a display shows, back on that display, as when an app moves a parked window.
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
