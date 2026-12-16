import AppKit
import StagehandCore
import StagehandPlatform

extension AppDelegate {
    @objc func openSettings() {
        guard let model else { return }
        if settingsWindow == nil {
            let window = SettingsWindow.make(model: model) { [weak self] in
                self?.openOnboarding()
            }
            window.delegate = self
            settingsWindow = window
        }
        model.refreshPermissions()
        model.refreshLaunchAtLogin()
        NSApp.setActivationPolicy(.regular)
        if let frontmostApplication = NSWorkspace.shared.frontmostApplication,
           frontmostApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            let didActivate = NSRunningApplication.current.activate(
                from: frontmostApplication,
                options: []
            )
            if !didActivate { NSApp.activate() }
        } else {
            NSApp.activate()
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        if let settingsWindow { model.manageOwnWindow(settingsWindow) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === onboardingWindow { onboardingWindow = nil }
        guard window === settingsWindow else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    /// From open Settings, onboarding is a sheet that rides on the Settings tile.
    /// Otherwise, as on first launch, it is a window of its own.
    @objc func openOnboarding() {
        guard let model else { return }
        model.refreshPermissions()
        NSApp.activate()
        if let onboardingWindow {
            (onboardingWindow.sheetParent ?? onboardingWindow).makeKeyAndOrderFront(nil)
            return
        }
        if let settingsWindow, settingsWindow.isVisible {
            let sheet = OnboardingWindow.make(model: model, onComplete: { [weak self] in
                self?.completeOnboarding()
            }, onClose: { [weak settingsWindow, weak self] in
                guard let sheet = self?.onboardingWindow else { return }
                settingsWindow?.endSheet(sheet)
            })
            onboardingWindow = sheet
            settingsWindow.makeKeyAndOrderFront(nil)
            settingsWindow.beginSheet(sheet) { [weak self, weak sheet] _ in
                if self?.onboardingWindow === sheet { self?.onboardingWindow = nil }
            }
            return
        }
        let window = OnboardingWindow.make(model: model) { [weak self] in
            self?.completeOnboarding()
        }
        window.delegate = self
        onboardingWindow = window
        window.makeKeyAndOrderFront(nil)
        model.manageOwnWindow(window)
    }

    private func completeOnboarding() {
        UserDefaults.standard.set(true, forKey: PreferenceKey.onboardingComplete)
        if let onboardingWindow, let parent = onboardingWindow.sheetParent {
            parent.endSheet(onboardingWindow)
        } else {
            onboardingWindow?.close()
        }
        onboardingWindow = nil
        if model?.accessibilityGranted == true, model?.recoverInterruptedSession() == false { model?.start() }
    }
}
