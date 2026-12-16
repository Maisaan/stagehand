import SwiftUI

enum StagehandStyle {
    enum Corner {
        static let iconTile: CGFloat = 6
        static let card: CGFloat = 12
        static let panel: CGFloat = 20
        static let window: CGFloat = 26
    }

    static let cardFill = Color.white.opacity(0.05)
    static let selectedFill = Color.white.opacity(0.08)
    static let hairline = Color.white.opacity(0.08)
    static let edge = Color.white.opacity(0.12)
    static let inactiveDim = Color.black.opacity(0.64)
}

extension View {
    /// The background, edge, and inactive dimming shared by Settings and Quick Controls.
    func stagehandSurface(cornerRadius: CGFloat) -> some View {
        modifier(StagehandSurface(cornerRadius: cornerRadius))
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
