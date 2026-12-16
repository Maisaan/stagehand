import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func wireNavigation() {
        input.reverseShortcutSwipeDirection = reverseShortcutSwipeDirection
        onTileChangeRefused = { [weak self] refusal in self?.showTileRefusal(refusal) }
        input.onAction = { [weak self] action in self?.navigateFromKeyboard(action) }
        input.onGesture = { [weak self] event in self?.handleGesture(event) }
        overlays.onFocusWindow = { [weak self] id, spaceIndex in
            guard let self else { return }
            if let spaceIndex { self.focusWindow(id, inSpace: spaceIndex) } else { self.focusWindow(id) }
        }
        overlays.onSelectSpace = { [weak self] index in self?.navigate(.goToSpace(index: index)) }
        overlays.onShareWindow = { [weak self] id, index in
            self?.shareMembership(windowID: id, spaceIndex: index)
        }
        overlays.onRemoveWindow = { [weak self] id, spaceIndex in
            guard let self else { return }
            if let spaceIndex {
                self.removeMembership(windowID: id, fromSpaceIndex: spaceIndex)
            } else {
                self.removeMembership(windowID: id)
            }
        }
        overlays.navigationDisplays = { [weak self] in self?.navigationDisplays() ?? [] }
        overlays.spaceBorderColor = { [weak self] index in self?.focusBorderColor(forSpace: index) ?? BorderView.defaultColor }
        placeholders.onClick = { [weak self] id, display in self?.placeholderClicked(windowID: id, on: display) }
        overlays.fileExplorerHotCornerEnabled = fileExplorerHotCornerEnabled
        overlays.canRevealNavigation = { [weak self] in
            guard let self, self.isRunning, !self.isSuspended else { return false }
            return self.desktopScope.refresh() == .home
        }
        pointer.onCarriesDropChanged = { InputController.setHeldClickCarriesDrop($0) }
        // Answered every time: a report made before the trackpad saw the button go down
        // was ignored there, and the tracker reports each press only once.
        input.onDropCheckRequested = { [weak self] in
            guard let self, self.pointer.isDragAndDrop else { return }
            InputController.setHeldClickCarriesDrop(true)
        }
        pointer.onDragAndDropEnded = { [weak self] details in
            self?.diagnostics.record("drag_and_drop_ended", details: details)
        }
        overlays.pointerCarriesDrop = { [weak self] in
            guard let self else { return false }
            return self.pointer.isButtonDown && self.pointer.isDragAndDrop
        }
        overlays.setBorderColor(focusBorderColor)
        updateShortcutHints()
    }

    func wireWindowLifecycle() {
        input.onStatusChange = { [weak self] in self?.updateInputStatus() }
        windowSystem.onChange = { [weak self] in self?.scheduleRefresh() }
        // A new window is what a launch waits for; moves and resizes come in bursts
        // and keep the debounce.
        windowSystem.onWindowCreated = { [weak self] in self?.scheduleRefresh(immediately: true) }
        windowSystem.onApplicationTerminated = { [weak self] pid in
            self?.applicationTerminated(pid: pid)
        }
        windowSystem.onWindowDestroyed = { [weak self] id in
            self?.windowDestroyed(windowID: id)
        }
        windowSystem.onWindowMiniaturized = { [weak self] id in
            self?.windowMiniaturized(windowID: id)
        }
        windowSystem.onWindowDeminiaturized = { [weak self] id in
            self?.windowDeminiaturized(windowID: id)
        }
        windowSystem.onApplicationResponsivenessChange = { [weak self] pid, change, duration in
            self?.applicationResponsivenessChanged(pid: pid, change: change, after: duration)
        }
        windowSystem.onFocusedWindowChange = { [weak self] id in self?.observedFocusChanged(windowID: id) }
        windowSystem.onTitleChange = { [weak self] id, title in self?.windowTitleChanged(windowID: id, title: title) }
    }

    func wireWindowObservation() {
        windowSystem.wantsObservedFocus = { [weak self] in
            guard let self else { return false }
            return self.isRunning && !self.isSuspended && !self.changes.isProcessing && self.gestureBase == nil
        }
        windowSystem.wantsFrameChange = { [weak self] in
            guard let self else { return false }
            return self.isRunning && !self.isSuspended && !self.isLayingOutWindows && !self.ribbonMotion.isRunning
                && self.gestureBase == nil && self.focusBorder.windowID != nil
        }
        windowSystem.wantsInventory = { [weak self] in
            guard let self else { return false }
            return !self.changes.isProcessing && !self.ribbonMotion.isRunning && self.gestureBase == nil
        }
        windowSystem.onSheetChange = { [weak self] id in
            // Redraw from the last frame: reading it now would wait on the app mid-animation.
            guard let self, self.isRunning, !self.isSuspended,
                  self.focusBorder.windowID == id, self.state.focusedWindowID == id,
                  let frame = self.focusBorder.frame else { return }
            if self.diagnostics.isEnabled {
                let sheet = self.windowSystem.attachedSheet(windowID: id, over: frame)
                self.diagnostics.record("focused_sheet_changed", details: [
                    "windowID": id,
                    "outline": sheet.map { $0.avoidsOverlay ? "suppressed" : "visible" } ?? "noPlacement"
                ])
            }
            self.updateFocusBorder(windowID: id, frame: frame, refreshShape: false)
        }
        windowSystem.onFrameChange = { [weak self] id, frame in
            guard let self, self.windowSystem.wantsFrameChange?() == true,
                  self.focusBorder.windowID == id, self.state.focusedWindowID == id else { return }
            guard self.desktopScope.refresh() == .home else {
                self.nativeDesktopChanged()
                return
            }
            // Geometry follows native notifications immediately. Corner metadata is
            // refreshed by the coalesced reconciliation after the resize settles.
            self.updateFocusBorder(windowID: id, frame: frame, refreshShape: false)
        }
        windowSystem.onAccessoryActivation = { [weak self] pid in
            guard let self, self.isRunning, !self.isSuspended, let focused = self.focusedWindow,
                  let anchor = self.windowSystem.frame(windowID: focused.id),
                  let bounds = self.availableFrame else { return }
            self.windowSystem.centerCompanionPanel(pid: pid, over: anchor, within: bounds)
        }
        windowSystem.onNativeDesktopChange = { [weak self] in
            self?.nativeDesktopChanged()
        }
        windowSystem.onScreenParametersChange = { [weak self] in
            self?.screenParametersChanged()
        }
        desktopScope.onReadings = { [weak self] readings in self?.recordNativeSpaceReadings(readings) }
        windowSystem.focusDiagnosticsEnabled = diagnosticLoggingEnabled
    }

    func startMainThreadMonitors() {
        mainThreadWatchdog = MainThreadWatchdog { [weak self] waited, activity, measured in
            guard let self else { return }
            let last = self.diagnostics.lastEvent
            self.diagnostics.record("main_thread_stall", details: [
                "waitedMilliseconds": String(waited),
                "activity": activity,
                "lastEvent": last?.name ?? "none",
                "lastEventAgeMilliseconds": last.map {
                    String(Int((ProcessInfo.processInfo.systemUptime - $0.uptime) * 1_000))
                } ?? "none",
                "running": String(self.isRunning),
                "ribbonMoving": String(self.ribbonMotion.isRunning),
                "changeRunning": String(self.changes.isProcessing)
            ].merging(measured) { current, _ in current })
        }
        resourceSampler = ResourceSampler { [weak self] name, details in
            // The launch event ages out of a long-running session's log.
            self?.diagnostics.record(name, details: details.merging(BuildIdentity.running.diagnosticDetails) { value, _ in value })
        }
        mainThreadWatchdog?.setEnabled(diagnosticLoggingEnabled)
        resourceSampler?.setEnabled(diagnosticLoggingEnabled)
    }

    func wireFocusGate(shortcutBindings: [ShortcutBinding]) {
        focusGate.onNavigationAction = { [weak self] action in self?.navigateFromKeyboard(action) }
        focusGate.setShortcutBindings(shortcutBindings)
        focusGate.setPendingGestureCompletionCheck { InputController.hasPendingGestureCompletion() }
        focusGate.onBeforeKeyboardEvent = { [weak self] in
            guard let self, self.isRunning, !self.isSuspended else { return }
            while let completion = self.input.takePendingGestureCompletion() {
                InputArrival.delivering(completion.arrival) {
                    self.finishGesture(
                        axis: completion.axis,
                        displacement: completion.displacement,
                        velocity: completion.velocity,
                        recognizerAction: completion.recognizerAction,
                        mode: completion.mode
                    )
                }
            }
        }
        focusGate.onAvailabilityChanged = { [weak self] in self?.updateInputStatus() }
        (input as? InputController)?.navigationChordsHandledByTap = { [weak self] in self?.focusGate.isAvailable ?? false }
        focusGate.onInputDiscarded = { [weak self] count in
            self?.diagnostics.record("held_input_discarded", details: ["eventCount": String(count)])
            self?.warning = "Stagehand couldn't confirm the new window, so it did not send \(count) buffered key \(count == 1 ? "event" : "events"). Check your last input."
            NSSound.beep()
        }
        // The gate has already dropped any held keys, the only thing the deadline
        // protects. The switch itself keeps going: an expired timer means the system
        // was slow, not that Stagehand lost track of its windows.
        focusGate.onTransferExpired = { [weak self] token in
            guard let self else { return }
            self.expiredTokens.insert(token)
            self.diagnostics.record("input_transfer_expired", details: [
                "token": String(token),
                "changeRunning": String(self.changes.isProcessing)
            ])
        }
    }

    func observeSessionNotifications() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemWillSleep() }
        }
        // Unlocking the screen posts no NSWorkspace notification. Without this, a
        // long lock leaves resume to the 5 s backoff check.
        unlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenUnlocked() }
        }
        lockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.desktopScope.invalidate()
                self?.diagnostics.record("screen_locked", details: [
                    "running": String(self?.isRunning ?? false)
                ])
            }
        }
    }
}
