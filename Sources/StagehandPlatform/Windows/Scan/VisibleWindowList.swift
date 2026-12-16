import AppKit

typealias VisibleWindow = (pid: pid_t, windowNumber: CGWindowID, frame: CGRect, isModalPanel: Bool)

enum VisibleWindowList {
    static func read(includingModalPanels: Bool = false) -> [VisibleWindow] {
        let modalPanelLevel = Int(CGWindowLevelForKey(.modalPanelWindow))
        return MainThreadActivity.during("windowList") { WindowServerWindows.onScreenFrontToBack() }.compactMap { window in
            guard window.level == 0 || includingModalPanels && window.level == modalPanelLevel else { return nil }
            return (window.ownerPID, window.number, window.frame, window.level != 0)
        }
    }

    @MainActor
    static func readOffMain(includingModalPanels: Bool = false) async -> [VisibleWindow] {
        await WindowQueues.result(on: WindowQueues.scan) { read(includingModalPanels: includingModalPanels) }
    }
}
