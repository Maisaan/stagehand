import SwiftUI

enum StagehandStyle {
    enum Corner {
        static let iconTile: CGFloat = 6
        static let spaceChip: CGFloat = 8
        static let card: CGFloat = 12
        /// Concentric with the window: its corner less the 8 pt inset.
        static let insetPanel: CGFloat = window - 8
        static let panel: CGFloat = 24
        static let window: CGFloat = 26
    }

    static let cardFill = Color.white.opacity(0.05)
    static let selectedFill = Color.white.opacity(0.08)
    static let hairline = Color.white.opacity(0.08)
    static let edge = Color.white.opacity(0.12)
    static let inactiveDim = Color.black.opacity(0.64)
    static let legacyPanelFill = Color(white: 0.075).opacity(0.97)
}

extension View {
    /// The background, edge, and inactive dimming shared by Settings and Quick Controls.
    func stagehandSurface(cornerRadius: CGFloat) -> some View {
        modifier(StagehandSurface(cornerRadius: cornerRadius))
    }
}

extension View {
    /// Liquid Glass on macOS 26 and later; the opaque dark panel on earlier systems.
    func stagehandGlass(cornerRadius: CGFloat, tint: Color? = nil) -> some View {
        modifier(StagehandGlass(cornerRadius: cornerRadius, tint: tint))
    }
}

private struct StagehandGlass: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            content.glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
        } else {
            content
                .background(tint ?? StagehandStyle.legacyPanelFill, in: shape)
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
