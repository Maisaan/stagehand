import Foundation

extension InputController {
    /// macOS does not publish an API for these bindings. These preferences are hints only;
    /// System Settings > Trackpad > More Gestures is authoritative. Nothing is written.
    public static func nativeGestureConflicts() -> [String] {
        let domains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]
        let keys = [("TrackpadThreeFingerHorizSwipeGesture", "horizontal"), ("TrackpadThreeFingerVertSwipeGesture", "vertical")]
        var result: [String] = []
        for (key, direction) in keys {
            let values = domains.compactMap { domain -> Int? in
                (CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? NSNumber)?.intValue
            }
            // Horizontal: 1 is "Swipe between pages" with three fingers, 2 is "Swipe between
            // full-screen applications". Vertical: nonzero is Mission Control / App Expose.
            // These values are observed, not documented.
            if direction == "horizontal", values.contains(1) {
                result.append("macOS already uses a three-finger horizontal swipe to move between pages. Set Swipe between pages to two fingers or off in System Settings > Trackpad > More Gestures.")
            } else if values.contains(where: { $0 != 0 }) {
                result.append("macOS already uses a three-finger \(direction) gesture. Set it to four fingers in System Settings > Trackpad > More Gestures.")
            } else if values.isEmpty {
                result.append("Check System Settings > Trackpad > More Gestures for a three-finger \(direction) conflict. macOS did not report this setting.")
            }
        }
        return result
    }
}
