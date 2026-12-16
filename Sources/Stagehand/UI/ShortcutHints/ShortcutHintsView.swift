import SwiftUI

/// A short list grouped like macOS Settings: a heading over a rounded box per group,
/// faint lines between rows, and each row's chord right-aligned against a key column.
struct ShortcutHintsView: View {
    @ObservedObject var model: ShortcutHintsModel
    static let width: CGFloat = 300
    private static let keyColumnWidth: CGFloat = 50

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.sections.enumerated()), id: \.element.id) { index, section in
                Text(section.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
                    .padding(.top, index == 0 ? 0 : 16)
                    .padding(.bottom, 7)
                VStack(spacing: 0) {
                    ForEach(Array(section.hints.enumerated()), id: \.element.id) { row, hint in
                        if row > 0 { StagehandStyle.hairline.frame(height: 1) }
                        hintRow(hint)
                    }
                }
                .padding(.horizontal, 12)
                .stagehandCard()
            }
            if let tip = model.swipeTip {
                HStack(alignment: .center, spacing: 11) {
                    TrackpadGlyph()
                        .frame(width: 26, height: 26)
                        .background(Color.blue.gradient,
                                    in: RoundedRectangle(cornerRadius: StagehandStyle.Corner.iconTile, style: .continuous))
                    Text(tip)
                        .font(.system(size: 12, weight: .medium))
                        .lineSpacing(2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .stagehandCard()
                .padding(.top, 14)
            }
        }
        .padding(14)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .stagehandGlass(cornerRadius: StagehandStyle.Corner.panel)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Stagehand shortcuts")
    }

    private func hintRow(_ hint: ShortcutHint) -> some View {
        HStack(spacing: 9) {
            Text(hint.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
            Spacer(minLength: 10)
            Text(hint.modifiers.replacingOccurrences(of: " ", with: ""))
                .font(.system(size: 12, weight: .medium))
                .tracking(2)
                .foregroundStyle(.white.opacity(0.55))
            HStack(spacing: 4) {
                ForEach(hint.keys, id: \.self) { key in
                    Text(key)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.horizontal, 6)
                        .frame(minWidth: 22, minHeight: 22)
                        .background(.white.opacity(0.13),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .frame(minWidth: Self.keyColumnWidth, alignment: .trailing)
        }
        .lineLimit(1)
        .frame(height: 34)
    }
}

/// A trackpad outline with three fingertips.
private struct TrackpadGlyph: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .stroke(.white.opacity(0.9), lineWidth: 1.2)
            HStack(alignment: .top, spacing: 1.8) {
                Circle().frame(width: 2.2, height: 2.2).padding(.top, 1.5)
                Circle().frame(width: 2.2, height: 2.2)
                Circle().frame(width: 2.2, height: 2.2).padding(.top, 1.5)
            }
            .foregroundStyle(.white)
        }
        .frame(width: 16, height: 14)
    }
}
