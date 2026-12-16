import AppKit
@preconcurrency import ApplicationServices

public struct WindowRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let appName: String
    public let title: String
    public let bundleIdentifier: String
    public let pid: Int32
    /// Accessibility coordinates: origin at the top left of the primary display.
    public let frame: CGRect
    public let isResizable: Bool

    public func withTitle(_ title: String) -> WindowRecord {
        WindowRecord(id: id, appName: appName, title: title, bundleIdentifier: bundleIdentifier,
                     pid: pid, frame: frame, isResizable: isResizable)
    }
}

/// Positive evidence that a managed window can no longer take part in the ribbon.
public enum WindowUnavailability: String, Sendable {
    case minimized
    case closed
    /// Its app stopped answering Accessibility; the window is still there.
    case notResponding = "not_responding"
}
