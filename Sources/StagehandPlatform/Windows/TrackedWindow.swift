import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    struct TrackedWindow {
        var element: AXUIElement
        var windowNumber: CGWindowID?
        var record: WindowRecord
        var originalFrame: CGRect?
        var parking = WindowParking()
        var logicalFrame: CGRect? { parking.isParked ? parking.restoreFrame : nil }
        var isAdmitted = true
        var missedScans = 0
        var observationComplete = false
        /// The last parking request that verified this window at the side, and with what.
        /// Cleared by its move, resize, or minimize notifications.
        var parkCheck: ParkCheck?
        /// The display generation of the last parking request that read this window.
        var parkReadDisplayGeneration: Int?
        /// The attached sheet in front of this window, observed until it is destroyed.
        var sheet: AttachedSheet?
        var isDialog = false
    }

    struct OwnedWindow {
        let element: AXUIElement
        let parentID: String
    }
}
