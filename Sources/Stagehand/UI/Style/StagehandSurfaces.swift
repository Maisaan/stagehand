import SwiftUI

extension View {
    func stagehandSurface(cornerRadius: CGFloat) -> some View {
        modifier(StagehandSurface(cornerRadius: cornerRadius))
    }
}

extension View {
    func stagehandCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: StagehandStyle.Corner.card, style: .continuous)
        return background(StagehandStyle.cardFill, in: shape)
            .overlay { shape.stroke(StagehandStyle.hairline, lineWidth: 1) }
    }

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
