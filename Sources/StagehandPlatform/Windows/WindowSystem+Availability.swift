import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    public func unavailability(windowID: String) -> WindowUnavailability? {
        if nativeWindows.contains(windowID: windowID) {
            return nativeWindows.record(windowID: windowID) == nil ? .closed : nil
        }
        guard let tracked = windows[windowID],
              let app = NSRunningApplication(processIdentifier: tracked.record.pid),
              ProcessLiveness.isLive(app) else { return .closed }
        if responsiveness.isNotAnswering(tracked.record.pid) { return .notResponding }
        let minimized = accessibility.copyAttribute(tracked.element, kAXMinimizedAttribute)
        switch Self.availability(minimizedStatus: minimized.error, minimized: minimized.value as? Bool) {
        case .closed: return .closed
        case .minimized: return .minimized
        case .available, .unknown: return nil
        }
    }

    enum TargetAvailability: Equatable, Sendable {
        case available, minimized, closed, unknown
    }

    nonisolated static func availability(minimizedStatus: AXError, minimized: Bool?) -> TargetAvailability {
        switch minimizedStatus {
        case .success: return minimized == true ? .minimized : .available
        case .invalidUIElement: return .closed
        default: return .unknown
        }
    }

    struct ElementRead: @unchecked Sendable {
        let accessibility: AccessibilityClient
        let element: AXUIElement
    }

    nonisolated static func readAvailability(_ read: ElementRead) async -> TargetAvailability {
        await WindowQueues.result(on: WindowQueues.focusAccessibility) {
            let minimized = read.accessibility.copyAttribute(read.element, kAXMinimizedAttribute)
            return availability(minimizedStatus: minimized.error, minimized: minimized.value as? Bool)
        }
    }
}
