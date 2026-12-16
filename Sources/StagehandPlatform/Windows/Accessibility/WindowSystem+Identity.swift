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

extension WindowSystem {
    private func directTrackedWindowID(matching element: AXUIElement) -> String? {
        directTrackedWindowID(matching: element, in: identitySnapshot())
    }

    /// An AX callback's window, labeled apart from the reads that follow it.
    func identifiedWindowID(_ element: AXUIElement) -> String? {
        MainThreadActivity.during("identify window") { directTrackedWindowID(matching: element) }
    }

    /// Main-actor window identity state, captured so focus matching can run off the main thread.
    struct IdentitySnapshot: @unchecked Sendable {
        struct Window {
            let id: String
            let pid: pid_t
            let number: CGWindowID?
            let element: AXUIElement
            let admitted: Bool
        }
        let windows: [Window]
        let owned: [(element: AXUIElement, parentID: String)]
    }

    func identitySnapshot() -> IdentitySnapshot {
        IdentitySnapshot(
            windows: windows.map { id, tracked in
                .init(id: id, pid: tracked.record.pid, number: tracked.windowNumber,
                      element: tracked.element, admitted: tracked.isAdmitted)
            },
            owned: ownedWindows.map { ($0.element, $0.parentID) }
        )
    }

    /// Element identity is compared first: it is local, while the window number is a round
    /// trip to the app, paid on the main thread for every notification it sends.
    nonisolated func directTrackedWindowID(matching element: AXUIElement,
                                                   in snapshot: IdentitySnapshot) -> String? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        if let same = snapshot.windows.first(where: { $0.pid == pid && CFEqual($0.element, element) }) {
            return same.id
        }
        return Self.trackedWindowID(pid: pid, number: windowNumber(element), element: element, in: snapshot)
    }

    /// Same app, then same window number when both are known, else the same element.
    nonisolated static func trackedWindowID(pid: pid_t, number: CGWindowID?, element: AXUIElement,
                                                    in snapshot: IdentitySnapshot) -> String? {
        snapshot.windows.first { window in
            guard window.pid == pid else { return false }
            if let number, let trackedNumber = window.number { return number == trackedNumber }
            return CFEqual(window.element, element)
        }?.id
    }

    /// Resolves a focused AX element to its managed window: the window itself, the
    /// owner of an attached sheet or dialog, or a unique same-geometry equivalent.
    nonisolated func trackedWindowID(matching element: AXUIElement,
                                             in snapshot: IdentitySnapshot) -> String? {
        trackedWindowID(matching: element, isSheet: attribute(element, kAXRoleAttribute) as? String == kAXSheetRole,
                        in: snapshot)
    }

    nonisolated func trackedWindowID(matching element: AXUIElement, isSheet: Bool,
                                             in snapshot: IdentitySnapshot) -> String? {
        if !isSheet, let id = directTrackedWindowID(matching: element, in: snapshot) { return id }
        if let owned = snapshot.owned.first(where: { sameWindow($0.element, element) }) {
            return owned.parentID
        }
        // AX reports an attached sheet as the focused window. Its AXWindow is
        // the owning standard window, which remains the managed focus target.
        if let owner = explicitOwner(of: element),
           let parentID = directTrackedWindowID(matching: owner, in: snapshot) {
            return parentID
        }
        // A newly opened modal can receive focus before the next window scan.
        if attribute(element, kAXModalAttribute) as? Bool == true {
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success,
               let main = elementAttribute(AXUIElementCreateApplication(pid), kAXMainWindowAttribute),
               let parentID = directTrackedWindowID(matching: main, in: snapshot) {
                return parentID
            }
        }
        // Never infer a sheet or dialog owner from coincident geometry.
        guard !isSheet, attribute(element, kAXModalAttribute) as? Bool != true,
              let frame = readFrame(element) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        return uniqueWindowID(
            matchingFrame: frame,
            among: snapshot.windows.compactMap { window in
                guard window.pid == pid, window.admitted else { return nil }
                return (id: window.id, frame: readFrame(window.element))
            }
        )
    }

    nonisolated func explicitOwner(of element: AXUIElement) -> AXUIElement? {
        explicitOwner(
            of: element,
            candidates: [kAXWindowAttribute, kAXParentAttribute].map { elementAttribute(element, $0) },
            application: nil
        )
    }

    /// `candidates` are the element's AXWindow and AXParent values. A standard window
    /// reports itself and its application there, which need no further AX reads.
    nonisolated func explicitOwner(of element: AXUIElement, candidates: [AXUIElement?],
                               application: AXUIElement?) -> AXUIElement? {
        for candidate in candidates {
            guard let owner = candidate, !CFEqual(owner, element),
                  application.map({ !CFEqual(owner, $0) }) ?? true,
                  !sameWindow(owner, element),
                  let role = attribute(owner, kAXRoleAttribute) as? String,
                  role == kAXWindowRole || role == kAXSheetRole else { continue }
            return role == kAXSheetRole ? elementAttribute(owner, kAXWindowAttribute) : owner
        }
        return nil
    }

    nonisolated func sameWindow(_ lhs: AXUIElement, _ rhs: AXUIElement) -> Bool {
        if CFEqual(lhs, rhs) { return true }
        guard attribute(lhs, kAXRoleAttribute) as? String == kAXWindowRole,
              attribute(rhs, kAXRoleAttribute) as? String == kAXWindowRole else { return false }
        let lhsNumber = windowNumber(lhs)
        let rhsNumber = windowNumber(rhs)
        return lhsNumber != nil && lhsNumber == rhsNumber
    }
}
