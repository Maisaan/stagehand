import AppKit
@preconcurrency import ApplicationServices

struct CompanionPanelPlacer: Sendable {
    let accessibility: AccessibilityClient

    func center(pid: pid_t, over anchor: CGRect, within bounds: CGRect, diagnostics: Bool) {
        let appElement = AXUIElementCreateApplication(pid)
        WindowQueues.companionPanel.async { [self] in
            for attempt in 0..<2 {
                let focused = accessibility.copyAttribute(appElement, kAXFocusedWindowAttribute)
                if focused.error == .cannotComplete || focused.error == .apiDisabled {
                    if diagnostics { windowSystemLogger.notice("Companion panel pid=\(pid, privacy: .public) unavailable status=\(focused.error.rawValue, privacy: .public)") }
                    return
                }
                guard let panel = AccessibilityValues.element(focused.value) else {
                    if attempt == 0 { usleep(50_000); continue }
                    if diagnostics { windowSystemLogger.notice("Companion panel pid=\(pid, privacy: .public) none status=\(focused.error.rawValue, privacy: .public)") }
                    return
                }
                guard let frame = accessibility.readFrame(panel), frame.width > 1, frame.height > 1 else {
                    if diagnostics { windowSystemLogger.notice("Companion panel pid=\(pid, privacy: .public) no frame") }
                    return
                }
                var level = Self.windowLevel(pid: pid, frame: frame)
                if level == nil { usleep(50_000); level = Self.windowLevel(pid: pid, frame: frame) }
                guard Self.isCompanionPanel(level: level) else {
                    if diagnostics { windowSystemLogger.notice("Companion panel pid=\(pid, privacy: .public) skipped level=\(level.map(String.init) ?? "nil", privacy: .public) frame=\(String(describing: frame), privacy: .public)") }
                    return
                }
                let origin = Self.companionPanelOrigin(size: frame.size, over: anchor, within: bounds)
                var point = origin
                var status = AXError.success
                if !FrameTolerance.withinOnePoint(origin, frame.origin), let position = AXValueCreate(.cgPoint, &point) {
                    accessibility.enhancedUserInterface.prepareForFrameWrite(pid: pid)
                    status = accessibility.responsiveness.call(pid: pid, .write) {
                        AXUIElementSetAttributeValue(panel, kAXPositionAttribute as CFString, position)
                    }
                }
                if diagnostics {
                    windowSystemLogger.notice("Companion panel pid=\(pid, privacy: .public) level=\(level ?? -1, privacy: .public) from=\(String(describing: frame.origin), privacy: .public) to=\(String(describing: origin), privacy: .public) status=\(status.rawValue, privacy: .public)")
                }
                return
            }
        }
    }

    static func isSystemAgent(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy != .regular && app.bundleURL?.path.hasPrefix("/System/") == true
    }

    static func isCompanionPanel(level: Int?) -> Bool {
        guard let level else { return false }
        return level > Int(CGWindowLevelForKey(.modalPanelWindow))
    }

    private static func windowLevel(pid: pid_t, frame: CGRect) -> Int? {
        guard let info = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in info where (window[kCGWindowOwnerPID as String] as? Int32) == pid {
            guard let boundsInfo = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo),
                  FrameTolerance.withinOnePoint(bounds, frame) else { continue }
            return window[kCGWindowLayer as String] as? Int
        }
        return nil
    }

    static func companionPanelOrigin(size: CGSize, over anchor: CGRect, within bounds: CGRect) -> CGPoint {
        let x = min(max(anchor.midX - size.width / 2, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
        let y = min(max(anchor.midY - size.height / 2, bounds.minY), max(bounds.minY, bounds.maxY - size.height))
        return CGPoint(x: x.rounded(), y: y.rounded())
    }
}
