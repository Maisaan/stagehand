import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    public func focusedWindowID() -> String? {
        let id = NSApp?.isActive == true
            ? nativeWindows.focusedWindowID
            : resolveFocus(focusReader().read())
        lastObservedFocusedWindowID = id
        return id
    }

    /// focusedWindowID() with its Accessibility read on the focus-observation queue. The
    /// refresh after a change asks the app that was just activated, while it is busiest;
    /// on the main thread that wait delayed typing in every app (21 stalls, 1.75 s in
    /// real use since 2026-10-25T12:10).
    public func focusedWindowIDOffMain() async -> String? {
        if NSApp?.isActive == true {
            let id = nativeWindows.focusedWindowID
            lastObservedFocusedWindowID = id
            return id
        }
        let reader = focusReader()
        let read = await WindowQueues.result(on: WindowQueues.focusObservation) { reader.read() }
        let id = resolveFocus(read)
        lastObservedFocusedWindowID = id
        return id
    }

    public func mayHoldFocus(windowID: String) -> Bool {
        if nativeWindows.contains(windowID: windowID) { return NSApp?.isActive == true }
        guard let pid = windows[windowID]?.record.pid else { return false }
        return Self.activeFrontmostPID() == pid
    }

    private func resolveFocus(_ read: FocusRead) -> String? {
        switch read {
        case .none: return nil
        case .own: return nativeWindows.focusedWindowID
        case .focusedSheet(let id, let element):
            if windows[id]?.sheet.map({ CFEqual($0.element, element) }) != true { sheetCreated(element) }
            return id
        case .external(let id, let sheet):
            if let id {
                if let sheet {
                    attachSheet(sheet, to: id, source: "focus")
                } else if windows[id]?.sheet != nil {
                    // Focus on the window itself: its sheet is gone even if the app
                    // posted no destroyed notification for it.
                    detachSheet(from: id, reason: "focus")
                }
            }
            return id
        }
    }

    private func focusReader() -> FocusReader {
        let frontmostPID = Self.activeFrontmostPID()
        return FocusReader(identity: identityMatcher(), systemElement: systemElement, frontmostPID: frontmostPID)
    }

    private static func activeFrontmostPID() -> pid_t? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication, frontmost.isActive else { return nil }
        return frontmost.resolvedProcessIdentifier
    }

    /// Reports focus changes macOS made, such as a click or Command-Tab. The newly
    /// active app answers AX only once its run loop is free, which can take hundreds
    /// of milliseconds, so the read runs off the main thread where the input taps
    /// live. Notifications arriving during a read coalesce into one more read.
    func reportCurrentFocus() {
        guard onFocusedWindowChange != nil, wantsObservedFocus?() ?? true else { return }
        if NSApp?.isActive == true {
            if let id = nativeWindows.focusedWindowID { onFocusedWindowChange?(id) }
            return
        }
        guard !focusReportInFlight else {
            focusReportPending = true
            return
        }
        focusReportInFlight = true
        let reader = focusReader()
        WindowQueues.focusObservation.async { [weak self] in
            let read = reader.read()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.deliverFocusReport(read) }
            }
        }
    }

    private func deliverFocusReport(_ read: FocusRead) {
        focusReportInFlight = false
        if focusReportPending {
            focusReportPending = false
            reportCurrentFocus()
            return
        }
        guard started, let id = resolveFocus(read) else { return }
        lastObservedFocusedWindowID = id
        guard wantsObservedFocus?() ?? true else { return }
        if nativeWindows.contains(windowID: id) {
            onFocusedWindowChange?(id)
            return
        }
        // An app's delayed focus notification can arrive after it lost activation.
        // Resolve actual focus and independently reject background remembered windows.
        guard let tracked = windows[id], tracked.isAdmitted,
              let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.isActive, frontmost.resolvedProcessIdentifier == tracked.record.pid else { return }
        onFocusedWindowChange?(id)
    }

    /// Returns success only after the target application and its exact window own focus.
    /// Callers must not report a successful transition before this confirmation.
    public func focus(windowID: String) async -> Bool {
        lastFocusReport = nil
        guard !Task.isCancelled else { return false }
        if nativeWindows.contains(windowID: windowID) {
            let began = ContinuousClock.now
            let success = await nativeWindows.focus(windowID: windowID)
            if success { lastObservedFocusedWindowID = windowID }
            if focusDiagnosticsEnabled {
                let elapsed = began.duration(to: .now)
                lastFocusReport = WindowFocusReport(targetPID: ProcessInfo.processInfo.processIdentifier,
                                                    outcome: success ? .focused : .timedOut,
                                                    elapsedMilliseconds: elapsed.wholeMilliseconds,
                                                    operations: [.init("nativeWindowFocus", accepted: success)],
                                                    initialObservation: nil, observations: [],
                                                    nativeObservation: nativeWindows.focusObservation(windowID: windowID))
            }
            return success
        }
        guard let tracked = windows[windowID],
              let app = NSRunningApplication(processIdentifier: tracked.record.pid),
              ProcessLiveness.isLive(app) else {
            if focusDiagnosticsEnabled { lastFocusReport = WindowFocusReport(targetPID: windows[windowID]?.record.pid,
                                                outcome: .unavailable, elapsedMilliseconds: 0,
                                                operations: [.init("resolveTarget", accepted: false)],
                                                initialObservation: nil, observations: []) }
            return false
        }
        // Only a confirmed minimize or a destroyed element stops the focus here, so
        // the caller's unavailability check drops the window without pausing. A
        // busy app answers this read with cannotComplete, as Chrome does for its
        // remaining windows just after one closes; that is not a minimized window,
        // and the attempt below already waits for the app to answer. The read runs
        // on the focus queue like the attempt's own calls, not on the main thread.
        let availability = await Self.readAvailability(ElementRead(accessibility: accessibility, element: tracked.element))
        guard !Task.isCancelled else { return false }
        let targetGone = !ProcessLiveness.isLive(app) || windows[windowID] == nil
        guard !targetGone, availability == .available || availability == .unknown else {
            if focusDiagnosticsEnabled {
                let operation = (targetGone || availability == .closed) ? "targetClosed" : "targetMinimized"
                lastFocusReport = WindowFocusReport(
                    targetPID: tracked.record.pid,
                    outcome: .unavailable,
                    elapsedMilliseconds: 0,
                    operations: [.init(operation, accepted: false)],
                    initialObservation: nil,
                    observations: []
                )
            }
            return false
        }
        guard !Task.isCancelled else { return false }
        let restoreBegan = ContinuousClock.now
        let restoration = await Self.restoreForFocus(
            restore: { self.restore(windowID: windowID) },
            unavailable: { self.unavailability(windowID: windowID) != nil }
        )
        guard !Task.isCancelled else { return false }
        guard restoration.restored else {
            if focusDiagnosticsEnabled {
                let elapsed = restoreBegan.duration(to: .now)
                lastFocusReport = WindowFocusReport(targetPID: tracked.record.pid, outcome: .unavailable,
                                                    elapsedMilliseconds: elapsed.wholeMilliseconds,
                                                    operations: Array(repeating: .init("restoreTarget", accepted: false),
                                                                      count: restoration.attempts),
                                                    initialObservation: nil, observations: [])
            }
            return false
        }
        guard ProcessLiveness.isLive(app), windows[windowID] != nil else {
            if focusDiagnosticsEnabled {
                let elapsed = restoreBegan.duration(to: .now)
                lastFocusReport = WindowFocusReport(targetPID: tracked.record.pid, outcome: .unavailable,
                                                    elapsedMilliseconds: elapsed.wholeMilliseconds,
                                                    operations: [.init("targetClosed", accepted: false)],
                                                    initialObservation: nil, observations: [])
            }
            return false
        }
        let targetID = tracked.record.id
        let driver = AccessibilityFocusDriver(tracked: tracked, app: app, systemElement: systemElement,
                                              identities: identityMatcher(), recordsDiagnostics: focusDiagnosticsEnabled,
                                              isTracked: { [weak self] in self?.windows[targetID] != nil })
        let report = await WindowFocusAttempt.run(driver: driver, recordDiagnostics: focusDiagnosticsEnabled)
        if focusDiagnosticsEnabled { lastFocusReport = report }
        if report.outcome == .focused { lastObservedFocusedWindowID = windowID }
        return report.outcome == .focused
    }

    /// A busy app can let the unparking write or its readback time out. Retry for
    /// the same recovery window focus confirmation allows a busy target, and stop
    /// early once the window is confirmed minimized or closed.
    static func restoreForFocus(budgetMilliseconds: Int = WindowTuning.focusRecoveryDeadlineMilliseconds,
                                restore: () -> Bool, unavailable: () -> Bool) async -> (restored: Bool, attempts: Int) {
        let deadline = ContinuousClock.now + .milliseconds(budgetMilliseconds)
        var attempts = 0
        while true {
            attempts += 1
            if restore() { return (true, attempts) }
            guard !Task.isCancelled, !unavailable(), ContinuousClock.now < deadline else { return (false, attempts) }
            do { try await Task.sleep(for: .milliseconds(WindowTuning.focusRestoreRetryMilliseconds)) } catch { return (false, attempts) }
        }
    }
}
