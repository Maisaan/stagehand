import AppKit
@preconcurrency import ApplicationServices

func uniqueWindowID(
    matchingFrame frame: CGRect,
    among candidates: [(id: String, frame: CGRect?)]
) -> String? {
    let matches = candidates.compactMap { candidate -> String? in
        guard let candidateFrame = candidate.frame,
              abs(candidateFrame.minX - frame.minX) < 1,
              abs(candidateFrame.minY - frame.minY) < 1,
              abs(candidateFrame.width - frame.width) < 1,
              abs(candidateFrame.height - frame.height) < 1 else { return nil }
        return candidate.id
    }
    return matches.count == 1 ? matches[0] : nil
}

/// Main-actor window identity state, captured so focus matching can run off the main thread.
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

    /// Same app, then same window number when both are known, else the same element.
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

    /// Element identity is compared first: it is local, while the window number is a round
    /// trip to the app, paid on the main thread for every notification it sends.
    func directWindowID(of element: AXUIElement) -> String? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        if let same = snapshot.windows.first(where: { $0.pid == pid && CFEqual($0.element, element) }) {
            return same.id
        }
        return snapshot.windowID(pid: pid, number: accessibility.windowNumber(element), element: element)
    }

    /// Resolves a focused AX element to its managed window: the window itself, the
    /// owner of an attached sheet or dialog, or a unique same-geometry equivalent.
    func windowID(of element: AXUIElement) -> String? {
        windowID(of: element, isSheet: accessibility.attribute(element, kAXRoleAttribute) as? String == kAXSheetRole)
    }

    func windowID(of element: AXUIElement, isSheet: Bool) -> String? {
        if !isSheet, let id = directWindowID(of: element) { return id }
        if let owned = snapshot.owned.first(where: { accessibility.sameWindow($0.element, element) }) {
            return owned.parentID
        }
        // AX reports an attached sheet as the focused window. Its AXWindow is
        // the owning standard window, which remains the managed focus target.
        if let owner = accessibility.explicitOwner(of: element),
           let parentID = directWindowID(of: owner) {
            return parentID
        }
        // A newly opened modal can receive focus before the next window scan.
        if accessibility.attribute(element, kAXModalAttribute) as? Bool == true {
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success,
               let main = accessibility.elementAttribute(AXUIElementCreateApplication(pid), kAXMainWindowAttribute),
               let parentID = directWindowID(of: main) {
                return parentID
            }
        }
        // Never infer a sheet or dialog owner from coincident geometry.
        guard !isSheet, accessibility.attribute(element, kAXModalAttribute) as? Bool != true,
              let frame = accessibility.readFrame(element) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        return uniqueWindowID(
            matchingFrame: frame,
            among: snapshot.windows.compactMap { window in
                guard window.pid == pid, window.admitted else { return nil }
                return (id: window.id, frame: accessibility.readFrame(window.element))
            }
        )
    }
}
