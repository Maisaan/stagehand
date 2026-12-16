import AppKit
import QuartzCore
import StagehandPlatform
import SwiftUI

@MainActor
enum SettingsWindow {

    static func make(model: StagehandModel, showOnboarding: @escaping () -> Void = {}) -> NSWindow {
        let window = SettingsPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Stagehand"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        // The settings design uses white dividers, selection fills, and button tints
        // over a dark material. Pin the appearance so Light Mode cannot wash them out.
        window.appearance = NSAppearance(named: .darkAqua)
        // Settings belongs to Stage Manager as a utility window, but must never
        // join another app's native full-screen Space.
        window.collectionBehavior = [.auxiliary, .fullScreenNone]
        window.contentView = NSHostingView(rootView: SettingsView(model: model, showOnboarding: showOnboarding)
            .environment(\.windowCornerRadius, window.contentCornerRadius))
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.alignWindowControls()
        window.contentMinSize = NSSize(width: 700, height: 620)
        window.center()
        return window
    }
}
