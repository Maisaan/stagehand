import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    /// Accessibility calls to other processes run here so a busy app blocks
    /// neither ribbon motion nor the event taps.
    nonisolated static let accessibilityQueue = DispatchQueue(label: "app.stagehand.focus-accessibility", qos: .userInteractive)

    public func focusedWindowID() -> String? {
        let id = NSApp?.isActive == true
            ? nativeWindows.focusedWindowID
            : resolveFocus(readFocus(systemElement: systemElement, frontmostPID: Self.activeFrontmostPID(),
                                     in: identitySnapshot()))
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
        let request = FocusReadRequest(system: self, systemElement: systemElement,
                                       frontmostPID: Self.activeFrontmostPID(), snapshot: identitySnapshot())
        let read = await withCheckedContinuation { (continuation: CheckedContinuation<FocusRead, Never>) in
            Self.focusObservationQueue.async {
                continuation.resume(returning: request.system.readFocus(
                    systemElement: request.systemElement, frontmostPID: request.frontmostPID, in: request.snapshot))
            }
        }
        let id = resolveFocus(read)
        lastObservedFocusedWindowID = id
        return id
    }

    public func mayHoldFocus(windowID: String) -> Bool {
        if nativeWindows.contains(windowID: windowID) { return NSApp?.isActive == true }
        guard let pid = windows[windowID]?.record.pid else { return false }
        return Self.activeFrontmostPID() == pid
    }

    private enum FocusRead: Sendable {
        case none
        case own
        /// `sheet` is set when the focused element was an attached sheet of the window.
        case external(String?, sheet: SheetRead?)
        case focusedSheet(String, AXUIElement)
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

    private static func activeFrontmostPID() -> pid_t? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication, frontmost.isActive else { return nil }
        return frontmost.resolvedProcessIdentifier
    }

    /// The AX part of focusedWindowID(). It waits on the focused app, so it may run off the main thread.
    nonisolated private func readFocus(systemElement: AXUIElement, frontmostPID: pid_t?,
                                       in snapshot: IdentitySnapshot) -> FocusRead {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let result = accessibility.copyAttribute(systemElement, kAXFocusedApplicationAttribute)
        let focusedApp: AXUIElement
        if let value = result.value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            let reportedApp = unsafeDowncast(value, to: AXUIElement.self)
            var reportedPID: pid_t = 0
            // Global AX names a process that is not the active frontmost app:
            // Stagehand after its Start menu closes, or a non-activating panel
            // such as Raycast. The frontmost app's focused window is the one
            // the keyboard returns to.
            if AXUIElementGetPid(reportedApp, &reportedPID) == .success,
               let frontmostPID, frontmostPID != reportedPID {
                focusedApp = AXUIElementCreateApplication(frontmostPID)
            } else {
                focusedApp = reportedApp
            }
        } else if result.error == .noValue, let frontmostPID {
            // Match focus()'s narrow fallback. A remembered window in a background
            // app is not evidence of keyboard focus.
            focusedApp = AXUIElementCreateApplication(frontmostPID)
        } else {
            return .none
        }
        var focusedPID: pid_t = 0
        if AXUIElementGetPid(focusedApp, &focusedPID) == .success, focusedPID == ownPID { return .own }
        guard let focusedWindow = accessibility.elementAttribute(focusedApp, kAXFocusedWindowAttribute) else { return .none }
        let isSheet = accessibility.attribute(focusedWindow, kAXRoleAttribute) as? String == kAXSheetRole
        let id = trackedWindowID(matching: focusedWindow, isSheet: isSheet, in: snapshot)
        guard isSheet, let id else { return .external(id, sheet: nil) }
        // A synchronous focus check only needs the owner. Leave an existing
        // sheet intact, and resolve a new one on the same queue as AXSheetCreated.
        if Thread.isMainThread { return .focusedSheet(id, focusedWindow) }
        return .external(id, sheet: readSheet(focusedWindow, ownerID: id, in: snapshot))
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
        let request = FocusReadRequest(system: self, systemElement: systemElement,
                                       frontmostPID: Self.activeFrontmostPID(), snapshot: identitySnapshot())
        Self.focusObservationQueue.async {
            let read = request.system.readFocus(systemElement: request.systemElement,
                                                frontmostPID: request.frontmostPID, in: request.snapshot)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { request.system.deliverFocusReport(read) }
            }
        }
    }

    private struct FocusReadRequest: @unchecked Sendable {
        let system: WindowSystem
        let systemElement: AXUIElement
        let frontmostPID: pid_t?
        let snapshot: IdentitySnapshot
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

    /// Separate from accessibilityQueue so a slow observation never delays a focus request.
    nonisolated private static let focusObservationQueue = DispatchQueue(label: "app.stagehand.focus-observation",
                                                                         qos: .userInitiated)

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
        let availability = await Self.readAvailability(ElementRead(system: self, element: tracked.element))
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
        let driver = FocusDriver(system: self, tracked: tracked, app: app, recordsDiagnostics: focusDiagnosticsEnabled)
        let report = await WindowFocusAttempt.run(driver: driver, recordDiagnostics: focusDiagnosticsEnabled)
        if focusDiagnosticsEnabled { lastFocusReport = report }
        if report.outcome == .focused { lastObservedFocusedWindowID = windowID }
        return report.outcome == .focused
    }

    /// A busy app can let the unparking write or its readback time out. Retry for
    /// the same recovery window focus confirmation allows a busy target, and stop
    /// early once the window is confirmed minimized or closed.
    static func restoreForFocus(budgetMilliseconds: Int = 1_500, restore: () -> Bool,
                                unavailable: () -> Bool) async -> (restored: Bool, attempts: Int) {
        let deadline = ContinuousClock.now + .milliseconds(budgetMilliseconds)
        var attempts = 0
        while true {
            attempts += 1
            if restore() { return (true, attempts) }
            guard !Task.isCancelled, !unavailable(), ContinuousClock.now < deadline else { return (false, attempts) }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return (false, attempts) }
        }
    }
}
