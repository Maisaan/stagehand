import AppKit
import QuartzCore
import StagehandPlatform
import SwiftUI

@MainActor
enum SettingsWindow {
    static let minimumContentSize = NSSize(width: 700, height: 620)

    static func make(model: StagehandModel, showOnboarding: @escaping () -> Void = {}) -> NSWindow {
        let window = SettingsPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.configureAsStagehandWindow(title: "Stagehand")
        window.toolbarStyle = .unified
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = false
        window.hostStagehandContent(SettingsView(model: model, showOnboarding: showOnboarding))
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.alignWindowControls()
        window.contentMinSize = minimumContentSize
        window.center()
        return window
    }
}
