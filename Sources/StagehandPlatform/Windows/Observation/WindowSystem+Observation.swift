import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    func observeApplication(_ element: AXUIElement, pid: pid_t) {
        guard observers[pid] == nil else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, changedWindow, notification, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let owner = Unmanaged<WindowSystem>.fromOpaque(context).takeUnretainedValue()
                guard owner.started else { return }
                let name = notification as String
                MainThreadActivity.during("axCallback \(name) pid=\(AccessibilityClient.pid(of: changedWindow))") {
                    owner.handleAccessibilityNotification(name, element: changedWindow)
                }
            }
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let observer = created else { return }
        observers[pid] = observer
        applicationObservations[pid] = ApplicationObservation()
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        scheduleApplicationRegistration(element: element, pid: pid)
        for id in Array(windows.keys) where windows[id]?.record.pid == pid {
            guard let element = windows[id]?.element else { continue }
            observeWindowOffMain(windowID: id, element: element, observer: observer, pid: pid)
        }
    }

    private func handleAccessibilityNotification(_ name: String, element changedWindow: AXUIElement) {
        if focusDiagnosticsEnabled {
            var pid: pid_t = 0
            _ = AXUIElementGetPid(changedWindow, &pid)
            windowSystemLogger.notice("Discovery t=\(ProcessInfo.processInfo.systemUptime, privacy: .public) AX=\(name, privacy: .public) pid=\(pid, privacy: .public)")
        }
        if name == kAXSheetCreatedNotification {
            sheetCreated(changedWindow)
            return
        }
        if let id = MainThreadActivity.during("identify window", { windowID(owningSheet: changedWindow) }) {
            if name == kAXUIElementDestroyedNotification {
                detachSheet(from: id, reason: "destroyed")
            } else {
                refreshSheet(of: id)
            }
            return
        }
        if name == kAXMovedNotification || name == kAXResizedNotification
            || name == kAXWindowMiniaturizedNotification || name == kAXWindowDeminiaturizedNotification {
            invalidateParkCheck(for: changedWindow)
        }
        if let availabilityChange = windowAvailabilityChange(for: name),
           let id = identifiedWindowID(changedWindow) {
            trackedStateGeneration &+= 1
            switch availabilityChange {
            case .destroyed:
                windows.removeValue(forKey: id)
                recovery.discard(windowID: id)
                onWindowDestroyed?(id)
            case .minimized:
                onWindowMiniaturized?(id)
                return
            case .restored:
                completeDeferredRecovery(windowID: id)
                onWindowDeminiaturized?(id)
                return
            }
        }
        if name == kAXTitleChangedNotification,
           let id = identifiedWindowID(changedWindow),
           let tracked = windows[id], tracked.isAdmitted {
            readTitleOffMain(windowID: id, element: changedWindow)
            return
        }
        if name == kAXFocusedWindowChangedNotification { reportCurrentFocus() }
        if onFrameChange != nil,
           name == kAXMovedNotification || name == kAXResizedNotification,
           let id = identifiedWindowID(changedWindow),
           wantsFrameChange?(id) ?? true {
            readFrameChangeOffMain(windowID: id, element: changedWindow)
        }
        if name == kAXWindowCreatedNotification {
            windowCreatedAt[AccessibilityClient.pid(of: changedWindow)] = .now
        }
        if name == kAXWindowCreatedNotification, let created = onWindowCreated {
            created()
        } else {
            onChange?()
        }
    }

    private func registerApplicationNotifications(element: AXUIElement, pid: pid_t) async -> Bool {
        guard let observer = observers[pid], let pending = applicationObservations[pid]?.pending,
              !pending.isEmpty else { return false }
        let queue = observationQueue(pid: pid)
        let request = ObservationRequest(observer: observer, element: element,
                                         context: Unmanaged.passUnretained(self).toOpaque())
        let diagnostics = focusDiagnosticsEnabled
        let statuses = await WindowQueues.result(on: queue) {
            var statuses: [String: AXError] = [:]
            for name in pending {
                let status = AXObserverAddNotification(request.observer, request.element,
                                                       name as CFString, request.context)
                if diagnostics { windowSystemLogger.notice("Discovery observe pid=\(pid, privacy: .public) AX=\(name, privacy: .public) status=\(status.rawValue, privacy: .public)") }
                statuses[name] = status
            }
            return statuses
        }
        guard observers[pid] === observer, var registration = applicationObservations[pid] else { return false }
        let retry = registration.register { statuses[$0] ?? .cannotComplete }
        applicationObservations[pid] = registration
        return retry
    }

    struct ObservationRequest: @unchecked Sendable {
        let observer: AXObserver
        let element: AXUIElement
        let context: UnsafeMutableRawPointer
    }

    private func scheduleApplicationRegistration(element: AXUIElement, pid: pid_t) {
        let delays = WindowTuning.observationRetryDelaysMilliseconds
        observationRetries[pid]?.cancel()
        observationRetries[pid] = Task { @MainActor [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                if attempt > 0 {
                    let delay = delays[min(attempt - 1, delays.count - 1)]
                    do { try await Task.sleep(for: .milliseconds(delay)) }
                    catch { return }
                }
                guard let self, self.started, !Task.isCancelled else { return }
                guard let app = NSRunningApplication(processIdentifier: pid), ProcessLiveness.isLive(app) else {
                    self.removeObserver(pid: pid)
                    return
                }
                let pendingBefore = self.applicationObservations[pid]?.pending
                let retry = await self.registerApplicationNotifications(element: element, pid: pid)
                guard !Task.isCancelled else { return }
                if self.applicationObservations[pid]?.pending != pendingBefore { self.onChange?() }
                if !retry { break }
                attempt += 1
            }
            self?.observationRetries.removeValue(forKey: pid)
        }
    }

    func removeObserver(pid: pid_t) {
        launchDiscovery.cancel(pid: pid)
        windowCreatedAt.removeValue(forKey: pid)
        observationRetries.removeValue(forKey: pid)?.cancel()
        let queue = observationQueues.removeValue(forKey: pid)
        let registration = applicationObservations.removeValue(forKey: pid)
        if let observer = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            let removal = ObserverRemoval(
                observer: observer, appElement: AXUIElementCreateApplication(pid),
                applicationNotifications: registration?.registered ?? [],
                windowElements: windows.values.filter { $0.record.pid == pid }.map(\.element),
                sheetElements: windows.values.compactMap { $0.record.pid == pid ? $0.sheet?.element : nil }
            )
            (queue ?? WindowQueues.scan).async { removal.perform() }
        }
        for id in Array(windows.keys) where windows[id]?.record.pid == pid {
            windows[id]?.observationComplete = false
            windows[id]?.observationInFlight = false
            if windows[id]?.sheet != nil {
                windows[id]?.sheet = nil
                onSheetChange?(id)
            }
        }
    }

    private struct ObserverRemoval: @unchecked Sendable {
        let observer: AXObserver
        let appElement: AXUIElement
        let applicationNotifications: [String]
        let windowElements: [AXUIElement]
        let sheetElements: [AXUIElement]

        func perform() {
            for name in applicationNotifications {
                AXObserverRemoveNotification(observer, appElement, name as CFString)
            }
            for element in windowElements {
                for name in WindowSystem.windowNotifications {
                    AXObserverRemoveNotification(observer, element, name as CFString)
                }
            }
            for element in sheetElements {
                for name in WindowSystem.sheetNotifications {
                    AXObserverRemoveNotification(observer, element, name as CFString)
                }
            }
        }
    }

    nonisolated private static let windowNotifications = [
        kAXUIElementDestroyedNotification, kAXMovedNotification, kAXResizedNotification,
        kAXTitleChangedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification
    ]

    func observeWindowOffMain(windowID id: String, element: AXUIElement, observer: AXObserver, pid: pid_t) {
        guard windows[id]?.observationInFlight != true else { return }
        windows[id]?.observationInFlight = true
        let request = ObservationRequest(observer: observer, element: element,
                                         context: Unmanaged.passUnretained(self).toOpaque())
        let responsiveness = self.responsiveness
        observationQueue(pid: pid).async { [weak self] in
            var complete = true
            for name in Self.windowNotifications {
                let status = responsiveness.call(pid: pid, .read) {
                    AXObserverAddNotification(request.observer, request.element, name as CFString, request.context)
                }
                if status != .success, status != .notificationAlreadyRegistered { complete = false }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.completeWindowObservation(windowID: id, element: request.element,
                                                    observer: request.observer, pid: pid, complete: complete)
                }
            }
        }
    }

    func completeWindowObservation(windowID id: String, element: AXUIElement,
                                   observer: AXObserver, pid: pid_t, complete: Bool) {
        guard let tracked = windows[id], CFEqual(tracked.element, element) else { return }
        windows[id]?.observationInFlight = false
        guard started, observers[pid] === observer else { return }
        windows[id]?.observationComplete = complete
    }

    func unobserveWindowOffMain(_ element: AXUIElement, observer: AXObserver, pid: pid_t) {
        let request = ObservationRequest(observer: observer, element: element,
                                         context: Unmanaged.passUnretained(self).toOpaque())
        observationQueue(pid: pid).async {
            for name in Self.windowNotifications {
                AXObserverRemoveNotification(request.observer, request.element, name as CFString)
            }
        }
    }

    func observationQueue(pid: pid_t) -> DispatchQueue {
        if let queue = observationQueues[pid] { return queue }
        let queue = DispatchQueue(label: "app.stagehand.observation.\(pid)", qos: .userInitiated)
        observationQueues[pid] = queue
        return queue
    }
}
