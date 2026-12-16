import SwiftUI
import StagehandPlatform

extension SettingsView {
    var shortcuts: some View {
        SettingsSection("Keyboard shortcuts") {
            VStack(spacing: 12) {
                Picker("Shortcut category", selection: $shortcutPage) {
                    ForEach(ShortcutPage.allCases) { page in
                        Text(page.rawValue).tag(page)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .accessibilityLabel("Shortcut category")

                SettingsCard {
                    switch shortcutPage {
                    case .navigation:
                        shortcutRows(groups: [.windowNavigation, .spaceNavigation])
                    case .arrange:
                        shortcutRows(groups: [.windowOrder, .tileLayout, .windowSize])
                    case .spaces:
                        spaceShortcutGroup("Switch spaces", group: .spaceSwitching)
                        Divider()
                        spaceShortcutGroup("Share current window", group: .spaceSharing)
                        Divider()
                        spaceShortcutGroup("Move current window", group: .spaceMoving)
                        Divider()
                        shortcutRows(groups: [.displayMoving])
                    case .stagehand:
                        shortcutRows(groups: [.stagehand])
                    }
                }
            }
        }
    }

    /// The rows of each group in turn, so a binding added later still sits with its group.
    private func shortcutRows(groups: [ShortcutBinding.Group]) -> some View {
        let bindings = groups.flatMap { group in model.shortcutBindings.filter { $0.group == group } }
        return Group {
            ForEach(Array(bindings.enumerated()), id: \.element.id) { index, binding in
                if index > 0 { Divider() }
                shortcutRow(binding)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 42)
            }
        }
    }

    private func spaceShortcutGroup(_ title: String, group: ShortcutBinding.Group) -> some View {
        let bindings = model.shortcutBindings.filter { $0.group == group }
        let isExpanded = expandedShortcutGroup == group
        return VStack(spacing: 0) {
            Button {
                expandedShortcutGroup = isExpanded ? nil : group
            } label: {
                HStack(spacing: 8) {
                    PhosphorIcon(.caretRight)
                        .frame(width: 11, height: 11)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    Text(title)
                    Spacer()
                    Text("\(bindings.count) shortcuts")
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                VStack(spacing: 0) {
                    Divider()
                    ForEach(Array(bindings.enumerated()), id: \.element.id) { index, binding in
                        if index > 0 { Divider() }
                        shortcutRow(binding)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 42)
                    }
                }
            }
        }
    }

    private func shortcutRow(_ binding: ShortcutBinding) -> some View {
        HStack(spacing: 10) {
            Toggle(binding.title, isOn: Binding(
                get: { binding.isEnabled },
                set: { enabled in
                    shortcutError = model.setShortcutEnabled(id: binding.id, enabled: enabled)
                }
            ))
            .toggleStyle(.checkbox)
            Spacer(minLength: 8)
            ShortcutRecorder(
                title: binding.title,
                label: binding.label,
                onRecord: { key, modifiers, keyLabel in
                    shortcutError = model.setShortcut(
                        id: binding.id,
                        key: key,
                        modifiers: modifiers,
                        keyLabel: keyLabel
                    )
                },
                onRecordingChange: model.setShortcutRecording
            )
            .frame(width: 104, height: 24)
            ZStack {
                if !binding.isDefault {
                    let defaultLabel = ShortcutBinding.defaultBinding(id: binding.id)?.label ?? "its default"
                    Button {
                        model.resetShortcut(id: binding.id)
                    } label: {
                        PhosphorIcon(.arrowCounterClockwise)
                            .frame(width: 14, height: 14)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help("Reset \(binding.title) to \(defaultLabel)")
                    .accessibilityLabel("Reset \(binding.title) to default")
                }
            }
            .frame(width: 24)
        }
    }
}
