import AppKit
import Combine
import SwiftUI

@MainActor
enum OnboardingWindow {
    static let contentSize = NSSize(width: 520, height: 600)

    /// With `onClose`, the window is meant to be shown as a sheet and offers its own Close.
    static func make(model: StagehandModel, onComplete: @escaping () -> Void,
                     onClose: (() -> Void)? = nil) -> NSWindow {
        let window = OnboardingPanelWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.configureAsStagehandWindow(title: "Welcome to Stagehand")
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(red: OnboardingBackground.base.red, green: OnboardingBackground.base.green,
                                         blue: OnboardingBackground.base.blue, alpha: 1)
        window.hasShadow = true
        window.contentMinSize = contentSize
        window.contentMaxSize = contentSize
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.hostStagehandContent(OnboardingView(model: model, onComplete: onComplete, onClose: onClose))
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
