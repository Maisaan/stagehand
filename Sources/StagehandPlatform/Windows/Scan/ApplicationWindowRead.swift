import AppKit
@preconcurrency import ApplicationServices

struct ApplicationWindowRead: @unchecked Sendable {
    struct Candidate {
        let element: AXUIElement
        let windowNumber: CGWindowID?
        let metadata: WindowScanMetadata
        let owner: AXUIElement?
        let ownerPID: pid_t?
        let ownerNumber: CGWindowID?
        let isChild: Bool
        let hostsTrackedChild: Bool
        let isUnattachedDialog: Bool
        let movable: (status: AXError, value: Bool)?
        let resizable: (status: AXError, value: Bool)?
    }
    let windowsStatus: AXError
    let candidates: [Candidate]?
}
