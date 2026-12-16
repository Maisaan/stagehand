import AppKit
@preconcurrency import ApplicationServices

enum FocusRead: Sendable {
    case none
    case own
    case external(String?, sheet: SheetRead?)
    case focusedSheet(String, AXUIElement)
}

struct FocusReader: @unchecked Sendable {
    let identity: WindowIdentityMatcher
    let systemElement: AXUIElement
    let frontmostPID: pid_t?

    func read() -> FocusRead {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let accessibility = identity.accessibility
        let result = accessibility.copyAttribute(systemElement, kAXFocusedApplicationAttribute)
        let focusedApp: AXUIElement
        if let reportedApp = AccessibilityValues.element(result.value) {
            if let reportedPID = AccessibilityValues.pid(of: reportedApp),
               let frontmostPID, frontmostPID != reportedPID {
                focusedApp = AXUIElementCreateApplication(frontmostPID)
            } else {
                focusedApp = reportedApp
            }
        } else if result.error == .noValue, let frontmostPID {
            focusedApp = AXUIElementCreateApplication(frontmostPID)
        } else {
            return .none
        }
        if AccessibilityValues.pid(of: focusedApp) == ownPID { return .own }
        guard let focusedWindow = accessibility.elementAttribute(focusedApp, kAXFocusedWindowAttribute) else { return .none }
        let isSheet = accessibility.attribute(focusedWindow, kAXRoleAttribute) as? String == kAXSheetRole
        let id = identity.windowID(of: focusedWindow, isSheet: isSheet)
        guard isSheet, let id else { return .external(id, sheet: nil) }
        if Thread.isMainThread { return .focusedSheet(id, focusedWindow) }
        return .external(id, sheet: SheetReader(accessibility: accessibility).read(focusedWindow, ownerID: id,
                                                                                in: identity.snapshot))
    }
}
