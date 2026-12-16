import AppKit
@preconcurrency import ApplicationServices

struct AccessibilityClient: Sendable {
    let responsiveness: ApplicationResponsiveness
    let enhancedUserInterface: EnhancedUserInterfaceSuspension

    /// For main-thread activity labels.
    static func pid(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        _ = AXUIElementGetPid(element, &pid)
        return pid
    }

    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        copyAttribute(element, name).value
    }

    func copyAttribute(_ element: AXUIElement, _ name: String) -> (value: CFTypeRef?, error: AXError) {
        var value: CFTypeRef?
        let pid = Self.pid(of: element)
        let error = MainThreadActivity.during("read \(name) pid=\(pid)") {
            responsiveness.call(pid: pid, .read) { AXUIElementCopyAttributeValue(element, name as CFString, &value) }
        }
        return (error == .success ? value : nil, error)
    }

    func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    /// Reads several attributes in one Accessibility round trip. Returns nil only when
    /// the app rejects batched requests; a busy app's timeout is returned per attribute
    /// so callers never multiply the wait with individual reads.
    func copyAttributes(_ element: AXUIElement, _ names: [String]) -> [(value: CFTypeRef?, error: AXError)]? {
        var raw: CFArray?
        var status = AXError.cannotComplete
        let pid = Self.pid(of: element)
        _ = MainThreadActivity.during("read \(names.joined(separator: ",")) pid=\(pid)") {
            responsiveness.call(pid: pid, .read) {
                status = AXUIElementCopyMultipleAttributeValues(
                    element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw
                )
                return AccessibilityValues.batchedStatus(status: status, values: raw as? [AnyObject], count: names.count)
            }
        }
        return AccessibilityValues.batchedAttributes(status: status, values: raw as? [AnyObject], count: names.count)
    }

    func windowNumber(_ element: AXUIElement) -> CGWindowID? {
        guard let axWindowID = AccessibilityWindowNumber.function else { return nil }
        var identifier = CGWindowID(0)
        let status = responsiveness.call(pid: Self.pid(of: element), .read) { axWindowID(element, &identifier) }
        return status == .success && identifier != 0 ? identifier : nil
    }

    func readFrame(_ element: AXUIElement) -> CGRect? {
        // One request returns a position and size from the same app run-loop turn.
        if let values = copyAttributes(element, [kAXPositionAttribute, kAXSizeAttribute]) {
            guard let position = AccessibilityValues.point(values[0].value),
                  let size = AccessibilityValues.size(values[1].value) else { return nil }
            return CGRect(origin: position, size: size)
        }
        guard let firstPosition = readPosition(element),
              let size = readSize(element),
              let secondPosition = readPosition(element) else { return nil }
        if FrameWriteResult.samePosition(firstPosition, secondPosition) {
            return CGRect(origin: secondPosition, size: size)
        }
        // Position and size are separate AX attributes. If motion crossed the
        // first read, pair the newer position with a newer size instead of
        // publishing a frame that never existed.
        guard let secondSize = readSize(element) else { return nil }
        return CGRect(origin: secondPosition, size: secondSize)
    }

    func readPosition(_ element: AXUIElement) -> CGPoint? {
        AccessibilityValues.point(attribute(element, kAXPositionAttribute))
    }

    private func readSize(_ element: AXUIElement) -> CGSize? {
        AccessibilityValues.size(attribute(element, kAXSizeAttribute))
    }

    func writePosition(_ element: AXUIElement, position: CGPoint) -> Bool {
        var point = position
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        let pid = Self.pid(of: element)
        return MainThreadActivity.during("write position pid=\(pid)") {
            enhancedUserInterface.prepareForFrameWrite(pid: pid)
            return responsiveness.call(pid: pid, .write) {
                AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
            }
        } == .success
    }

    private func writeSize(_ element: AXUIElement, size requested: CGSize) -> Bool {
        var size = requested
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        let pid = Self.pid(of: element)
        return MainThreadActivity.during("write size pid=\(pid)") {
            enhancedUserInterface.prepareForFrameWrite(pid: pid)
            return responsiveness.call(pid: pid, .write) {
                AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
            }
        } == .success
    }

    func writeFrame(_ element: AXUIElement, frame: CGRect, resizeFirst: Bool = true) -> Bool {
        frameWriteResult(element, frame: frame, resizeFirst: resizeFirst) == .matched
    }

    func frameWriteResult(_ element: AXUIElement, frame: CGRect, resizeFirst: Bool = true) -> FrameWriteResult {
        FrameWriteResult.write(frame: frame, resizeFirst: resizeFirst, readFrame: { readFrame(element) },
                               setSize: { writeSize(element, size: $0) },
                               setPosition: { writePosition(element, position: $0) })
    }

    func explicitOwner(of element: AXUIElement) -> AXUIElement? {
        explicitOwner(
            of: element,
            candidates: [kAXWindowAttribute, kAXParentAttribute].map { elementAttribute(element, $0) },
            application: nil
        )
    }

    /// `candidates` are the element's AXWindow and AXParent values. A standard window
    /// reports itself and its application there, which need no further AX reads.
    func explicitOwner(of element: AXUIElement, candidates: [AXUIElement?],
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

    func sameWindow(_ lhs: AXUIElement, _ rhs: AXUIElement) -> Bool {
        if CFEqual(lhs, rhs) { return true }
        guard attribute(lhs, kAXRoleAttribute) as? String == kAXWindowRole,
              attribute(rhs, kAXRoleAttribute) as? String == kAXWindowRole else { return false }
        let lhsNumber = windowNumber(lhs)
        let rhsNumber = windowNumber(rhs)
        return lhsNumber != nil && lhsNumber == rhsNumber
    }
}
