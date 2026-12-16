import SwiftUI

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
