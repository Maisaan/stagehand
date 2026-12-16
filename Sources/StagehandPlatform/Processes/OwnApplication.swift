import AppKit

@MainActor
public enum OwnApplication {
    public static func activate() {
        NSApp.setAccessibilityFrontmost(true)
        NSApp.activate()
    }
}
