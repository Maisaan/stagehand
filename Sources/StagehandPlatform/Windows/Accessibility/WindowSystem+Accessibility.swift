import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    nonisolated func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        copyAttribute(element, name).value
    }

    nonisolated func copyAttribute(_ element: AXUIElement, _ name: String) -> (value: CFTypeRef?, error: AXError) {
        var value: CFTypeRef?
        let pid = Self.pid(of: element)
        let error = MainThreadActivity.during("read \(name) pid=\(pid)") {
            responsiveness.call(pid: pid, .read) { AXUIElementCopyAttributeValue(element, name as CFString, &value) }
        }
        return (error == .success ? value : nil, error)
    }

    /// For main-thread activity labels.
    nonisolated static func pid(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        _ = AXUIElementGetPid(element, &pid)
        return pid
    }

    nonisolated func windowNumber(_ element: AXUIElement) -> CGWindowID? {
        guard let axWindowID = AccessibilityWindowNumber.function else { return nil }
        var identifier = CGWindowID(0)
        let status = responsiveness.call(pid: Self.pid(of: element), .read) { axWindowID(element, &identifier) }
        return status == .success && identifier != 0 ? identifier : nil
    }

    func sameBounds(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 1 && abs(lhs.minY - rhs.minY) < 1 &&
        abs(lhs.width - rhs.width) < 1 && abs(lhs.height - rhs.height) < 1
    }

    nonisolated func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    /// Reads several attributes in one Accessibility round trip. Returns nil only when
    /// the app rejects batched requests; a busy app's timeout is returned per attribute
    /// so callers never multiply the wait with individual reads.
    nonisolated func copyAttributes(_ element: AXUIElement, _ names: [String]) -> [(value: CFTypeRef?, error: AXError)]? {
        var raw: CFArray?
        var status = AXError.cannotComplete
        let pid = Self.pid(of: element)
        _ = MainThreadActivity.during("read \(names.joined(separator: ",")) pid=\(pid)") {
            responsiveness.call(pid: pid, .read) {
                status = AXUIElementCopyMultipleAttributeValues(
                    element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw
                )
                return Self.batchedStatus(status: status, values: raw as? [AnyObject], count: names.count)
            }
        }
        return Self.batchedAttributes(status: status, values: raw as? [AnyObject], count: names.count)
    }

    /// A busy app answers a batch with a timeout per attribute inside a successful reply.
    nonisolated static func batchedStatus(status: AXError, values: [AnyObject]?, count: Int) -> AXError {
        guard status == .success, let attributes = batchedAttributes(status: status, values: values, count: count),
              !attributes.isEmpty, attributes.allSatisfy({ $0.error == .cannotComplete }) else { return status }
        return .cannotComplete
    }

    nonisolated static func batchedAttributes(status: AXError, values: [AnyObject]?,
                                  count: Int) -> [(value: CFTypeRef?, error: AXError)]? {
        switch status {
        case .success:
            guard let values, values.count == count else { return nil }
            return values.map { value in
                if value is NSNull { return (nil, .noValue) }
                if CFGetTypeID(value) == AXValueGetTypeID() {
                    let axValue = unsafeDowncast(value, to: AXValue.self)
                    if AXValueGetType(axValue) == .axError {
                        var error = AXError.failure
                        _ = AXValueGetValue(axValue, .axError, &error)
                        return (nil, error)
                    }
                }
                return (value, .success)
            }
        case .cannotComplete, .invalidUIElement, .apiDisabled, .notificationUnsupported:
            return Array(repeating: (nil, status), count: count)
        default:
            return nil
        }
    }

    nonisolated func readFrame(_ element: AXUIElement) -> CGRect? {
        // One request returns a position and size from the same app run-loop turn.
        if let values = copyAttributes(element, [kAXPositionAttribute, kAXSizeAttribute]) {
            guard let position = Self.point(values[0].value), let size = Self.size(values[1].value) else { return nil }
            return CGRect(origin: position, size: size)
        }
        guard let firstPosition = readPosition(element),
              let size = readSize(element),
              let secondPosition = readPosition(element) else { return nil }
        if Self.samePosition(firstPosition, secondPosition) {
            return CGRect(origin: secondPosition, size: size)
        }
        // Position and size are separate AX attributes. If motion crossed the
        // first read, pair the newer position with a newer size instead of
        // publishing a frame that never existed.
        guard let secondSize = readSize(element) else { return nil }
        return CGRect(origin: secondPosition, size: secondSize)
    }

    nonisolated func readPosition(_ element: AXUIElement) -> CGPoint? {
        Self.point(attribute(element, kAXPositionAttribute))
    }

    nonisolated private func readSize(_ element: AXUIElement) -> CGSize? {
        Self.size(attribute(element, kAXSizeAttribute))
    }

    nonisolated static func point(_ raw: CFTypeRef?) -> CGPoint? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(raw, to: AXValue.self)
        guard AXValueGetType(value) == .cgPoint else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value, .cgPoint, &point),
              isPlausibleCoordinate(point.x), isPlausibleCoordinate(point.y) else { return nil }
        return point
    }

    nonisolated static func size(_ raw: CFTypeRef?) -> CGSize? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(raw, to: AXValue.self)
        guard AXValueGetType(value) == .cgSize else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value, .cgSize, &size),
              isPlausibleCoordinate(size.width), isPlausibleCoordinate(size.height) else { return nil }
        return size
    }

    nonisolated static func isPlausibleCoordinate(_ value: CGFloat) -> Bool {
        value.isFinite && abs(value) < WindowTuning.plausibleCoordinateBound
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
}
