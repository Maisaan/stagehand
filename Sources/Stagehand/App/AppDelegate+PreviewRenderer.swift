import AppKit
import SwiftUI
import StagehandCore
import StagehandPlatform

extension AppDelegate {
    /// Render the real native settings views without starting window management or input monitoring.
    func renderPreviews(directory: String, model: StagehandModel) {
        let originalApp = NSWorkspace.shared.frontmostApplication
        // Keep the preview window conventional. Full-size transparent title bars rely on
        // WindowServer compositing, which `cacheDisplay` cannot capture reliably.
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: SettingsWindow.minimumContentSize),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Stagehand Preview"
        settingsWindow = window
        window.center()
        window.orderFrontRegardless()
        Task { @MainActor in
            do {
                let output = URL(fileURLWithPath: directory, isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

                @MainActor func capture(_ view: NSView, filename: String) throws {
                    let destination = output.appendingPathComponent(filename)
                    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    guard let data = bitmap.representation(using: .png, properties: [:]) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    try data.write(to: destination)
                    print("Rendered \(destination.path)")
                }

                @MainActor func render<Content: View>(
                    _ rootView: Content,
                    size: NSSize,
                    filename: String
                ) async throws {
                    let view = NSHostingView(rootView: rootView)
                    window.contentView = view
                    window.setContentSize(size)
                    view.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    try await Task.sleep(for: .milliseconds(250))
                    try capture(view, filename: filename)
                }

                let sizes = [
                    (suffix: "", size: SettingsWindow.minimumContentSize),
                    (suffix: "-expanded", size: NSSize(width: 900, height: 760))
                ]
                for section in SettingsPage.allCases {
                    for variant in sizes {
                        try await render(
                            SettingsView(model: model, initialTab: section),
                            size: variant.size,
                            filename: "\(section.rawValue.lowercased())\(variant.suffix).png"
                        )
                    }
                }

                try await render(
                    OnboardingView(model: model, onComplete: {}),
                    size: OnboardingWindow.contentSize,
                    filename: "onboarding.png"
                )
                try await render(
                    OnboardingView(model: model, onComplete: {}, initialStep: .overview),
                    size: OnboardingWindow.contentSize,
                    filename: "onboarding-overview.png"
                )
                try await render(
                    SettingsView(model: model, initialTab: .about, expandAboutDetails: true),
                    size: SettingsWindow.minimumContentSize,
                    filename: "about-details-expanded.png"
                )
                try await render(
                    QuickControlsView(
                        model: model,
                        openSettings: {},
                        quit: {},
                        requestAccessibility: {}
                    ),
                    size: NSSize(width: QuickControlsPanel.width, height: 400),
                    filename: "quick-controls.png"
                )

                let onboardingWindow = OnboardingWindow.make(model: model, onComplete: {})
                onboardingWindow.orderFrontRegardless()
                onboardingWindow.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(250))
                if let frameView = onboardingWindow.contentView?.superview {
                    try capture(frameView, filename: "onboarding-window.png")
                }
                onboardingWindow.orderOut(nil)
                print("Preview rendering passed. Window management was not started.")
            } catch {
                print("Preview rendering failed: \(error)")
            }
            window.orderOut(nil)
            _ = originalApp?.activate(options: [])
            NSApp.terminate(nil)
        }
    }
}
