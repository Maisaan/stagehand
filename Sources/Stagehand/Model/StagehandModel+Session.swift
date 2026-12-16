import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func systemWillSleep() {
        desktopScope.invalidate()
        guard isRunning else { return }
        diagnostics.record("system_will_sleep", details: workspaceDetails())
        guard !isSuspended else { return }
        cancelChanges(reason: "system_will_sleep")
        refreshTask?.cancel()
        refreshForceLayout = false
        resumeRefreshBegan = nil
        observedFocusTask?.cancel()
        ribbonMotion.cancel()
        presentationFrames = nil
        resetGestureTracking()
        focusGate.cancelAll()
        workspaceRestoration.rollBack(state: &state, windowIDs: windows.map(\.id),
                                      trackedWindowIDs: windowSystem.trackedWindowIDs)
        pointerInteraction = nil
        frameMemory.forgetAll()
        preferencesNeedLayout = true
        onStateChange?()
    }

    @discardableResult
    func recoverInterruptedSession() -> Bool {
        guard accessibilityGranted else { return false }
        let interrupted = windowSystem.recoverInterruptedSession()
        if !isRunning, windowSystem.hasPendingRecovery { armRecoveryWatch() }
        if interrupted {
            diagnostics.record("crash_recovery", details: [
                "pending": String(windowSystem.hasPendingRecovery),
                "pendingIDs": windowSystem.pendingRecoveryWindowIDs.sorted().joined(separator: ",")
            ])
            if windowSystem.hasPendingRecovery {
                showRecoveryWarning("Stagehand found an earlier window session but couldn't restore every window. Try Start after its apps respond or the other Stagehand instance exits.")
            } else {
                warning = "Stagehand restored windows after an interrupted session. Press Start when you're ready."
            }
        }
        return interrupted
    }

    func start() { start(automaticRecovery: false) }

    func start(automaticRecovery: Bool) {
        if !automaticRecovery {
            automaticResumeTask?.cancel()
            automaticResumeTask = nil
            automaticResumeAttempted = false
            recoveryInProgress = false
            if !isRunning { desktopScope.reset() }
        }
        refreshPermissions()
        guard accessibilityGranted else {
            diagnostics.record("start_failed", details: ["reason": "accessibility_permission_missing"])
            warning = "Allow Stagehand in Accessibility settings, then start it again."
            return
        }
        guard !isRunning else { return }
        guard let (arrangement, waitingPIDs) = startPreconditions() else { return }
        warning = nil
        if !waitingPIDs.isEmpty {
            diagnostics.record("start_with_applications_set_aside", details: [
                "pids": waitingPIDs.map(String.init).sorted().joined(separator: ","),
                "apps": Self.bundleIdentifiers(waitingPIDs).joined(separator: ",")
            ])
            setAsidePIDs = waitingPIDs
            updateSetAsideNotice()
        }
        overlays.hide()
        windows = MainThreadActivity.during("start scan") { windowSystem.start() }
            .filter { !setAsidePIDs.contains($0.pid) }
        restoreSavedLayoutOnce()
        applyDisplays(arrangement, anchoringNewDisplays: true)
        adoptScannedWindows()
        beginManaging(automaticRecovery: automaticRecovery)
    }

    private func startPreconditions() -> (arrangement: DisplayArrangement, waitingPIDs: Set<pid_t>)? {
        _ = windowSystem.recoverInterruptedSession()
        let pendingPIDs = Dictionary(grouping: windowSystem.pendingRecoveryWindowIDs) {
            windowSystem.recoveryPID(windowID: $0) ?? 0
        }
        let waitingPIDs = Set(pendingPIDs.keys.filter { $0 > 0 && windowSystem.isApplicationNotAnswering(pid: $0) })
        let blockingPIDs = Set(pendingPIDs.keys).subtracting(waitingPIDs)
        guard blockingPIDs.isEmpty else {
            let names = Self.applicationNames(blockingPIDs)
            diagnostics.record("start_failed", details: [
                "reason": "window_recovery_pending",
                "pendingIDs": pendingPIDs.filter { blockingPIDs.contains($0.key) }.values.flatMap { $0 }.sorted()
                    .joined(separator: ","),
                "apps": Self.bundleIdentifiers(blockingPIDs).joined(separator: ",")
            ])
            showRecoveryWarning("Stagehand couldn't restore every window from its interrupted session"
                + (names.isEmpty ? "" : " (\(names.joined(separator: ", ")))")
                + ". Try Start again when their apps respond.")
            return nil
        }
        let arrangement = displayArrangement
        guard arrangement.managedDisplays.isManageable else {
            diagnostics.record("start_failed", details: [
                "reason": "display_arrangement_unsupported", "screenCount": String(arrangement.displays.count)
            ])
            warning = Self.unsupportedArrangementWarning
            return nil
        }
        guard desktopScope.bindToCurrentDesktop() else {
            diagnostics.record("start_failed", details: ["reason": "desktop_unavailable"])
            warning = "Stagehand couldn't identify the current macOS Desktop, so it left your windows unchanged."
            return nil
        }
        return (arrangement, waitingPIDs)
    }

    private func restoreSavedLayoutOnce() {
        if !savedLayoutConsidered {
            savedLayoutConsidered = true
            if state.spaces.allSatisfy(\.windowIDs.isEmpty), let layoutStore {
                switch layoutStore.load(windows: windows) {
                case .restored(let saved, let savedHeights):
                    state = saved
                    preferredHeights.merge(savedHeights) { current, _ in current }
                    diagnostics.record("layout_restored", details: [
                        "windowCount": String(Set(saved.spaces.flatMap(\.windowIDs)).count),
                        "activeSpace": String(saved.activeSpaceIndex + 1)
                    ])
                case .unavailable(let reason):
                    diagnostics.record("layout_not_restored", details: [
                        "reason": reason, "discoveredWindowCount": String(windows.count)
                    ])
                }
            }
        }
    }

    private func adoptScannedWindows() {
        preferredHeights = Dictionary(windows.map { ($0.id, preferredHeights[$0.id] ?? $0.frame.height) },
                                      uniquingKeysWith: { first, _ in first })
        workspaceRestoration.reconcile(state: &state, windowIDs: windows.map(\.id),
                                       trackedWindowIDs: windowSystem.trackedWindowIDs,
                                       initialWidthFractions: initialWidthFractions(for: windows),
                                       displayOfWindow: displayOfNewWindows(windows))
        minimizedWindowIDs.subtract(windows.map(\.id))
        if let focused = windowSystem.focusedWindowID() {
            let space = managedDisplay(holdingWindow: focused)
                .flatMap { state.spaceIndex(followingFocusTo: focused, onDisplay: $0) } ?? state.activeSpaceIndex
            state.focus(windowID: focused, inSpace: space)
            focusHistory.record(windowID: focused)
        }
    }

    private func beginManaging(automaticRecovery: Bool) {
        isRunning = true
        preferences.removeObject(forKey: Self.lastSessionEndKey)
        startAfterRecovery = false
        disarmRecoveryWatch()
        recoveryInProgress = automaticRecovery
        isSuspended = false
        state.isPaused = false
        input.gesturesEnabled = gesturesEnabled
        input.shortcutSwipesEnabled = shortcutSwipesEnabled
        focusGate.start()
        input.start()
        pointer.start()
        updateInputStatus()
        diagnostics.record("started", details: workspaceDetails())
        enqueue(.refresh)
        for pid in setAsidePIDs where !windowSystem.isApplicationNotAnswering(pid: pid) {
            rejoinApplication(pid: pid)
        }
        onStateChange?()
    }

    func pause() {
        stop(reason: "manual", automatic: false)
    }

    static func bundleIdentifiers(_ pids: Set<pid_t>) -> [String] {
        pids.sorted().map { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier ?? "pid \($0)" }
    }

    static func applicationNames(_ pids: Set<pid_t>) -> [String] {
        pids.sorted().map { pid in
            let app = NSRunningApplication(processIdentifier: pid)
            return app?.localizedName ?? app?.bundleIdentifier ?? "pid \(pid)"
        }
    }

    func stop(reason: String, automatic: Bool, details: [String: String] = [:]) {
        automaticResumeTask?.cancel()
        automaticResumeTask = nil
        guard isRunning else { return }
        var context = workspaceDetails()
        context["reason"] = reason
        context.merge(details) { _, new in new }
        diagnostics.record(
            automatic ? "automatic_pause" : "paused",
            details: context
        )
        let windowsReachable = !isSuspended
        setAsidePIDs.removeAll()
        updateSetAsideNotice()
        preferences.set(reason, forKey: Self.lastSessionEndKey)
        isRunning = false
        isSuspended = false
        state = workspaceRestoration.pause(state: state, windowIDs: windows.map(\.id),
                                           trackedWindowIDs: windowSystem.trackedWindowIDs)
        layoutSaveTask?.cancel()
        layoutSaveTask = nil
        saveLayout()
        stopSessionWork(reason: reason, automatic: automatic)
        windowSystem.stop(windowsReachable: windowsReachable)
        if windowSystem.hasPendingRecovery {
            diagnostics.record("restore_deferred", details: [
                "windowsReachable": String(windowsReachable),
                "pendingIDs": windowSystem.pendingRecoveryWindowIDs.sorted().joined(separator: ",")
            ])
            armRecoveryWatch()
        }
        frameMemory.forgetAll()
        recoveryInProgress = false
        if automatic {
            resumeAfterAutomaticPause(reason: reason)
        } else {
            automaticResumeAttempted = false
        }
        if let warning { overlays.showWarning(warning) }
        onStateChange?()
    }

    private func stopSessionWork(reason: String, automatic: Bool) {
        ribbonMotion.cancel()
        presentationFrames = nil
        resetGestureTracking()
        cancelChanges(reason: reason)
        expiredTokens.removeAll()
        refreshTask?.cancel()
        refreshForceLayout = false
        resumeRefreshBegan = nil
        observedFocusTask?.cancel()
        desktopCheckTask?.cancel()
        desktopCheckAttempts = 0
        displayCheckTask?.cancel()
        displayCheckTask = nil
        managedDisplays = nil
        if !automatic { desktopScope.reset() }
        pointerInteraction = nil
        preferencesNeedLayout = false
        focusGate.cancelAll()
        focusGate.stop()
        input.stop()
        pointer.stop()
        focusBorder.reset()
        overlays.hide()
        emptySpace.release()
        clearContestedWindows()
    }

    private func resumeAfterAutomaticPause(reason: String) {
        if automaticResumeAttempted {
            extendWarning(with: " Press Start to retry.", otherwise: "Stagehand paused and restored your windows.")
        } else {
            automaticResumeAttempted = true
            let generation = changes.generation
            automaticResumeTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, !self.isRunning, self.changes.generation == generation else { return }
                self.automaticResumeTask = nil
                self.diagnostics.record("automatic_resume_attempt", details: ["reason": reason])
                self.start(automaticRecovery: true)
                if !self.isRunning {
                    self.diagnostics.record("automatic_resume_failed")
                    self.extendWarning(with: " Press Start to retry.", otherwise: "Stagehand couldn't resume automatically.")
                }
            }
        }
    }

    func scheduleLayoutSave() {
        guard layoutStore != nil, layoutSaveTask == nil else { return }
        layoutSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self else { return }
            self.layoutSaveTask = nil
            guard self.isRunning else { return }
            self.saveLayoutInBackground()
        }
    }

    func saveLayoutInBackground() {
        guard let layoutStore else { return }
        layoutStore.saveInBackground(state, windows: windows, preferredHeights: preferredHeights) { [weak self] error in
            let message = error.localizedDescription
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.diagnostics.record("layout_save_failed", details: ["error": message])
                    NSLog("Stagehand layout save failed: %@", message)
                }
            }
        }
    }

    func saveLayout() {
        guard let layoutStore else { return }
        do {
            try MainThreadActivity.during("layout save") {
                try layoutStore.save(state, windows: windows, preferredHeights: preferredHeights)
            }
        } catch {
            diagnostics.record("layout_save_failed", details: ["error": error.localizedDescription])
            NSLog("Stagehand layout save failed: %@", error.localizedDescription)
        }
    }

    func shutDown() {
        stop(reason: "application_termination", automatic: false)
        diagnostics.flush()
    }
}
