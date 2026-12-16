import AppKit
import SwiftUI

/// A space's number on glass tinted with its colour, wherever a space is named.
struct SpaceChip: View {
    let number: Int
    let color: NSColor
    let side: CGFloat

    var body: some View {
        Text("\(number)")
            .font(.system(size: side * 0.5, weight: .bold, design: .rounded))
            .foregroundStyle(color.isLight ? Color.black.opacity(0.8) : .white)
            .frame(width: side, height: side)
            .background(Color(nsColor: color).gradient,
                        in: RoundedRectangle(cornerRadius: side >= 32 ? StagehandStyle.Corner.card : StagehandStyle.Corner.spaceChip,
                                             style: .continuous))
            .accessibilityHidden(true)
    }
}
