import SwiftUI

struct IconButtonLabel: View {
    let symbol: PhosphorIconName
    let iconSide: CGFloat
    var hitSide: CGFloat = 24

    var body: some View {
        PhosphorIcon(symbol)
            .frame(width: iconSide, height: iconSide)
            .frame(width: hitSide, height: hitSide)
            .contentShape(Rectangle())
    }
}
