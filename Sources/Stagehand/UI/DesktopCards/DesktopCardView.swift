import SwiftUI

struct DesktopCardView: View {
    @ObservedObject var model: DesktopCardModel

    var body: some View {
        let content = model.content
        HStack(spacing: DesktopCardContent.tileSpacing) {
            spaceTile(number: content.spaceNumber)
            Image(systemName: "display")
                .font(.system(size: 16))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background {
                    SpaceTintedSelection(color: Color(nsColor: model.spaceColor))
                }
                .accessibilityHidden(true)
        }
        .padding(.leading, DesktopCardContent.padding)
        .padding(.trailing, DesktopCardContent.trailingPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .stagehandGlass(cornerRadius: StagehandStyle.Corner.panel)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Space \(content.spaceNumber), Empty space")
    }

    private func spaceTile(number: Int) -> some View {
        let color = model.spaceColor
        let ink: Color = color.isLight ? .black : .white
        return VStack(spacing: 3) {
            Text("SPACE")
                .font(.system(size: 7.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(ink.opacity(0.6))
            Text("\(number)")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(ink)
        }
        .frame(width: DesktopCardContent.spaceTileSide, height: DesktopCardContent.spaceTileSide)
        .background(Color(nsColor: color).gradient,
                    in: RoundedRectangle(cornerRadius: StagehandStyle.Corner.card, style: .continuous))
        .accessibilityHidden(true)
    }
}
