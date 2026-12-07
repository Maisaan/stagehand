import AppKit
import StagehandCore

/// Where an attached sheet sits on screen and whether its app forbids overlay windows over it.
public struct AttachedSheetInfo: Equatable, Sendable {
    public let frame: CGRect
    public let windowNumber: CGWindowID?
    public let avoidsOverlay: Bool

    public init(frame: CGRect, windowNumber: CGWindowID? = nil, avoidsOverlay: Bool = false) {
        self.frame = frame
        self.windowNumber = windowNumber
        self.avoidsOverlay = avoidsOverlay
    }
}

/// The window operations Stagehand's model depends on. `WindowSystem` drives real
/// windows through Accessibility; tests supply an in-memory implementation.
@MainActor
public protocol WindowManaging: AnyObject {
    var onChange: (() -> Void)? { get set }
    /// A tracked app created a window; called instead of onChange for that notification.
    var onWindowCreated: (() -> Void)? { get set }
    var onFrameChange: ((String, CGRect) -> Void)? { get set }
    /// A window's attached sheet lost focus or closed; its frame no longer includes the sheet.
    var onSheetChange: ((String) -> Void)? { get set }
    var onFocusedWindowChange: ((String) -> Void)? { get set }
    /// Whether an observed focus change would be used now; unused AX reads are skipped.
    var wantsObservedFocus: (() -> Bool)? { get set }
    /// Whether moved or resized windows' frames would be used now; unused AX reads are skipped.
    var wantsFrameChange: (() -> Bool)? { get set }
    /// Whether the window-list inventory poll may run now; it skips switches and gestures.
    var wantsInventory: (() -> Bool)? { get set }
    var onTitleChange: ((String, String) -> Void)? { get set }
    /// Every process that ends, whether or not it still had tracked windows.
    var onApplicationTerminated: ((pid_t) -> Void)? { get set }
    var onWindowDestroyed: ((String) -> Void)? { get set }
    var onWindowMiniaturized: ((String) -> Void)? { get set }
    var onWindowDeminiaturized: ((String) -> Void)? { get set }
    var onNativeDesktopChange: (() -> Void)? { get set }
    var onScreenParametersChange: (() -> Void)? { get set }
    /// A process without a Dock presence became active, usually to present a
    /// panel on behalf of the focused window.
    var onAccessoryActivation: ((pid_t) -> Void)? { get set }
    /// Delivered whether or not Stagehand is running.
    var onApplicationResponsivenessChange: ((pid_t, ApplicationResponsiveness.Change, Duration) -> Void)? { get set }

    var isAccessibilityTrusted: Bool { get }
    var focusDiagnosticsEnabled: Bool { get set }
    var lastFocusReport: WindowFocusReport? { get }
    /// The focus the last read or confirmed focus attempt reported. For diagnostics
    /// that would otherwise read focus again, on the main thread, from a busy app.
    var lastObservedFocusedWindowID: String? { get }
    var trackedWindowIDs: Set<String> { get }
    var hasPendingRecovery: Bool { get }
    var pendingRecoveryWindowIDs: Set<String> { get }
    func recoveryPID(windowID: String) -> pid_t?
    func isApplicationNotAnswering(pid: pid_t) -> Bool

    @discardableResult func registerOwnWindow(window: NSWindow) -> String
    func requestAccessibilityPermission()
    func recoverInterruptedSession() -> Bool
    @discardableResult func start() -> [WindowRecord]
    /// Pause or quit while the user is away from this Desktop: restore once, no retries.
    func stop(windowsReachable: Bool)
    /// Parking requests, skips, and read reasons since the last call; resets them.
    func takeParkingStatistics() -> [String: String]
    func scanWindows() -> [WindowRecord]
    /// Reads off the main thread; nil when windows changed during the read.
    func scanWindowsOffMain() async -> [WindowRecord]?
    func record(windowID: String) -> WindowRecord?

    func frame(windowID: String) -> CGRect?
    /// The same frames, read without waiting on the windows' apps on the main thread.
    func framesOffMain(_ windowIDs: [String]) async -> [String: CGRect]
    func observedFrame(windowID: String) -> CGRect?
    /// Where the window's focused attached sheet sits when the window is at `frame`, plus its
    /// WindowServer identity and overlay avoidance state.
    func attachedSheet(windowID: String, over frame: CGRect) -> AttachedSheetInfo?
    func isDialog(windowID: String) -> Bool
    func windowNumber(for windowID: String) -> CGWindowID?
    func isParked(windowID: String) -> Bool
    /// Brackets one change's layout: an app that times out on the main thread inside it
    /// is not called again from the main thread until the main thread next yields.
    func beginLayout()
    func endLayout()
    func unavailability(windowID: String) -> WindowUnavailability?
    @discardableResult func setPosition(windowID: String, position: CGPoint) -> Bool
    /// Ribbon motion: moves without waiting for the app; finishMotionWrites() waits for the last write.
    @discardableResult func setMotionPosition(windowID: String, position: CGPoint) -> Bool
    func finishMotionWrites() async
    /// Brings a window to the front without activating its app.
    func raiseWithoutActivating(windowID: String)
    func motionWriteStatistics(reset: Bool, focusedWindowID: String?) -> [String: String]
    func motionWriteSummary(reset: Bool) -> MotionWriteSummary
    @discardableResult func setFrame(windowID: String, frame: CGRect) -> Bool
    /// Parks at a side of `bounds`, a display's visible frame; nil means the display the
    /// window overlaps most. `remnantWidth` is the widest strip that may stay visible at
    /// the side for parking to count as confirmed.
    @discardableResult func park(windowID: String, bounds: CGRect?, preferredSide: WindowParkingSide?,
                                 remnantWidth: CGFloat) -> Bool

    func focusedWindowID() -> String?
    /// The same answer, read without waiting on the focused app on the main thread.
    func focusedWindowIDOffMain() async -> String?
    /// Whether the window's app is the active frontmost app, from AppKit without an
    /// Accessibility call. A window of any other app cannot be the focused window.
    func mayHoldFocus(windowID: String) -> Bool
    func focus(windowID: String) async -> Bool
    /// Centers the accessory process's frontmost panel over `anchor`, kept inside `bounds`.
    func centerCompanionPanel(pid: pid_t, over anchor: CGRect, within bounds: CGRect)
}

extension WindowSystem: WindowManaging {}

/// Keyboard shortcuts and trackpad gestures, as used by the model.
@MainActor
public protocol InputControlling: AnyObject {
    var onAction: ((NavigationAction) -> Void)? { get set }
    var onGesture: ((GestureNavigationEvent) -> Void)? { get set }
    var onStatusChange: (() -> Void)? { get set }
    var onDropCheckRequested: (() -> Void)? { get set }
    var gesturesEnabled: Bool { get set }
    var shortcutSwipesEnabled: Bool { get set }
    var reverseShortcutSwipeDirection: Bool { get set }
    var issues: [String] { get }
    func start()
    func stop()
    func setShortcutBindings(_ bindings: [ShortcutBinding])
    func setShortcutCaptureActive(_ active: Bool)
    func takePendingGestureCompletion() -> GestureNavigationCompletion?
    func cancelGestureSequence()
}

extension InputController: InputControlling {}

