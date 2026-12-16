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

struct IconTile: View {
    let symbol: PhosphorIconName
    let color: Color
    var side: CGFloat = 22

    var body: some View {
        PhosphorIcon(symbol)
            .foregroundStyle(.white)
            .frame(width: side * 0.64, height: side * 0.64)
            .frame(width: side, height: side)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: StagehandStyle.Corner.iconTile, style: .continuous))
            .accessibilityHidden(true)
    }
}

extension NSColor {
    /// Whether black text reads better than white on this colour.
    var isLight: Bool {
        guard let rgb = usingColorSpace(.sRGB) else { return true }
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent > 0.5
    }
}

extension View {
    /// The background, edge, and inactive dimming shared by Settings and Quick Controls.
    func stagehandSurface(cornerRadius: CGFloat) -> some View {
        modifier(StagehandSurface(cornerRadius: cornerRadius))
    }
}

extension View {
    /// The rounded group behind rows, as in Settings.
    func stagehandCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: StagehandStyle.Corner.card, style: .continuous)
        return background(StagehandStyle.cardFill, in: shape)
            .overlay { shape.stroke(StagehandStyle.hairline, lineWidth: 1) }
    }

    /// Liquid Glass on macOS 26 and later; the opaque dark panel on earlier systems.
    func stagehandGlass(cornerRadius: CGFloat) -> some View {
        modifier(StagehandGlass(cornerRadius: cornerRadius))
    }
}

private struct StagehandGlass: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(StagehandStyle.legacyPanelFill, in: shape)
                .overlay { shape.stroke(StagehandStyle.edge, lineWidth: 1) }
        }
    }
}

private struct StagehandSurface: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(.thickMaterial)
                    if controlActiveState == .inactive {
                        shape.fill(StagehandStyle.inactiveDim)
                    }
                }
            }
            .clipShape(shape)
            .overlay { shape.stroke(StagehandStyle.edge, lineWidth: 1) }
    }
}

extension EnvironmentValues {
    /// The corner macOS draws the hosting window's frame with, so content drawn to the
    /// window's edge follows the same outline as the frame and the focus border.
    @Entry var windowCornerRadius: CGFloat = WindowCornerRadius.fallback
}

extension NSWindow {
    var contentCornerRadius: CGFloat { nativeCornerRadius ?? WindowCornerRadius.fallback }
}
