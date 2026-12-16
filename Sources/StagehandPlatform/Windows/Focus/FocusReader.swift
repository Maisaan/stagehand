import AppKit
@preconcurrency import ApplicationServices

enum FocusRead: Sendable {
    case none
    case own
    /// `sheet` is set when the focused element was an attached sheet of the window.
    case external(String?, sheet: SheetRead?)
    case focusedSheet(String, AXUIElement)
}

struct FocusReader: @unchecked Sendable {
    let identity: WindowIdentityMatcher
    let systemElement: AXUIElement
    let frontmostPID: pid_t?

    /// The AX part of focusedWindowID(). It waits on the focused app, so it may run off the main thread.
    func read() -> FocusRead {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let accessibility = identity.accessibility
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
        let id = identity.windowID(of: focusedWindow, isSheet: isSheet)
        guard isSheet, let id else { return .external(id, sheet: nil) }
        // A synchronous focus check only needs the owner. Leave an existing
        // sheet intact, and resolve a new one on the same queue as AXSheetCreated.
        if Thread.isMainThread { return .focusedSheet(id, focusedWindow) }
        return .external(id, sheet: SheetReader(accessibility: accessibility).read(focusedWindow, ownerID: id,
                                                                                in: identity.snapshot))
    }
}
