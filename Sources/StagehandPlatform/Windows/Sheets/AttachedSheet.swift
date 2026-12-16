import AppKit
@preconcurrency import ApplicationServices

struct AttachedSheet {
    let element: AXUIElement
    var windowNumber: CGWindowID?
    var placement: SheetPlacement?
    var avoidsOverlay = false
    var readInFlight = false
    var readPending = false
}

struct SheetRead: @unchecked Sendable {
    let element: AXUIElement
    let windowNumber: CGWindowID?
    let placement: SheetPlacement?
    let avoidsOverlay: Bool
}
