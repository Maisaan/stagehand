import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    static func launchProbe(_ probeURL: URL, label: String, windows count: Int, reports: URL,
                            extraArguments: [String] = []) async -> NSRunningApplication? {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--windows", String(count), "--report", reports.path, "--label", label]
            + extraArguments
        return try? await NSWorkspace.shared.openApplication(at: probeURL, configuration: configuration)
    }

    static func waitForProbeWindows(_ windowCount: Int, in system: WindowSystem) async -> Bool {
        let discoveryDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while system.scanWindows().count < windowCount, ContinuousClock.now < discoveryDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return system.scanWindows().count == windowCount
    }

    // At an end of the ribbon; turn around.
    static func nextRapidSwitch(_ index: Int, predicted: inout WorkspaceState) -> NavigationAction {
        let action: NavigationAction = index % 7 == 3 || index % 11 == 5 ? .focusPrevious : .focusNext
        guard predicted.apply(action) else {
            let reverse: NavigationAction = action == .focusNext ? .focusPrevious : .focusNext
            predicted.apply(reverse)
            return reverse
        }
        return action
    }

    /// False when the change queue or ribbon motion was still busy at the timeout.
    @discardableResult
    func waitUntilIdle(timeout: Duration = .seconds(6), polling interval: Duration = .milliseconds(10)) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while changes.isProcessing || ribbonMotion.isRunning {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: interval)
        }
        return true
    }
}
