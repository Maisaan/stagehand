import AppKit

enum SystemSettingsPane {
    static let accessibility = "com.apple.preference.security?Privacy_Accessibility"
    static let trackpad = "com.apple.Trackpad-Settings.extension"

    static func open(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }
}
