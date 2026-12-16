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
        if let reportedApp = AccessibilityValues.element(result.value) {
            // Global AX names a process that is not the active frontmost app:
            // Stagehand after its Start menu closes, or a non-activating panel
            // such as Raycast. The frontmost app's focused window is the one
            // the keyboard returns to.
            if let reportedPID = AccessibilityValues.pid(of: reportedApp),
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
        if AccessibilityValues.pid(of: focusedApp) == ownPID { return .own }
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
