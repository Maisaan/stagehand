import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func screenUnlocked() {
        desktopScope.invalidate()
        diagnostics.record("screen_unlocked", details: [
            "running": String(isRunning), "suspended": String(isSuspended)
        ])
        guard isRunning, isSuspended else { return }
        desktopCheckAttempts = 0
        unlockDesktopChecks = Self.unlockDesktopCheckCount
        nativeDesktopChanged()
    }

    func nativeDesktopChanged() {
        desktopScope.invalidate()
        guard isRunning else { return }
        desktopCheckTask?.cancel()
        switch desktopScope.refresh() {
        case .home:
            desktopCheckAttempts = 0
            unlockDesktopChecks = 0
            guard isSuspended else { return }
            guard applyDisplays(displayArrangement, anchoringNewDisplays: true) else { return }
            isSuspended = false
            diagnostics.record("desktop_resumed", details: workspaceDetails())
            input.gesturesEnabled = gesturesEnabled
            input.shortcutSwipesEnabled = shortcutSwipesEnabled
            focusGate.start()
            input.start()
            // Reconcile only after returning to the bound Desktop; away windows never enter state.
            // One layout after returning: the Desktop may have changed while away. A
            // second, separate reveal of the border before it would flash it.
            let refreshBegan = ProcessInfo.processInfo.systemUptime
            MainThreadActivity.during("resume refresh") { refreshWindows(forceLayout: true) }
            diagnostics.record("desktop_resume_refreshed", details: [
                "milliseconds": String(Int((ProcessInfo.processInfo.systemUptime - refreshBegan) * 1_000))
            ])
            onStateChange?()
        case .away, .unknown:
            if !isSuspended {
                diagnostics.record("desktop_suspended", details: [
                    "relation": String(describing: desktopScope.relation)
                ])
                isSuspended = true
                cancelChanges(reason: "desktop_suspended")
                refreshTask?.cancel()
                workspaceRestoration.rollBack(state: &state, windowIDs: windows.map(\.id),
                                              trackedWindowIDs: windowSystem.trackedWindowIDs)
                pointerInteraction = nil
                ribbonMotion.cancel()
                presentationFrames = nil
                resetGestureTracking()
                observedFocusTask?.cancel()
                focusGate.cancelAll()
                focusGate.stop()
                input.stop()
                focusBorder.reset()
                // Resume returns to this Desktop; keep the panels instead of rebuilding them.
                overlays.suspend()
                emptySpace.release()
                clearContestedWindows()
                updateInputStatus()
                onStateChange?()
            }
            // WindowServer can report an unavailable Desktop throughout the lock
            // screen and briefly after unlock. Keep checking until it reports the
            // bound Desktop instead of relying on one early session notification,
            // but not at 500 ms forever: a long lock or a broken private API
            // would otherwise poll indefinitely.
            if desktopScope.relation == .unknown {
                desktopCheckAttempts += 1
                if unlockDesktopChecks > 0 { unlockDesktopChecks -= 1 }
                if desktopCheckAttempts == Self.quickDesktopChecks + 1 {
                    diagnostics.record("desktop_check_backoff", details: [
                        "attempts": String(desktopCheckAttempts - 1),
                        "intervalMilliseconds": String(5_000)
                    ])
                }
                let delay = desktopCheckDelay
                desktopCheckTask = Task { [weak self] in
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled else { return }
                    self?.nativeDesktopChanged()
                }
            } else {
                desktopCheckAttempts = 0
                unlockDesktopChecks = 0
            }
        }
    }

    func screenParametersChanged() {
        // A display that left can no longer hold Stagehand away, and a new one starts home.
        if desktopScope.bind(displays: desktopScope.connectedDisplays), isRunning, isSuspended {
            nativeDesktopChanged()
        }
        guard isRunning else { return }
        let previousDisplays = Set(state.displays.ids)
        let arrangement = displayArrangement
        // At once, even while away: a layout must never target a display that left.
        guard applyDisplays(arrangement, anchoringNewDisplays: false), !isSuspended else { return }
        diagnostics.record("screen_parameters_changed", details: [
            "builtInDisplay": String(arrangement.builtIn != nil),
            "screenCount": String(arrangement.displays.count)
        ])
        ribbonMotion.cancel()
        focusBorder.reset()
        displayCheckTask?.cancel()
        displayCheckTask = nil
        guard Set(state.displays.ids) != previousDisplays else {
            enqueue(.preferences)
            return
        }
        let delay = displayCheckDelay
        displayCheckTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.displayCheckTask = nil
            self.displayArrangementSettled()
        }
    }

    func displayArrangementSettled() {
        guard isManaging, applyDisplays(displayArrangement, anchoringNewDisplays: true) else { return }
        enqueue(.preferences)
    }

    func confirmHomeDesktop() -> Bool {
        guard desktopScope.refresh() == .home else {
            nativeDesktopChanged()
            return false
        }
        return true
    }
}
