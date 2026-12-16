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
        var observationInFlight = false
        var parkCheck: ParkCheck?
        var parkReadDisplayGeneration: Int?
        var sheet: AttachedSheet?
        var isDialog = false
    }

    struct OwnedWindow {
        let element: AXUIElement
        let parentID: String
    }
}
