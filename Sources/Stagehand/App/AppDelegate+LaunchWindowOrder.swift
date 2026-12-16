import AppKit
import StagehandCore
import StagehandPlatform

extension AppDelegate {
    func recordLaunchWindowOrder(_ model: StagehandModel) {
        Task { @MainActor [weak model] in
            try? await Task.sleep(for: .seconds(2))
            guard let model, model.isRunning, model.diagnostics.isEnabled,
                  let focusedID = model.state.focusedWindowID else { return }
            let focusedNumber = model.windowSystem.windowNumber(for: focusedID)
            let front = await Task.detached { Self.frontWindows(limit: 3) }.value
            model.diagnostics.record("launch_window_order", details: [
                "front": front.map { "\($0.owner)#\($0.number)" }.joined(separator: " > "),
                "focusedWindowID": focusedID,
                "focusedIsFrontmost": String(front.first.map { $0.number == focusedNumber } ?? false)
            ])
        }
    }

    nonisolated private static func frontWindows(limit: Int) -> [(owner: String, number: CGWindowID)] {
        WindowServerWindows.onScreenFrontToBack().lazy.filter { $0.level == 0 }.prefix(limit).map {
            (NSRunningApplication(processIdentifier: $0.ownerPID)?.bundleIdentifier ?? "pid \($0.ownerPID)", $0.number)
        }
    }
}
