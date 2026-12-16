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
        guard let tracked = windows[id], tracked.isAdmitted,
              let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.isActive, frontmost.resolvedProcessIdentifier == tracked.record.pid else { return }
        onFocusedWindowChange?(id)
    }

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
            recordUnavailableFocus(pid: windows[windowID]?.record.pid, [.init("resolveTarget", accepted: false)])
            return false
        }
        let availability = await Self.readAvailability(ElementRead(accessibility: accessibility, element: tracked.element))
        guard !Task.isCancelled else { return false }
        let targetGone = !ProcessLiveness.isLive(app) || windows[windowID] == nil
        guard !targetGone, availability == .available || availability == .unknown else {
            let operation = targetGone || availability == .closed ? "targetClosed" : "targetMinimized"
            recordUnavailableFocus(pid: tracked.record.pid, [.init(operation, accepted: false)])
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
            recordUnavailableFocus(pid: tracked.record.pid,
                                   Array(repeating: .init("restoreTarget", accepted: false), count: restoration.attempts),
                                   since: restoreBegan)
            return false
        }
        guard ProcessLiveness.isLive(app), windows[windowID] != nil else {
            recordUnavailableFocus(pid: tracked.record.pid, [.init("targetClosed", accepted: false)], since: restoreBegan)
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

    private func recordUnavailableFocus(pid: pid_t?, _ operations: @autoclosure () -> [WindowFocusReport.Operation],
                                        since began: ContinuousClock.Instant? = nil) {
        guard focusDiagnosticsEnabled else { return }
        let elapsed = began.map { $0.duration(to: .now).wholeMilliseconds } ?? 0
        lastFocusReport = WindowFocusReport(targetPID: pid, outcome: .unavailable, elapsedMilliseconds: elapsed,
                                            operations: operations(), initialObservation: nil, observations: [])
    }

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
