import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    /// Some apps minimize or close a window without posting the matching AX
    /// notification. Report only confirmed states; a busy app returns nil.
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

    /// Interprets one read of kAXMinimized. Only a successful read reports a
    /// state, and a destroyed element is closed. Any other error, including
    /// cannotComplete from an app that is busy, is unknown: callers must not
    /// treat it as minimized, because that turns a transient stall into a pause.
    nonisolated static func availability(minimizedStatus: AXError, minimized: Bool?) -> TargetAvailability {
        switch minimizedStatus {
        case .success: return minimized == true ? .minimized : .available
        case .invalidUIElement: return .closed
        default: return .unknown
        }
    }

    struct ElementRead: @unchecked Sendable {
        let system: WindowSystem
        let element: AXUIElement
    }

    /// One kAXMinimized read on the focus queue, interpreted as `availability`.
    nonisolated static func readAvailability(_ read: ElementRead) async -> TargetAvailability {
        await withCheckedContinuation { continuation in
            accessibilityQueue.async {
                let minimized = read.system.accessibility.copyAttribute(read.element, kAXMinimizedAttribute)
                continuation.resume(returning: availability(minimizedStatus: minimized.error,
                                                            minimized: minimized.value as? Bool))
            }
        }
    }
}
