import AppKit

@MainActor
public enum OwnApplication {
    /// Cooperative activate() is refused while another app owns focus; AppKit's AXFrontmost handler is not.
    public static func activate() {
        NSApp.setAccessibilityFrontmost(true)
        NSApp.activate()
    }
}
