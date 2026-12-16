import AppKit
import Combine
import SwiftUI

@MainActor
enum OnboardingWindow {
    /// With `onClose`, the window is meant to be shown as a sheet and offers its own Close.
    static func make(model: StagehandModel, onComplete: @escaping () -> Void,
                     onClose: (() -> Void)? = nil) -> NSWindow {
        let size = NSSize(width: 520, height: 600)
        let window = OnboardingPanelWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to Stagehand"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = NSColor(red: 0.025, green: 0.03, blue: 0.045, alpha: 1)
        window.hasShadow = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = [.auxiliary, .fullScreenNone]
        window.contentMinSize = size
        window.contentMaxSize = size
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.contentView = NSHostingView(
            rootView: OnboardingView(model: model, onComplete: onComplete, onClose: onClose)
                .environment(\.windowCornerRadius, window.contentCornerRadius)
        )
        window.center()
        return window
    }
}

/// A sheet has no close button, and closing it directly would leave its parent
/// waiting on a sheet that is gone. Esc and ⌘W end the sheet instead.
private final class OnboardingPanelWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        guard let sheetParent else { return super.cancelOperation(sender) }
        sheetParent.endSheet(self)
    }

    override func performClose(_ sender: Any?) {
        guard let sheetParent else { return super.performClose(sender) }
        sheetParent.endSheet(self)
    }
}
