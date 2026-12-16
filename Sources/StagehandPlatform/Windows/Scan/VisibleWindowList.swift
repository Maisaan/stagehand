import AppKit

typealias VisibleWindow = (pid: pid_t, windowNumber: CGWindowID, frame: CGRect, isModalPanel: Bool)

enum VisibleWindowList {
    /// Normal-level windows on the current Desktop. App-modal alerts sit at the
    /// modal panel level instead. A WindowServer round trip; see readOffMain.
    static func read(includingModalPanels: Bool = false) -> [VisibleWindow] {
        guard let info = MainThreadActivity.during("windowList", {
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        }) as? [[String: Any]] else { return [] }
        let modalPanelLevel = Int(CGWindowLevelForKey(.modalPanelWindow))
        return info.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? NSNumber,
                  let windowNumber = window[kCGWindowNumber as String] as? NSNumber,
                  let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0 || includingModalPanels && layer == modalPanelLevel,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return (pid.int32Value, windowNumber.uint32Value, frame, layer != 0)
        }
    }

    /// The window list read on the scan queue. On 2026-10-25, with WindowServer
    /// loaded, one main-thread read waited 9 s; the main thread's own window
    /// ordering then waited behind it, so the callers also avoid reading during
    /// a switch.
    @MainActor
    static func readOffMain(includingModalPanels: Bool = false) async -> [VisibleWindow] {
        await WindowQueues.result(on: WindowQueues.scan) { read(includingModalPanels: includingModalPanels) }
    }
}
