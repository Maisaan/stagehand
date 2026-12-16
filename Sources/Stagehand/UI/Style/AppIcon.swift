import AppKit
import SwiftUI

/// App icons by bundle identifier. Each body evaluation looked the app up with
/// LaunchServices and loaded a fresh icon (Chrome: ~73 ms cold, measured 2026-10-26),
/// on the main thread, for every chip the app bar redrew.
@MainActor
enum AppIconCache {
    private static var icons: [String: NSImage?] = [:]

    static func icon(for bundleIdentifier: String) -> NSImage? {
        if let cached = icons[bundleIdentifier] { return cached }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        icons[bundleIdentifier] = icon
        return icon
    }
}

struct AppIcon: View {
    let bundleIdentifier: String
    var size: CGFloat = 28

    var body: some View {
        Group {
            if let icon = AppIconCache.icon(for: bundleIdentifier) {
                Image(nsImage: icon).resizable()
            } else {
                PhosphorIcon(.appWindow)
                    .padding(4)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
