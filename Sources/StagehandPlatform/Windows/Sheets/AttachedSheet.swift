import AppKit
@preconcurrency import ApplicationServices

/// An attached sheet and where it sits; `placement` is nil while it has no size yet.
struct AttachedSheet {
    let element: AXUIElement
    var windowNumber: CGWindowID?
    var placement: SheetPlacement?
    var avoidsOverlay = false
    var readInFlight = false
    var readPending = false
}

/// A sheet read off the main thread. A sheet that is still opening can report zero
/// height; it has no placement until its resize notification brings a real size.
struct SheetRead: @unchecked Sendable {
    let element: AXUIElement
    let windowNumber: CGWindowID?
    let placement: SheetPlacement?
    let avoidsOverlay: Bool
}
