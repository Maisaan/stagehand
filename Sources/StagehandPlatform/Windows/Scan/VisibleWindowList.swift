import AppKit

typealias VisibleWindow = (pid: pid_t, windowNumber: CGWindowID, frame: CGRect, isModalPanel: Bool)

enum VisibleWindowList {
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

    @MainActor
    static func readOffMain(includingModalPanels: Bool = false) async -> [VisibleWindow] {
        await WindowQueues.result(on: WindowQueues.scan) { read(includingModalPanels: includingModalPanels) }
    }
}
