import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func focusManagedWindow(_ record: WindowRecord, token: UInt64?,
                                    request: LayoutRequestPolicy, operation: String,
                                    changeID: Int? = nil) async -> LayoutOutcome {
        // Diagnostics use the focus already observed; a new read would wait on the
        // outgoing app, on the main thread, before the attempt even starts.
        let observedFocusBefore = diagnostics.isEnabled ? windowSystem.lastObservedFocusedWindowID : nil
        stampTrace(changeID) { $0.focusRequested = $0.focusRequested ?? ChangeTrace.now }
        // A no-op confirmation leaves lastFocusReport pointing at an older switch.
        var focusReport: WindowFocusReport?
        let confirmation = await request.confirmFocus(
            windowID: record.id,
            currentFocus: { windowSystem.focusedWindowID() },
            activate: {
                let activated = await windowSystem.focus(windowID: record.id)
                if diagnostics.isEnabled { focusReport = windowSystem.lastFocusReport }
                return activated
            },
            unavailability: { windowSystem.unavailability(windowID: record.id) },
            isParked: { windowSystem.isParked(windowID: record.id) },
            mayHoldFocus: { windowSystem.mayHoldFocus(windowID: record.id) },
            notResponding: { windowSystem.isApplicationNotAnswering(pid: record.pid) },
            isWindowUserIsIn: { windowSystem.lastObservedFocusedWindowID == record.id }
        )
        let focused = confirmation == .focused
        if focused { stampTrace(changeID) { $0.focusConfirmed = $0.focusConfirmed ?? ChangeTrace.now } }
        if request == .navigation {
            diagnostics.observe(focused ? "navigation_focus_succeeded" : "navigation_focus_rejected")
        }
        if request == .navigation, diagnostics.isEnabled {
            recordNavigationFocus(record, focused: focused, observedFocusBefore: observedFocusBefore,
                                  operation: operation, focusReport: focusReport, changeID: changeID)
        }
        if request == .preferences, !focused { return .completed }
        lastFocusTokenExpired = token.map { expiredTokens.remove($0) != nil } ?? false
        guard confirmHomeDesktop() else { return .interrupted }
        guard isManaging, !Task.isCancelled else {
            if let token { focusGate.cancelTransfer(token: token) }
            return .interrupted
        }
        guard focused else {
            return failFocus(record, confirmation: confirmation, token: token, focusReport: focusReport)
        }
        return .completed
    }

    private func recordNavigationFocus(_ record: WindowRecord, focused: Bool, observedFocusBefore: String?,
                                       operation: String, focusReport: WindowFocusReport?, changeID: Int?) {
        // A confirmed focus already observed the target. Avoid another
        // synchronous AX read while the newly active app may still be busy.
        let observedFocusAfter = focused ? record.id : windowSystem.lastObservedFocusedWindowID
        var details = [
            "focusConfirmed": String(focused),
            "membershipCount": String(state.spaces.membershipCount(of: record.id)),
            "observedFocusedWindowIDAfter": observedFocusAfter ?? "none",
            "observedFocusedWindowIDBefore": observedFocusBefore ?? "none",
            "operation": operation,
            "parkedAfter": String(windowSystem.isParked(windowID: record.id)),
            "systemFocusedAfter": String(observedFocusAfter == record.id),
            "systemFocusedBefore": String(observedFocusBefore == record.id),
            "windowID": record.id
        ]
        if let focusReport { details["focusReport"] = focusReport.summary }
        if let changeID { details["changeID"] = String(changeID) }
        diagnostics.record("navigation_focus_confirmed", details: details)
    }

    private func failFocus(_ record: WindowRecord, confirmation: FocusConfirmation, token: UInt64?,
                           focusReport: WindowFocusReport?) -> LayoutOutcome {
        if let token { focusGate.cancelTransfer(token: token) }
        if case .unavailable(let reason) = confirmation {
            return .targetUnavailable(windowID: record.id, reason: reason)
        }
        warning = "Stagehand couldn't focus \(record.appName). It paused and restored your windows. Check for an open dialog or changed permissions."
        var details = [
            "bundleIdentifier": record.bundleIdentifier,
            "focusConfirmed": String(false),
            "pid": String(record.pid),
            "transferExpired": String(lastFocusTokenExpired),
            "windowID": record.id
        ]
        if let focusReport { details["focusReport"] = focusReport.summary }
        return failLayout("focus_confirmation_failed", details: details)
    }

    /// Gives the keyboard to the invisible holder on an empty space.
    func takeKeyboardForEmptySpace(on availableFrame: CGRect, token: UInt64?,
                                        changeID: Int?) async -> LayoutOutcome {
        guard confirmHomeDesktop() else { return .interrupted }
        stampTrace(changeID) { $0.focusRequested = $0.focusRequested ?? ChangeTrace.now }
        let focus = await emptySpace.takeKeyboard(on: availableFrame)
        if focus.isConfirmed { stampTrace(changeID) { $0.focusConfirmed = $0.focusConfirmed ?? ChangeTrace.now } }
        guard confirmHomeDesktop() else { return .interrupted }
        guard focus.isConfirmed, isRunning, !isSuspended, !Task.isCancelled else {
            if let token { focusGate.cancelTransfer(token: token) }
            warning = "Stagehand couldn't show the desktop. It paused and restored your windows."
            return failLayout("empty_space_focus_failed", details: [
                "focusConfirmed": String(focus.isConfirmed),
                "applicationActive": String(focus.applicationActive),
                "windowKey": String(focus.windowKey),
                "taskCancelled": String(Task.isCancelled)
            ])
        }
        return .completed
    }

    func preferenceFocusStillMatches(_ request: LayoutRequestPolicy) -> Bool {
        request == .navigation || (state.focusedWindowID != nil && windowSystem.focusedWindowID() == state.focusedWindowID)
    }

    func updateFocusBorder(
        windowID: String,
        frame: CGRect,
        refreshShape: Bool = true,
        raiseBorder: Bool = false
    ) {
        focusBorder.show(windowID: windowID, frame: frame,
                         sheet: windowSystem.attachedSheet(windowID: windowID, over: frame), color: focusBorderColor,
                         refreshShape: refreshShape, raise: raiseBorder)
    }
}
