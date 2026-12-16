import SwiftUI

extension SettingsView {
    var general: some View {
        Group {
            SettingsSection(nil) {
                SettingsCard {
                    SettingsRow("Launch at login") {
                        Toggle("Launch at login", isOn: Binding(
                            get: { model.launchAtLoginEnabled },
                            set: { enabled in
                                do {
                                    try model.setLaunchAtLoginEnabled(enabled)
                                } catch {
                                    launchAtLoginError = "Stagehand couldn't update this setting. \(error.localizedDescription)"
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    Divider()

                    SettingsRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Stagehand")
                            StatusLabel(
                                title: model.isSuspended ? "Waiting for managed desktop" : model.isRunning ? "Running" : "Paused",
                                color: model.isSuspended ? .orange : model.isRunning ? .green : .secondary
                            )
                        }
                    } trailing: {
                        Toggle("Stagehand", isOn: Binding(
                            get: { model.isRunning },
                            set: { enabled in
                                if enabled {
                                    if model.accessibilityGranted { model.start() }
                                    else { model.requestAccessibility() }
                                } else {
                                    model.pause()
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    Divider()

                    SettingsRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Accessibility")
                            StatusLabel(
                                title: model.accessibilityGranted ? "Granted" : "Required",
                                color: model.accessibilityGranted ? .green : .orange
                            )
                        }
                    } trailing: {
                        Button(model.accessibilityGranted ? "Open System Settings…" : "Allow…") {
                            if model.accessibilityGranted {
                                openSettingsPane("com.apple.preference.security?Privacy_Accessibility")
                            } else {
                                model.requestAccessibility()
                            }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 8))
                        .controlSize(.regular)
                        .tint(.white)
                    }
                }
            } footer: {
                if model.launchAtLoginRequiresApproval {
                    Text("Allow Stagehand in System Settings > General > Login Items.")
                }
            }

            SettingsSection("File explorer") {
                SettingsCard {
                    SettingsRow("Bottom-left hot corner") {
                        Toggle("Bottom-left hot corner", isOn: $model.fileExplorerHotCornerEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    Divider()
                    SettingsRow("Require notch hover") {
                        Toggle("Require notch hover", isOn: $model.fileExplorerRequiresNotchHover)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
            } footer: {
                Text("When hover is required, use the shortcut with the pointer at the top center of the display. The ⌃⌥ bottom-left hot corner works independently.")
            }

            SettingsSection("Gestures") {
                SettingsCard {
                    SettingsRow {
                        HStack(spacing: 6) {
                            Text("Gesture navigation")
                            Button {
                                showingGestureHelp = true
                            } label: {
                                PhosphorIcon(.info)
                                    .frame(width: 13, height: 13)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Gesture navigation help")
                            .help("Gesture navigation help")
                            .popover(isPresented: $showingGestureHelp, arrowEdge: .bottom) {
                                Text("Three-finger swipes move between windows and spaces. Set macOS trackpad gestures to four fingers, and Swipe between pages to two fingers or off, to avoid conflicts.")
                                    .frame(width: 280, alignment: .leading)
                                    .padding(12)
                            }
                        }
                    } trailing: {
                        Toggle("Gesture navigation", isOn: $model.gesturesEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    Divider()
                    SettingsRow("Arrow shortcut swipes") {
                        Toggle("Arrow shortcut swipes", isOn: $model.shortcutSwipesEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .help("A three-finger swipe triggers an enabled arrow shortcut. The direction is set below.")
                    }
                    Divider()
                    SettingsRow("Reverse shortcut swipe direction") {
                        Toggle("Reverse shortcut swipe direction", isOn: $model.reverseShortcutSwipeDirection)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(!model.shortcutSwipesEnabled)
                            .help("When on, swiping left acts like the right arrow, and swiping up acts like the down arrow. Turn off to match the arrow direction.")
                    }
                    Divider()
                    SettingsRow("Trackpad settings") {
                        Button("Open…") { openSettingsPane("com.apple.Trackpad-Settings.extension") }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 8))
                            .controlSize(.regular)
                            .tint(.white)
                    }
                }
            }

            if model.warning != nil || !model.inputIssues.isEmpty {
                SettingsSection("Needs attention") {
                    SettingsCard {
                        if let warning = model.warning {
                            warningRow(warning, dismissible: true)
                        }
                        ForEach(Array(model.inputIssues.enumerated()), id: \.offset) { index, issue in
                            if model.warning != nil || index > 0 { Divider() }
                            warningRow(issue, dismissible: false)
                        }
                    }
                }
            }

            SettingsSection("Diagnostics") {
                SettingsCard {
                    SettingsRow("Diagnostic logging") {
                        Toggle("Diagnostic logging", isOn: $model.diagnosticLoggingEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    Divider()
                    HStack(spacing: 0) {
                        SettingsActionButton("Show in Finder") { model.revealDiagnosticLog() }
                            .disabled(!model.diagnosticLoggingEnabled)
                        Divider()
                        SettingsActionButton("Clear Log", role: .destructive) { model.clearDiagnosticLog() }
                            .foregroundStyle(.red)
                    }
                    .frame(height: 40)
                }
            }
        }
    }

    private func warningRow(_ message: String, dismissible: Bool) -> some View {
        SettingsRow {
            HStack(spacing: 7) {
                PhosphorIcon(.warning)
                    .frame(width: 16, height: 16)
                Text(message)
            }
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } trailing: {
            if dismissible {
                Button { model.dismissWarning() } label: {
                    PhosphorIcon(.xCircle)
                        .frame(width: 12, height: 12)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss warning")
            }
        }
    }
}
