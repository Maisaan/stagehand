import AppKit
import SwiftUI

struct QuickControlsView: View {
    @ObservedObject var model: StagehandModel
    let openSettings: () -> Void
    let quit: () -> Void
    let requestAccessibility: () -> Void
    @State private var gapInput: Double

    init(
        model: StagehandModel,
        openSettings: @escaping () -> Void,
        quit: @escaping () -> Void,
        requestAccessibility: @escaping () -> Void
    ) {
        self.model = model
        self.openSettings = openSettings
        self.quit = quit
        self.requestAccessibility = requestAccessibility
        _gapInput = State(initialValue: GapInput.clamped(model.gap))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            SettingsCard {
                QuickRow("Stagehand") {
                    SwitchToggle("Stagehand", isOn: Binding(
                        get: { model.isRunning },
                        set: { enabled in toggleStagehand(enabled) }
                    ))
                }

                QuickDivider()

                QuickRow("Gesture navigation") {
                    SwitchToggle("Gesture navigation", isOn: $model.gesturesEnabled)
                }

                QuickDivider()

                QuickRow("Diagnostic logging") {
                    SwitchToggle("Diagnostic logging", isOn: $model.diagnosticLoggingEnabled)
                }

                QuickDivider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Tile gap")
                        Spacer()
                        GapInput(value: $gapInput) { model.gap = $0 }
                            .frame(width: 66, height: TextInputMetrics.height)
                        Text("pt")
                            .foregroundStyle(.secondary)
                    }
                    GapSlider(value: $gapInput, bounds: GapInput.tileGapBounds, accessibilityLabel: "Gap between tiles") {
                        if $0 != model.gap { model.gap = $0 }
                    }
                }
                .padding(12)

                QuickDivider()

                QuickRow("Space color") {
                    HStack(spacing: 8) {
                        HexColorInput(color: model.focusBorderColor) { color in
                            model.setFocusBorderColor(color)
                        }
                        .id(model.state.activeSpaceIndex)
                        .frame(width: 104, height: TextInputMetrics.height)
                        SpaceColorPicker(
                            "Space \(model.state.activeSpaceIndex + 1) color",
                            model: model,
                            spaceIndex: model.state.activeSpaceIndex,
                            color: model.focusBorderColor
                        )
                        .id(model.state.activeSpaceIndex)
                    }
                }
            }

            HStack(spacing: 8) {
                Button(action: openSettings) {
                    HStack(spacing: 7) {
                        PhosphorIcon(.gear)
                            .frame(width: 15, height: 15)
                        Text("Open Settings…")
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .footerButtonChrome()
                }
                .buttonStyle(.plain)

                Button(action: quit) {
                    PhosphorIcon(.power)
                        .frame(width: 15, height: 15)
                        .foregroundStyle(.secondary)
                        .frame(width: 38)
                        .frame(maxHeight: .infinity)
                        .footerButtonChrome()
                }
                .buttonStyle(.plain)
                .help("Quit Stagehand")
                .accessibilityLabel("Quit Stagehand")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 340)
        .stagehandGlass(cornerRadius: StagehandStyle.Corner.panel)
        .tint(.blue)
        .onChange(of: model.gap) { _, value in
            gapInput = GapInput.clamped(value)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 38, height: 38)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Stagehand")
                    .font(.headline)
                StatusLabel(StagehandRunStatus(isRunning: model.isRunning, isSuspended: model.isSuspended))
            }
            Spacer()
            Text("Space \(model.state.activeSpaceIndex + 1)")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    private func toggleStagehand(_ enabled: Bool) {
        if enabled {
            guard model.accessibilityGranted else {
                requestAccessibility()
                return
            }
            model.start()
        } else {
            model.pause()
        }
    }
}

private struct QuickDivider: View {
    var body: some View {
        StagehandStyle.hairline
            .frame(height: 1)
    }
}

private struct QuickRow<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer(minLength: 10)
            trailing
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 42)
    }
}

private extension View {
    func footerButtonChrome() -> some View {
        font(.callout.weight(.medium))
            .padding(.vertical, 9)
            .stagehandCard()
            .contentShape(RoundedRectangle(cornerRadius: StagehandStyle.Corner.card, style: .continuous))
    }
}
