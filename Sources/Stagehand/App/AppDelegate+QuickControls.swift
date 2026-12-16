import AppKit
import SwiftUI
import StagehandCore
import StagehandPlatform

extension AppDelegate {
    func toggleQuickControls(relativeTo button: NSStatusBarButton) {
        if quickControlsPanel?.isVisible == true {
            quickControlsPanel?.dismiss()
            return
        }
        guard let model else { return }
        let panel = quickControlsPanel ?? {
            let hostingView = FirstMouseHostingView(rootView: QuickControlsView(
                model: model,
                openSettings: { [weak self] in
                    self?.closeQuickControls { [weak self] in self?.openSettings() }
                },
                quit: { [weak self] in self?.quit() },
                requestAccessibility: { [weak self] in
                    self?.closeQuickControls { [weak self] in self?.model?.requestAccessibility() }
                }
            ))
            let panel = QuickControlsPanel(contentView: hostingView)
            panel.onDismiss = { [weak self] in self?.quickControlsDidDismiss() }
            quickControlsPanel = panel
            return panel
        }()
        model.refreshPermissions()
        panel.present(relativeTo: button)
        button.highlight(true)
        installQuickControlsOutsideClickMonitor()
    }

    func closeQuickControls(completion: (() -> Void)? = nil) {
        guard let panel = quickControlsPanel, panel.isVisible else {
            completion?()
            return
        }
        quickControlsCloseCompletion = completion
        panel.dismiss()
    }

    private func quickControlsDidDismiss() {
        statusItem?.button?.highlight(false)
        removeQuickControlsOutsideClickMonitor()
        let completion = quickControlsCloseCompletion
        quickControlsCloseCompletion = nil
        completion?()
    }

    private func installQuickControlsOutsideClickMonitor() {
        if quickControlsOutsideClickMonitor == nil {
            quickControlsOutsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.closeQuickControls() }
            }
        }
        if quickControlsLocalClickMonitor == nil {
            quickControlsLocalClickMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                guard let self,
                      event.window !== self.quickControlsPanel,
                      event.window !== self.statusItem?.button?.window,
                      !(event.window is NSColorPanel) else { return event }
                self.closeQuickControls()
                return event
            }
        }
    }

    func removeQuickControlsOutsideClickMonitor() {
        if let quickControlsOutsideClickMonitor {
            NSEvent.removeMonitor(quickControlsOutsideClickMonitor)
        }
        if let quickControlsLocalClickMonitor {
            NSEvent.removeMonitor(quickControlsLocalClickMonitor)
        }
        self.quickControlsOutsideClickMonitor = nil
        self.quickControlsLocalClickMonitor = nil
    }
}
