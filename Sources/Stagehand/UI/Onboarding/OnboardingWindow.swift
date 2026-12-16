import AppKit
import Combine
import SwiftUI

@MainActor
enum OnboardingWindow {
    static let contentSize = NSSize(width: 520, height: 600)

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
