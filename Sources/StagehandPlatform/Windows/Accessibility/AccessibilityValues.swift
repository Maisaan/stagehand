@preconcurrency import ApplicationServices
import Foundation

enum AccessibilityValues {
    static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    /// A busy app answers a batch with a timeout per attribute inside a successful reply.
    static func batchedStatus(status: AXError, values: [AnyObject]?, count: Int) -> AXError {
        guard status == .success, let attributes = batchedAttributes(status: status, values: values, count: count),
              !attributes.isEmpty, attributes.allSatisfy({ $0.error == .cannotComplete }) else { return status }
        return .cannotComplete
    }

    static func batchedAttributes(status: AXError, values: [AnyObject]?,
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

    static func point(_ raw: CFTypeRef?) -> CGPoint? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(raw, to: AXValue.self)
        guard AXValueGetType(value) == .cgPoint else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value, .cgPoint, &point),
              isPlausibleCoordinate(point.x), isPlausibleCoordinate(point.y) else { return nil }
        return point
    }

    static func size(_ raw: CFTypeRef?) -> CGSize? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(raw, to: AXValue.self)
        guard AXValueGetType(value) == .cgSize else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value, .cgSize, &size),
              isPlausibleCoordinate(size.width), isPlausibleCoordinate(size.height) else { return nil }
        return size
    }

    static func isPlausibleCoordinate(_ value: CGFloat) -> Bool {
        value.isFinite && abs(value) < WindowTuning.plausibleCoordinateBound
    }
}
