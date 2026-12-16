import AppKit
@preconcurrency import ApplicationServices

func uniqueWindowID(
    matchingFrame frame: CGRect,
    among candidates: [(id: String, frame: CGRect?)]
) -> String? {
    let matches = candidates.compactMap { candidate -> String? in
        guard let candidateFrame = candidate.frame,
              FrameTolerance.sameBounds(candidateFrame, frame) else { return nil }
        return candidate.id
    }
    return matches.count == 1 ? matches[0] : nil
}

struct WindowIdentitySnapshot: @unchecked Sendable {
    struct Window {
        let id: String
        let pid: pid_t
        let number: CGWindowID?
        let element: AXUIElement
        let admitted: Bool
    }
    let windows: [Window]
    let owned: [(element: AXUIElement, parentID: String)]

    func windowID(pid: pid_t, number: CGWindowID?, element: AXUIElement) -> String? {
        windows.first { window in
            guard window.pid == pid else { return false }
            if let number, let trackedNumber = window.number { return number == trackedNumber }
            return CFEqual(window.element, element)
        }?.id
    }
}

struct WindowIdentityMatcher: Sendable {
    let accessibility: AccessibilityClient
    let snapshot: WindowIdentitySnapshot

    func directWindowID(of element: AXUIElement) -> String? {
        guard let pid = AccessibilityValues.pid(of: element) else { return nil }
        if let same = snapshot.windows.first(where: { $0.pid == pid && CFEqual($0.element, element) }) {
            return same.id
        }
        return snapshot.windowID(pid: pid, number: accessibility.windowNumber(element), element: element)
    }

    func windowID(of element: AXUIElement) -> String? {
        windowID(of: element, isSheet: accessibility.attribute(element, kAXRoleAttribute) as? String == kAXSheetRole)
    }

    func windowID(of element: AXUIElement, isSheet: Bool) -> String? {
        if !isSheet, let id = directWindowID(of: element) { return id }
        if let owned = snapshot.owned.first(where: { accessibility.sameWindow($0.element, element) }) {
            return owned.parentID
        }
        if let owner = accessibility.explicitOwner(of: element),
           let parentID = directWindowID(of: owner) {
            return parentID
        }
        if accessibility.attribute(element, kAXModalAttribute) as? Bool == true {
            if let pid = AccessibilityValues.pid(of: element),
               let main = accessibility.elementAttribute(AXUIElementCreateApplication(pid), kAXMainWindowAttribute),
               let parentID = directWindowID(of: main) {
                return parentID
            }
        }
        guard !isSheet, accessibility.attribute(element, kAXModalAttribute) as? Bool != true,
              let frame = accessibility.readFrame(element) else { return nil }
        guard let pid = AccessibilityValues.pid(of: element) else { return nil }
        return uniqueWindowID(
            matchingFrame: frame,
            among: snapshot.windows.compactMap { window in
                guard window.pid == pid, window.admitted else { return nil }
                return (id: window.id, frame: accessibility.readFrame(window.element))
            }
        )
    }
}
