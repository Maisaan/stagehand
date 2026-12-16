import AppKit
import SwiftUI
import StagehandCore
import StagehandPlatform

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var statusItem: NSStatusItem?
    var statusMenu: NSMenu?
    var quickControlsPanel: QuickControlsPanel?
    var quickControlsCloseCompletion: (() -> Void)?
    var quickControlsOutsideClickMonitor: Any?
    var quickControlsLocalClickMonitor: Any?
    var settingsWindow: NSWindow?
    var onboardingWindow: NSWindow?
    var model: StagehandModel?
    var activationObserver: NSObjectProtocol?
    var instanceLock: InstanceLock?

    override init() {
        super.init()
    }

    init(model: StagehandModel) {
        self.model = model
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let started = ProcessLaunchDate.launchDate(pid: getpid()) {
            launchFinishedMilliseconds = Int(Date().timeIntervalSince(started) * 1_000)
        }
        let arguments = ProcessInfo.processInfo.arguments
        let isDiagnosticRun = arguments.contains {
            $0.hasPrefix("--diagnose-") || $0 == "--acceptance" || $0 == "--benchmark" || $0 == "--render-previews"
        }
        if let refusal = claimSingleInstance() {
            refuseToLaunch(refusal, arguments: arguments, diagnostic: isDiagnosticRun)
            return
        }
        if startFocusDiagnostics(arguments) { return }
        let modelBegan = Date()
        let model = StagehandModel(
            diagnosticLogURL: argumentValue(after: "--diagnostic-log", in: arguments)
                .map { URL(fileURLWithPath: $0) } ?? DiagnosticLogger.defaultLogURL,
            persistence: isDiagnosticRun ? .ephemeral : .standard
        )
        modelInitMilliseconds = Int(Date().timeIntervalSince(modelBegan) * 1_000)
        self.model = model
        if runLaunchCommand(arguments, model: model) { return }
        model.showSettings = { [weak self] in self?.openSettings() }
        model.onStateChange = { [weak self] in self?.updateMenu() }
        NSApp.mainMenu = makeApplicationMenu()
        installStatusItem()
        updateMenu()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.model?.refreshPermissions()
                self?.model?.refreshLaunchAtLogin()
            }
        }
        resumeLastSession(model)
    }

    private func resumeLastSession(_ model: StagehandModel) {
        let lastSessionEnd = model.lastSessionEnd
        let interrupted = model.recoverInterruptedSession()
        if !UserDefaults.standard.bool(forKey: PreferenceKey.onboardingComplete) {
            openOnboarding()
        } else if model.accessibilityGranted, interrupted, lastSessionEnd == "application_termination" {
            model.startAfterRecovery = true
            model.finishRecoveryIfReady()
        } else if model.accessibilityGranted && !interrupted {
            let startBegan = Date()
            model.start()
            var timing = ["startMilliseconds": String(Int(Date().timeIntervalSince(startBegan) * 1_000))]
            if let launchFinishedMilliseconds { timing["launchFinishedMilliseconds"] = String(launchFinishedMilliseconds) }
            if let modelInitMilliseconds { timing["modelInitMilliseconds"] = String(modelInitMilliseconds) }
            model.diagnostics.record("launch_timing", details: timing)
            recordLaunchWindowOrder(model)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.shutDown()
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        removeQuickControlsOutsideClickMonitor()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    @objc func toggleRunning() {
        guard let model else { return }
        model.isRunning ? model.pause() : model.start()
    }

    @objc func changeSpace(_ sender: NSMenuItem) {
        model?.navigate(.goToSpace(index: sender.tag))
    }

    @objc func quit() { NSApp.terminate(nil) }
}
