import AppKit
import SwiftUI

extension SettingsView {
    var about: some View {
        Group {
            SettingsCard {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 58, height: 58)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Stagehand")
                            .font(.title3.weight(.semibold))
                        Text("A trackpad-first window manager")
                            .foregroundStyle(.secondary)
                        Text("Version \(appVersion)")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
                .padding(16)
            }

            SettingsSection("How Stagehand works") {
                SettingsCard {
                    SettingsDisclosureRow("Typing protection", initiallyExpanded: expandAboutDetails) {
                        Text("While switching windows, Stagehand briefly buffers keystrokes until the new window has focus. It never writes them to disk or includes them in logs.")
                    }

                    Divider()

                    SettingsDisclosureRow("Current limits", initiallyExpanded: expandAboutDetails) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Stagehand manages standard windows on each display, on the macOS desktop each one showed at Start. Each display needs a free left or right edge; when one has displays on both sides, Stagehand manages the built-in display alone. It ignores full-screen windows.")
                            Text("Pause or quit Stagehand to restore each window to the position and size captured at startup.")
                        }
                    }
                }
            }

            SettingsSection("Onboarding") {
                SettingsCard {
                    SettingsRow("Run onboarding again") {
                        Button("Open…", action: showOnboarding)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 8))
                            .controlSize(.regular)
                            .tint(.white)
                    }
                }
            }
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    func openSettingsPane(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }
}
