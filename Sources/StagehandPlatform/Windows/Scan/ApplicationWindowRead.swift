import AppKit
@preconcurrency import ApplicationServices

/// Accessibility data for one app, gathered without touching tracked state.
struct ApplicationWindowRead: @unchecked Sendable {
    struct Candidate {
        let element: AXUIElement
        let windowNumber: CGWindowID?
        let metadata: WindowScanMetadata
        let owner: AXUIElement?
        let ownerPID: pid_t?
        let ownerNumber: CGWindowID?
        let isChild: Bool
        /// A tracked window with an attached child dialog. Chrome reports its browser
        /// window as AXDialog while a JavaScript dialog is open.
        let hostsTrackedChild: Bool
        /// A dialog attached to no window, such as Xcode's component installer.
        /// It joins the ribbon while its Dock app has no standard window.
        let isUnattachedDialog: Bool
        /// Read only for windows that pass the cheap metadata filters.
        let movable: (status: AXError, value: Bool)?
        let resizable: (status: AXError, value: Bool)?
    }
    let windowsStatus: AXError
    let candidates: [Candidate]?
}
