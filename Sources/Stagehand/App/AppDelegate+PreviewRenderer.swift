import AppKit
import SwiftUI
import StagehandCore
import StagehandPlatform

extension AppDelegate {
    private static let expandedSettingsPreviewSize = NSSize(width: 900, height: 760)
    private static let quickControlsPreviewHeight: CGFloat = 400
    private static let previewSettleDelay = Duration.milliseconds(250)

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
                try await renderPreviewViews(model: model, in: window, to: output)
                try await renderOnboardingWindowPreview(model: model, to: output)
                print("Preview rendering passed. Window management was not started.")
            } catch {
                print("Preview rendering failed: \(error)")
            }
            window.orderOut(nil)
            _ = originalApp?.activate(options: [])
            NSApp.terminate(nil)
        }
    }

    private func renderPreviewViews(model: StagehandModel, in window: NSWindow, to output: URL) async throws {
        let sizes = [
            (suffix: "", size: SettingsWindow.minimumContentSize),
            (suffix: "-expanded", size: Self.expandedSettingsPreviewSize)
        ]
        for section in SettingsPage.allCases {
            for variant in sizes {
                try await renderPreview(
                    SettingsView(model: model, initialTab: section),
                    in: window,
                    size: variant.size,
                    to: output.appendingPathComponent("\(section.rawValue.lowercased())\(variant.suffix).png")
                )
            }
        }

        try await renderPreview(
            OnboardingView(model: model, onComplete: {}),
            in: window,
            size: OnboardingWindow.contentSize,
            to: output.appendingPathComponent("onboarding.png")
        )
        try await renderPreview(
            OnboardingView(model: model, onComplete: {}, initialStep: .overview),
            in: window,
            size: OnboardingWindow.contentSize,
            to: output.appendingPathComponent("onboarding-overview.png")
        )
        try await renderPreview(
            SettingsView(model: model, initialTab: .about, expandAboutDetails: true),
            in: window,
            size: SettingsWindow.minimumContentSize,
            to: output.appendingPathComponent("about-details-expanded.png")
        )
        try await renderPreview(
            QuickControlsView(
                model: model,
                openSettings: {},
                quit: {},
                requestAccessibility: {}
            ),
            in: window,
            size: NSSize(width: QuickControlsPanel.width, height: Self.quickControlsPreviewHeight),
            to: output.appendingPathComponent("quick-controls.png")
        )
    }

    private func renderOnboardingWindowPreview(model: StagehandModel, to output: URL) async throws {
        let onboardingWindow = OnboardingWindow.make(model: model, onComplete: {})
        onboardingWindow.orderFrontRegardless()
        onboardingWindow.displayIfNeeded()
        try await Task.sleep(for: Self.previewSettleDelay)
        if let frameView = onboardingWindow.contentView?.superview {
            try capturePreview(frameView, to: output.appendingPathComponent("onboarding-window.png"))
        }
        onboardingWindow.orderOut(nil)
    }

    private func renderPreview<Content: View>(
        _ rootView: Content,
        in window: NSWindow,
        size: NSSize,
        to destination: URL
    ) async throws {
        let view = NSHostingView(rootView: rootView)
        window.contentView = view
        window.setContentSize(size)
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: Self.previewSettleDelay)
        try capturePreview(view, to: destination)
    }

    private func capturePreview(_ view: NSView, to destination: URL) throws {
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
}
