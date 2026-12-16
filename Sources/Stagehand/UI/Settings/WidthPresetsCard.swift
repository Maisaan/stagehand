import SwiftUI
import StagehandCore

/// Edits the width presets as whole percentages, for example "50, 75, 100".
/// The value commits on Return or when the field loses focus. Text that holds
/// no usable percentage is discarded and the saved presets are shown again.
struct WidthPresetsCard: View {
    @ObservedObject var model: StagehandModel
    @State private var text: String
    @FocusState private var isEditing: Bool

    init(model: StagehandModel) {
        self.model = model
        _text = State(initialValue: Self.format(model.widthPresets))
    }

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("Width presets")
                    Spacer()
                    TextField("50, 75, 100", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .frame(width: 160)
                        .focused($isEditing)
                        .onSubmit(commit)
                        .onChange(of: isEditing) { _, editing in
                            if !editing { commit() }
                        }
                        .accessibilityLabel("Width presets as percentages")
                    Text("%").foregroundStyle(.secondary)
                }
                Text(presetShortcutHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .onChange(of: model.widthPresets) { _, presets in
            if !isEditing { text = Self.format(presets) }
        }
    }

    private var presetShortcutHint: String {
        let next = model.shortcutBindings.first { $0.action == .nextWidthPreset && $0.isEnabled }
        let previous = model.shortcutBindings.first { $0.action == .previousWidthPreset && $0.isEnabled }
        let shortcuts: String
        switch (next, previous) {
        case (let next?, let previous?):
            shortcuts = "Use \(next.label) for wider presets and \(previous.label) for narrower ones."
        case (let next?, nil):
            shortcuts = "Use \(next.label) for wider presets. Enable Previous width preset in Shortcuts → Layout."
        case (nil, let previous?):
            shortcuts = "Use \(previous.label) for narrower presets. Enable Next width preset in Shortcuts → Layout."
        case (nil, nil):
            shortcuts = "Enable width preset shortcuts in Shortcuts → Layout."
        }
        return "Enter percentages from 25 to 100. Presets wrap at both ends. \(shortcuts)"
    }

    private func commit() {
        let parsed = Self.parse(text)
        if parsed.isEmpty {
            text = Self.format(model.widthPresets)
            return
        }
        let presets = SpaceState.normalizedWidthPresets(parsed)
        if presets != model.widthPresets { model.widthPresets = presets }
        text = Self.format(presets)
    }

    /// Percentages separated by commas, spaces, or semicolons. Values outside the
    /// supported range are clamped by `normalizedWidthPresets`; other text is ignored.
    nonisolated static func parse(_ text: String) -> [Double] {
        text.split { $0 == "," || $0 == ";" || $0.isWhitespace }
            .compactMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "%"))) }
            .filter(\.isFinite)
            .map { $0 / 100 }
    }

    nonisolated static func format(_ presets: [Double]) -> String {
        presets.map { String(Int(($0 * 100).rounded())) }.joined(separator: ", ")
    }
}
