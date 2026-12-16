import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func revealDiagnosticLog() {
        diagnostics.record("log_revealed")
        diagnostics.flush()
        NSWorkspace.shared.activateFileViewerSelecting([diagnostics.logURL])
    }

    func clearDiagnosticLog() {
        diagnostics.clear()
    }

    func workspaceDetails() -> [String: String] {
        var details = [
            "activeSpace": String(state.activeSpaceIndex + 1),
            "pendingChanges": String(changes.count),
            "suspended": String(isSuspended),
            "windowCount": String(windows.count),
            "workerActive": String(changes.isProcessing)
        ]
        if let focusedWindow {
            details["focusedBundleIdentifier"] = focusedWindow.bundleIdentifier
            details["focusedPID"] = String(focusedWindow.pid)
            details["focusedWindowID"] = focusedWindow.id
        }
        return details
    }

    func recordSquareWindowCorner(windowID: String, size: CGSize) {
        diagnostics.record("window_corner_radius_zero", details: [
            "bundleIdentifier": windows.first { $0.id == windowID }?.bundleIdentifier ?? "",
            "width": String(Int(size.width)),
            "height": String(Int(size.height))
        ])
    }

    func recordWindowGeometry(
        event: String,
        windowID: String,
        requestedFrame: CGRect,
        beforeFrame: CGRect? = nil,
        actualFrame: CGRect?,
        details: @autoclosure () -> [String: String] = [:]
    ) {
        guard diagnostics.isEnabled else { return }
        let window = windows.first { $0.id == windowID }
        diagnostics.recordWindowGeometry(
            event: event,
            bundleIdentifier: window?.bundleIdentifier,
            pid: window?.pid,
            windowID: windowID,
            requestedFrame: requestedFrame,
            beforeFrame: beforeFrame,
            actualFrame: actualFrame,
            details: details()
        )
    }

    func recordNativeSpaceReadings(_ readings: NativeSpaceReadings) {
        func spaces<Key>(_ spaces: [Key: UInt64], label: (Key) -> String) -> String {
            spaces.map { "\(label($0.key))=\($0.value)" }.sorted().joined(separator: " ")
        }
        if readings.readerSymbol == nil {
            diagnostics.record("native_space_reader_unavailable")
        }
        diagnostics.record("native_space_readings", details: [
            "activeSpace": readings.activeSpace.map(String.init) ?? "none",
            "displaySpaces": spaces(readings.displaySpaces) { $0.logPrefix },
            "managedDisplaySpaces": spaces(readings.managedDisplaySpaces) { String($0.prefix(8)) },
            "screensHaveSeparateSpaces": String(readings.screensHaveSeparateSpaces),
            "reader": readings.readerSymbol ?? "unavailable",
            "tracking": readings.tracksEachDisplay ? "perDisplay" : "activeSpace"
        ])
    }
}
