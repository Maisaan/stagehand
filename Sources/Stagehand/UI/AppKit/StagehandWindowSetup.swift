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
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.auxiliary, .fullScreenNone]
    }

    func hostStagehandContent<Content: View>(_ content: Content) {
        contentView = NSHostingView(rootView: content.environment(\.windowCornerRadius, contentCornerRadius))
    }
}
