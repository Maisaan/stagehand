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
    var heldClickContactIDs: Set<Int32> = []
    var buttonWasDown = false
    var previousContactIDs: Set<Int32> = []
    var heldClickCarriesDrop = false
    var dropCheckRequested = false
    var dropCheckDue = false
    var requestDropCheck: (@Sendable () -> Void)?
    var withheldDockControlEvents = 0
    var heldClickTravel: Double = 0
    var previousFilteredCount = 0
    var pointerLockedBesideHeldClick = false
    var lastRealPointerDrag: TimeInterval = 0
    var heldClickFrameDelta: (x: Double, y: Double) = (0, 0)
    var heldDragPointsPerPadWidth: Double = 1_800
    var syntheticPointerEvents = 0
    var syntheticAnchorValid = false
    var lastSyntheticFrame: TimeInterval = 0
    var syntheticStats = SyntheticPointerStats()
    var heldClickPositions: [Int32: (x: Double, y: Double)] = [:]
    var recognizer = NavigationGestureRecognizer()
    var ownership = GestureInputOwnership()
    var appInputLeaks = AppInputLeakStats()
    var frameValidator = GestureFrameValidator()
    var failure: String?
    var pendingEvents = GestureEventBuffer()
    var touchesLandedUptime: TimeInterval?
    var deliveryScheduled = false
    var scheduleDelivery: (@Sendable () -> Void)?
}

let gestureCallbackState = OSAllocatedUnfairLock(initialState: GestureCallbackState())
public let traceGestures = ProcessInfo.processInfo.arguments.contains("--trace-gestures")
