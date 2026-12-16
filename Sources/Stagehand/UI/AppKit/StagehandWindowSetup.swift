import AppKit
import SwiftUI

extension NSWindow {
    func configureAsStagehandWindow(title: String) {
        self.title = title
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isReleasedWhenClosed = false
        isOpaque = false
        // The settings design uses white dividers, selection fills, and button tints
        // over a dark material. Pin the appearance so Light Mode cannot wash them out.
        appearance = NSAppearance(named: .darkAqua)
        // Settings belongs to Stage Manager as a utility window, but must never
        // join another app's native full-screen Space.
        collectionBehavior = [.auxiliary, .fullScreenNone]
    }

    func hostStagehandContent<Content: View>(_ content: Content) {
        contentView = NSHostingView(rootView: content.environment(\.windowCornerRadius, contentCornerRadius))
    }
}
