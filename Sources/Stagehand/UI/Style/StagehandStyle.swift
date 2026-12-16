import AppKit
import StagehandPlatform
import SwiftUI

enum StagehandStyle {
    enum Corner {
        static let iconTile: CGFloat = 6
        static let spaceChip: CGFloat = 8
        static let card: CGFloat = 12
        static let panel: CGFloat = 24
    }
    static let insetPanelMargin: CGFloat = 8

    static let cardFill = Color.white.opacity(0.05)
    static let selectedFill = Color.white.opacity(0.08)
    static let hairline = Color.white.opacity(0.08)
    static let edge = Color.white.opacity(0.12)
    static let inactiveDim = Color.black.opacity(0.64)
    static let legacyPanelFill = Color(white: 0.075).opacity(0.97)
}

extension NSColor {
    /// Whether black text reads better than white on this colour.
    var isLight: Bool {
        guard let rgb = usingColorSpace(.sRGB) else { return true }
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent > 0.5
    }
}

extension EnvironmentValues {
    /// The corner macOS draws the hosting window's frame with, so content drawn to the
    /// window's edge follows the same outline as the frame and the focus border.
    @Entry var windowCornerRadius: CGFloat = WindowCornerRadius.fallback
}
