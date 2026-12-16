import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    func observeApplication(_ element: AXUIElement, pid: pid_t) {
        guard observers[pid] == nil else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, changedWindow, notification, context in
            guard let context else { return }
            // This observer is attached exclusively to the main run loop.
            MainActor.assumeIsolated {
                let owner = Unmanaged<WindowSystem>.fromOpaque(context).takeUnretainedValue()
                guard owner.started else { return }
                let name = notification as String
                MainThreadActivity.during("axCallback \(name) pid=\(AccessibilityClient.pid(of: changedWindow))") {
                    if owner.focusDiagnosticsEnabled {
                        var pid: pid_t = 0
                        _ = AXUIElementGetPid(changedWindow, &pid)
                        windowSystemLogger.notice("Discovery t=\(ProcessInfo.processInfo.systemUptime, privacy: .public) AX=\(name, privacy: .public) pid=\(pid, privacy: .public)")
                    }
                    if name == kAXSheetCreatedNotification {
                        owner.sheetCreated(changedWindow)
                        return
                    }
                    if let id = MainThreadActivity.during("identify window", { owner.windowID(owningSheet: changedWindow) }) {
                        if name == kAXUIElementDestroyedNotification {
                            owner.detachSheet(from: id, reason: "destroyed")
                        } else {
                            owner.refreshSheet(of: id)
                        }
                        return
                    }
                    if name == kAXMovedNotification || name == kAXResizedNotification
                        || name == kAXWindowMiniaturizedNotification || name == kAXWindowDeminiaturizedNotification {
                        owner.invalidateParkCheck(for: changedWindow)
                    }
                    if let availabilityChange = windowAvailabilityChange(for: name),
                       let id = owner.identifiedWindowID(changedWindow) {
                        owner.trackedStateGeneration &+= 1
                        switch availabilityChange {
                        case .destroyed:
                            owner.windows.removeValue(forKey: id)
                            try? owner.recoveryJournal.remove(windowID: id)
                            owner.interruptedWindowIDs.remove(id)
                            owner.onWindowDestroyed?(id)
                        case .minimized:
                            owner.onWindowMiniaturized?(id)
                            return
                        case .restored:
                            owner.completeDeferredRecovery(windowID: id)
                            owner.onWindowDeminiaturized?(id)
                            return
                        }
                    }
                    if name == kAXTitleChangedNotification,
                       let id = owner.identifiedWindowID(changedWindow),
                       let tracked = owner.windows[id], tracked.isAdmitted {
                        // Terminals and browsers retitle often. Update the one record
                        // instead of rescanning every window of every app.
                        owner.readTitleOffMain(windowID: id, element: changedWindow)
                        return
                    }
                    if name == kAXFocusedWindowChangedNotification { owner.reportCurrentFocus() }
                    if owner.onFrameChange != nil,
                       name == kAXMovedNotification || name == kAXResizedNotification,
                       owner.wantsFrameChange?() ?? true,
                       let id = owner.identifiedWindowID(changedWindow),
                       let frame = owner.accessibility.readFrame(changedWindow) {
                        MainThreadActivity.during("frame change consumer") { owner.onFrameChange?(id, frame) }
                    }
                    if name == kAXWindowCreatedNotification {
                        owner.windowCreatedAt[AccessibilityClient.pid(of: changedWindow)] = .now
                    }
                    if name == kAXWindowCreatedNotification, let created = owner.onWindowCreated {
                        created()
                    } else {
                        owner.onChange?()
                    }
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
            windows[id]?.observationComplete = observeWindow(element, observer: observer)
        }
    }

    /// Registers on the app's own queue and applies the result on the main actor.
    /// Returns whether a subscription is still pending; false also when the
    /// observer was replaced or removed while the registration ran.
    private func registerApplicationNotifications(element: AXUIElement, pid: pid_t) async -> Bool {
        guard let observer = observers[pid], let pending = applicationObservations[pid]?.pending,
              !pending.isEmpty else { return false }
        let queue = observationQueues[pid] ?? DispatchQueue(label: "app.stagehand.observation.\(pid)",
                                                            qos: .userInitiated)
        observationQueues[pid] = queue
        let request = ObservationRequest(observer: observer, element: element,
                                         context: Unmanaged.passUnretained(self).toOpaque())
        let diagnostics = focusDiagnosticsEnabled
        let statuses = await withCheckedContinuation { continuation in
            queue.async {
                var statuses: [String: AXError] = [:]
                for name in pending {
                    let status = AXObserverAddNotification(request.observer, request.element,
                                                           name as CFString, request.context)
                    if diagnostics { windowSystemLogger.notice("Discovery observe pid=\(pid, privacy: .public) AX=\(name, privacy: .public) status=\(status.rawValue, privacy: .public)") }
                    statuses[name] = status
                }
                continuation.resume(returning: statuses)
            }
        }
        // A pause or an app relaunch tore this observer down while the
        // registration ran. Its run-loop source is gone, so nothing it
        // subscribed can be delivered.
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

    /// Registers once right away, then retries an app that keeps answering
    /// .cannotComplete for as long as it runs, but at a widening interval, and
    /// requests a rescan only when a subscription actually registered.
    /// Rescanning on every failed attempt kept the whole system scanning every
    /// few seconds for one unresponsive app.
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
                // Discover windows that appeared before registration succeeded.
                // The scan that created the observer no longer waits for the
                // first registration, so this covers the first attempt too.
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
            // With its run-loop source gone the observer can deliver nothing more, so
            // the callback's context is safe. The unsubscriptions are round trips to
            // the app, each answered at the messaging timeout once the app is busy or
            // gone; they run on the app's registration queue, as the subscriptions do.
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
            // Its subscriptions went with the observer; a new one finds the sheet again.
            if windows[id]?.sheet != nil {
                windows[id]?.sheet = nil
                onSheetChange?(id)
            }
        }
    }

    /// An observer's subscriptions, removed off the main thread after its source.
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

    func observeWindow(_ element: AXUIElement, observer: AXObserver) -> Bool {
        let context = Unmanaged.passUnretained(self).toOpaque()
        var complete = true
        let pid = AccessibilityClient.pid(of: element)
        for name in Self.windowNotifications {
            // Not sent to an app that is not answering; the scan registers again once it answers.
            let status = MainThreadActivity.during("observe \(name) pid=\(pid)") {
                responsiveness.call(pid: pid, .read) { AXObserverAddNotification(observer, element, name as CFString, context) }
            }
            if status != .success, status != .notificationAlreadyRegistered { complete = false }
        }
        return complete
    }

    /// Removal of a notification that was never added, or of a dead element, fails
    /// harmlessly; the point is that no live subscription outlasts its element.
    func unobserveWindow(_ element: AXUIElement, observer: AXObserver) {
        for name in Self.windowNotifications {
            AXObserverRemoveNotification(observer, element, name as CFString)
        }
    }

    func observationQueue(pid: pid_t) -> DispatchQueue {
        if let queue = observationQueues[pid] { return queue }
        let queue = DispatchQueue(label: "app.stagehand.observation.\(pid)", qos: .userInitiated)
        observationQueues[pid] = queue
        return queue
    }
}
