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
                    Toggle("Stagehand", isOn: Binding(
                        get: { model.isRunning },
                        set: { enabled in toggleStagehand(enabled) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                QuickDivider()

                QuickRow("Gesture navigation") {
                    Toggle("Gesture navigation", isOn: $model.gesturesEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                QuickDivider()

                QuickRow("Diagnostic logging") {
                    Toggle("Diagnostic logging", isOn: $model.diagnosticLoggingEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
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
                    Slider(
                        value: Binding(get: { gapInput }, set: { gapInput = $0.rounded() }),
                        in: GapInput.tileGapBounds
                    ) { editing in
                        if !editing, gapInput != model.gap { model.gap = gapInput }
                    }
                    .accessibilityLabel("Gap between tiles")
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
        .stagehandSurface(cornerRadius: StagehandStyle.Corner.panel)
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
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.isSuspended ? Color.orange : model.isRunning ? .green : .secondary)
                        .frame(width: 6, height: 6)
                    Text(statusText)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text("Space \(model.state.activeSpaceIndex + 1)")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        model.isSuspended ? "Waiting for managed desktop" : model.isRunning ? "Running" : "Paused"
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
        let shape = RoundedRectangle(cornerRadius: StagehandStyle.Corner.card, style: .continuous)
        return font(.callout.weight(.medium))
            .padding(.vertical, 9)
            .background(StagehandStyle.cardFill, in: shape)
            .overlay { shape.stroke(StagehandStyle.hairline, lineWidth: 1) }
            .contentShape(shape)
    }
}
