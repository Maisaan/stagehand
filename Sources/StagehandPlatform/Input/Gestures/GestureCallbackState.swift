import AppKit
import os

struct GestureCallbackState {
    var enabled = false
    var unmodifiedEnabled = false
    var shortcutEnabled = false
    var reverseShortcutDirection = true
    var shortcutBindings: [ShortcutBinding] = []
    var shortcutModifiers: UInt32?
    var shortcutAxis: GestureAxis?
    var ignoredUntilLift = false
    /// Contacts that were touching before the left button went down, with no swipe under
    /// way: the finger holding a click, as when carrying a file to drop. They are left out
    /// of recognition and input ownership until each lifts, so the other fingers can swipe.
    var heldClickContactIDs: Set<Int32> = []
    var buttonWasDown = false
    var previousContactIDs: Set<Int32> = []
    /// The held click carries a drag-and-drop, as the main thread found from the drag
    /// pasteboard. Swipes beside it then take `heldDropFingerCount` fingers, and the
    /// two-finger scroll a carried item could otherwise use is Stagehand's. Cleared when
    /// the button comes up.
    var heldClickCarriesDrop = false
    /// Fingers have landed beside a held click not yet known to carry a drop, and the
    /// main thread has been asked once for this landing to check.
    var dropCheckRequested = false
    var dropCheckDue = false
    var requestDropCheck: (@Sendable () -> Void)?
    /// Dock gesture events withheld beside a held click since gestures started.
    var withheldDockControlEvents = 0
    /// How far held-click fingers have moved since gestures started, in trackpad widths.
    /// Diagnostics compare it with the pointer events macOS sends during a drag.
    var heldClickTravel: Double = 0
    var previousFilteredCount = 0
    /// macOS took the held click and the fingers beside it for its own four-finger
    /// gesture during this press. Its trackpad handling then stops moving the pointer for
    /// the whole touch until every finger lifts, and the held finger does not lift until
    /// the drop (SkyLight SystemGestures, 2026-10-26; with Stagehand's gestures off too).
    var pointerLockedBesideHeldClick = false
    var lastRealPointerDrag: TimeInterval = 0
    /// The held finger's movement in the last frame, in trackpad widths and heights.
    var heldClickFrameDelta: (x: Double, y: Double) = (0, 0)
    /// Pointer points per trackpad width for moves Stagehand makes on macOS's behalf.
    var heldDragPointsPerPadWidth: Double = 1_800
    var syntheticPointerEvents = 0
    /// The pointer position Stagehand last moved to is still the cursor's. Cleared when
    /// macOS moves the pointer itself and when the lock ends; the next move then reads
    /// the cursor once instead of every frame.
    var syntheticAnchorValid = false
    var lastSyntheticFrame: TimeInterval = 0
    var syntheticStats = SyntheticPointerStats()
    var heldClickPositions: [Int32: (x: Double, y: Double)] = [:]
    var recognizer = NavigationGestureRecognizer()
    var ownership = GestureInputOwnership()
    var appInputLeaks = AppInputLeakStats()
    var frameValidator = GestureFrameValidator()
    /// Set once corrupt frames exhaust the validator; delivered to the monitor on main.
    var failure: String?
    var pendingEvents = GestureEventBuffer()
    /// When the fingers now on the pad first touched; nil once they all lift.
    var touchesLandedUptime: TimeInterval?
    var deliveryScheduled = false
    var scheduleDelivery: (@Sendable () -> Void)?
}

let gestureCallbackState = OSAllocatedUnfairLock(initialState: GestureCallbackState())
public let traceGestures = ProcessInfo.processInfo.arguments.contains("--trace-gestures")
